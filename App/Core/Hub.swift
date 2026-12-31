import Foundation
import NOOPBluetooth
import NOOPLogic
import NOOPHealth
import NOOPImport
import NOOPMetrics
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Observation
import UIKit

enum SectionTab: String, CaseIterable, Hashable {
    case today, train, sleep, trends
    var name: String { rawValue.capitalized }
}

enum Panel: Identifiable, Hashable {
    case calendar, device, settings, profile, alarms, alerts, widgets, history, personalize, welcome
    case coach, journal, breathe, measure(Measure), reviewActivity, share
    var id: Self { self }
}

@MainActor @Observable
final class Hub {
    private(set) var preferences: Preferences
    let launch: Launch
    let dashboard = Dashboard()
    let wrist = Wrist()
    let training = TrainingModel()
    let live = LiveCoordinator()
    let alerts = Alerts()
    let zoneCues = ZoneCues()
    let strava = StravaSharing()
    private(set) var health: HealthBridge?
    let wake = Alarms()
    private(set) var source: SourceSession?
    private(set) var needsConnection = false
    private(set) var ready = false
    private(set) var reviewCutoff: String?
    private(set) var startupFailure: String?
    private(set) var legacyIssue: LegacyUpgradeIssue?
    private(set) var creatingLibrary = false
    private(set) var changingSource = false
    private(set) var foreground = false
    @ObservationIgnored private(set) var activeSince: Date?
    var notice: String?
    var tab: SectionTab = .today {
        didSet {
            if tab != oldValue { cancelNavigation() }
        }
    }
    var requestedTrainingDay: Date?
    private(set) var rootVersions: [SectionTab: Int] = [:]
    var panel: Panel? {
        didSet { if panel != nil { cancelNavigation() } }
    }
    var sleepEditorPresented = false
    @ObservationIgnored private var workoutRoute: Task<Void, Never>?
    private var editorLink: (owner: SourceToken, route: ExternalRoute)?
    private(set) var reconnectRequest: UUID?

    private func cancelNavigation() {
        workoutRoute?.cancel()
        workoutRoute = nil
        editorLink = nil
    }

    func protectsDraft(in tab: SectionTab) -> Bool {
        switch tab {
        case .train: training.hasPendingEditor
        case .sleep: sleepEditorPresented
        default: false
        }
    }

    var canOpenEditorLink: Bool {
        guard editorLink != nil else { return false }
        return !sleepEditorPresented && !training.hasPendingEditor
    }

    func resolveEditorLink() {
        guard canOpenEditorLink, let request = editorLink else { return }
        editorLink = nil
        guard ready, !changingSource, request.owner == source?.token, panel == nil else { return }
        openExternal(request.route)
    }

    @ObservationIgnored var journalEditing = false
    private var afterJournal: (owner: SourceToken, route: ExternalRoute)?
    private(set) var journalRevision = 0
    var waitingForJournal: Bool { afterJournal != nil }

    func cancelJournalLink() { afterJournal = nil }

    func dismissedPanel() {
        journalEditing = false
        guard let request = afterJournal else { return }
        afterJournal = nil
        guard panel == nil, ready, !changingSource, request.owner == source?.token else { return }
        openExternal(request.route)
    }
    var trend: Measure = .recovery
    var trendDays: Int = 30
    @ObservationIgnored private var started = false
    @ObservationIgnored private var pendingRoute: ExternalRoute?
    @ObservationIgnored private var draining = false
    private(set) var lastRefresh = Date.distantPast
    @ObservationIgnored private var lastProfile: AthleteProfile?
    @ObservationIgnored private var scorer = ScoringService()
    private let receiptCleanup = LiveReceiptCleanup()
    @ObservationIgnored private var nextReceiptSweep: ContinuousClock.Instant?
    @ObservationIgnored private var maintenance: Task<Void, Never>?
    @ObservationIgnored private var healthStartup: Task<Void, Never>?
    @ObservationIgnored private var leaseNumber: UInt64 = 0
    @ObservationIgnored private var backgroundLease: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var trainingActive = false
    @ObservationIgnored private var scheduledJobs = 0
    @ObservationIgnored var bindingFinished: (@MainActor () -> Void)?
    @ObservationIgnored private var managedSync: SourceToken?
    private(set) var manualSync: ManualSync?
    private var refreshID: UUID?
    var refreshing: Bool { refreshID != nil }

    init(launch: Launch = Launch()) {
        self.launch = launch
        preferences = launch.settings()
        tab = launch.page.flatMap(SectionTab.init(rawValue:)) ?? .today
        live.automaticHeartRate = { [weak self] in self?.automaticHeartRate ?? true }
    }

    var units: DisplayUnits { preferences.value.units }
    var clock: DayClock { dashboard.clock }
    var options: DailyOptions {
        let resting = dashboard.today?.page.summary?.restingHR.map(Double.init)
        return preferences.options(day: Date(), clock: clock, source: source?.id ?? "local", resting: resting)
    }

    func start() async {
        guard !started else { return }
        started = true
        startupFailure = nil
        legacyIssue = nil
        do {
            let marker = Diagnostics.signposts.beginInterval("Open history")
            defer { Diagnostics.signposts.endInterval("Open history", marker) }
            let session = try await launch.open(clock: clock)
            try await bind(session)
            #if targetEnvironment(simulator)
            if let fixture = launch.fixture, ["planned", "run", "live-run", "hybrid"].contains(fixture) {
                try await SampleData.prepareTraining(training, source: session, state: fixture, day: dashboard.day, clock: clock)
            }
            if launch.demo && (launch.fixture == "strava" || launch.fixture == "strava-on") {
                strava.preview(connected: launch.fixture == "strava-on")
                panel = .settings
            }
            if launch.fixture == "missed" || launch.fixture == "nap" { select(clock.shifted(dashboard.day, by: -1)) }
            #endif
            if let route = pendingRoute {
                pendingRoute = nil
                openExternal(route)
            } else if let raw = launch.route, let url = URL(string: "noop://\(raw)"), let route = ExternalRoute(url: url) {
                openExternal(route)
            } else if !training.isActive {
                if !preferences.value.onboardingComplete && (!launch.quiet || launch.fixture == "onboarding") {
                    panel = .welcome
                } else if !launch.quiet && preferences.defaults.string(forKey: preferences.changelogKey) != AppChangelog.currentVersion {
                    panel = .history
                }
            }
        } catch let problem as LegacyUpgradeIssue {
            await retireSurfaces()
            started = false
            legacyIssue = problem
            startupFailure = problem.title + "\n" + problem.guidance
        } catch {
            await retireSurfaces()
            started = false
            startupFailure = "Couldn’t open your history. Unlock this iPhone and try again. Your original history hasn’t been replaced."
        }
    }

    /// Called only by the second, explicit confirmation in StartupProblem.
    func startSeparateLibrary() async {
        guard !creatingLibrary, !started, !ready, source == nil, let problem = legacyIssue,
              problem.canStartIsolated else { return }
        creatingLibrary = true
        defer { creatingLibrary = false }
        let root = launch.root
        do {
            try await Task.detached(priority: .userInitiated) {
                try HealthStore.startIsolated(under: root, confirming: problem)
            }.value
            pendingRoute = nil
            await start()
        } catch {
            notice = "Couldn’t create a separate library. Your existing data is unchanged. Try opening your history again."
        }
    }

    private func retireSurfaces() async {
        ready = false
        reconnectRequest = nil
        cancelNavigation()
        manualSync = nil
        refreshID = nil
        maintenance?.cancel()
        healthStartup?.cancel()
        health?.stop()
        health = nil
        await strava.stop()
        wake.stop()
        wrist.stop()
        if !launch.quiet {
            await live.end()
            await alerts.disconnect()
        }
    }

    func bind(_ session: SourceSession, connect: Bool? = nil) async throws {
        try await session.check()
        ready = false
        refreshID = nil
        reconnectRequest = nil
        cancelNavigation()
        sleepEditorPresented = false
        requestedTrainingDay = nil
        afterJournal = nil
        journalEditing = false
        trainingActive = false
        maintenance?.cancel()
        dashboard.reset()
        reviewCutoff = nil
        let (library, reconnect) = try await session.store.libraryBinding(for: session.token)
        try Task.checkCancellation()
        if session.store.isIsolated != preferences.isolated {
            preferences = Preferences(preferences.defaults, isolated: session.store.isIsolated)
        }
        preferences.selectLibrary(library.id)
        source = session
        scorer = ScoringService()
        lastRefresh = .distantPast
        nextReceiptSweep = nil
        needsConnection = reconnect
        connectHealth(session)
        if needsConnection && !launch.quiet {
            await live.end()
            await alerts.disconnect()
            try await session.check()
        }
        // The paired simulator fixture can edit its private cue preferences.
        // Observing sensor input remains disabled for every QA launch.
        zoneCues.bind(session, preferences: preferences, testing: launch.quiet && launch.fixture != "power")
        alerts.bind(session, preferences: preferences, testing: launch.quiet, sharingPaused: needsConnection)
        alerts.promptContext = { [weak self] in
            guard let self, self.ready, !self.changingSource, !self.needsConnection, self.wrist.verified,
                  !self.training.isActive, !self.wake.awaitingClear else { return nil }
            return (self.wrist.heart.worn, self.wrist.heart.bpm(at: Date()) != nil,
                    self.wake.next?.date, self.wake.lastRing)
        }
        wake.bind(session, preferences: preferences, wrist: wrist, alerts: alerts)
        wake.isTraining = { [weak self] in self?.training.isActive ?? false }
        live.bind(session, preferences: preferences, testing: needsConnection || (launch.quiet && !launch.previewLive))
        wrist.bind(session, launch: launch, connect: !needsConnection && (connect ?? preferences.value.autoConnect)) { [weak self] event in
            self?.received(event)
        }
        wrist.radio?.requiresLiveHeart = { [weak self] in self?.needsLiveHeart ?? true }
        wrist.radio?.holdAutomaticHistory(true)
        wrist.radio?.setBackground(!foreground)
        wrist.radio?.onLiveCommit = { [weak self] device in
            guard let self, self.ready, !self.changingSource, !self.needsConnection,
                  session.token == self.source?.token, session.store === self.source?.store,
                  device == session.source.peripheralID else { return }
            self.liveBatchSaved(session)
        }
        wrist.radio?.onSyncProgress = { [weak self] progress in
            guard let self, self.ready, !self.changingSource, session.token == self.source?.token,
                  progress.deviceID == session.source.peripheralID, var transfer = self.manualSync else { return }
            let publish = transfer.committed(device: progress.deviceID, transfer: progress.transferID,
                                             blocks: progress.blocks, samples: progress.samples, at: Date())
            guard self.manualSync != transfer else { return }
            self.manualSync = transfer
            if publish && self.preferences.value.live.sync { self.updateLive() }
        }
        let settings = preferences.value
        let marker = Diagnostics.signposts.beginInterval("First day")
        if needsConnection {
            // An inactive strap rarely has readings today. Start on a real day.
            let latest = try? await session.store.latestDay(source: session.id)
            var date = latest.flatMap { clock.start($0.day) }
            if date == nil {
                date = try? await session.store.latestSamples(.heartRate, source: session.id).first?.timestamp
            }
            try await session.check()
            if let date { dashboard.select(date, source: nil, tiles: []) }
        }
        await dashboard.load(session, tiles: settings.tiles)
        Diagnostics.signposts.endInterval("First day", marker)
        try await session.check()
        if let rows = try? await session.store.latestSamples(.battery, source: session.id) {
            wrist.cachedBattery(rows)
        }
        strava.bind(session, original: library.id == "original" && library.restoredAt == nil,
                    testing: launch.quiet || launch.demo, offline: needsConnection)
        await configureTraining(session)
        #if targetEnvironment(simulator)
        training.simulateOutdoorRun = launch.fixture == "live-run"
        #endif
        await training.prepareForLaunch()
        try await session.check()
        // This gate opens when Train proves there is no draft, or installs
        // the restored workout. It does not wait for a long history import.
        if training.isReady || training.restoring {
            reconcileWorkoutRadio()
            wrist.radio?.holdAutomaticHistory(false)
        }
        if historyEnabled, (session.source.peripheralID != nil || session.store.legacyUpgrade != nil),
           await session.canReviewHistory {
            reviewCutoff = options.modelStart
        }
        try await session.check()
        ready = true
        #if targetEnvironment(simulator)
        if launch.previewSync {
            let device = UUID()
            var transfer = ManualSync(device: device, started: Date().addingTimeInterval(-18))
            _ = transfer.committed(device: device, transfer: UUID(), blocks: 14, samples: 840, at: Date())
            manualSync = transfer
        }
        #endif
        refreshSurfaces()
        wrist.radio?.setBackground(!foreground)
        if foreground { training.foreground() }
        if !changingSource { bindingFinished?() }
        startHealthIfNeeded()
        guard foreground || scheduledJobs == 0 else { return }
        maintenance = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.alerts.refreshPermission()
            guard !Task.isCancelled, self.source?.token == session.token else { return }
            await self.drainFinished(session)
            await self.rescore(self.foreground ? .foreground : .background, reconcile: false)
            await self.schedule()
            await self.maintain(session)
        }
    }

    func maintain(_ session: SourceSession, backup: Bool = true) async {
        func idle() -> Bool {
            !launch.quiet && ready && !needsConnection && !changingSource && !training.isActive
                && source?.token == session.token && !Task.isCancelled
        }
        guard idle() else { return }
        // Use the existing scoring wake. Never schedule a wake or a radio read
        // just to retire local receipts, and never hold a long write transaction.
        let now = ContinuousClock.now
        if nextReceiptSweep.map({ now >= $0 }) ?? true {
            nextReceiptSweep = now.advanced(by: .seconds(3600))
            do {
                try await receiptCleanup.run(on: session.store, before: Date().addingTimeInterval(-2 * 86_400),
                                             for: session.token)
            } catch {
                if source?.token == session.token { nextReceiptSweep = nil }
                if !(error is CancellationError) { Diagnostics.log("Live receipt cleanup deferred") }
            }
        }
        guard backup, idle() else { return }
        do { _ = try await session.store.backUpIfDue(for: session.token) }
        catch is CancellationError { }
        catch { Diagnostics.log("Automatic backup deferred") }
    }

    // Connecting a Health observer must outlive foreground maintenance,
    // whose task is intentionally replaced during scene transitions.
    private func startHealthIfNeeded() {
        guard let bridge = health, healthStartup == nil else { return }
        healthStartup = Task { [weak self] in
            await bridge.start()
            guard let self, self.health === bridge else { return }
            self.healthStartup = nil
            bridge.checkAccess()
        }
    }

    private func connectHealth(_ session: SourceSession) {
        healthStartup?.cancel()
        healthStartup = nil
        health?.stop()
        health = nil
        if !launch.quiet && !needsConnection && !session.store.isIsolated {
            health = HealthBridge(session: session) { [weak self] _ in
                guard let self, self.source?.token == session.token else { return }
                Task { await self.rescore(.manual) }
            }
        }
    }

    private func mayExport(_ session: SourceSession) -> Bool {
        session.token == source?.token && !launch.quiet && health != nil && !needsConnection
    }

    var canLinkHistory: Bool { source?.source.peripheralID == nil && source?.id != "local" && source != nil }

    func choose(_ device: StrapDevice, linkCurrent: Bool = false) async {
        await switchHistory(to: .connect(device, link: linkCurrent))
    }

    func viewHistory(_ saved: Source, replacing owner: SourceToken) async {
        await switchHistory(to: .offline(saved, owner))
    }

    private enum HistoryChoice {
        case connect(StrapDevice, link: Bool)
        case offline(Source, SourceToken)
    }

    private func switchHistory(to choice: HistoryChoice) async {
        guard let source, ready, !changingSource, !training.isActive, !training.isPresented else {
            notice = "Finish your current workout before changing WHOOP."
            return
        }
        guard !training.hasPendingEditor, !sleepEditorPresented else {
            notice = "Save or close your edits before changing WHOOP."
            return
        }
        guard !strava.busy else {
            notice = "Finish your Strava changes before switching WHOOP."
            return
        }
        reconnectRequest = nil
        cancelNavigation()
        changingSource = true
        defer {
            changingSource = false
            refreshSurfaces()
            bindingFinished?()
        }
        await training.restore()
        guard self.source?.token == source.token, training.isReady, !training.isActive,
              !training.isPresented, !Task.isCancelled else {
            notice = "Wait for Train to finish opening before switching your WHOOP."
            return
        }
        do {
            let next: Source
            let offline: Bool
            switch choice {
            case .connect(let device, let linkCurrent):
                let sources = try await source.store.sources()
                let matched = sources.first { $0.peripheralID == device.id && !$0.archived }
                if linkCurrent, !canLinkHistory || matched != nil {
                    notice = "This WHOOP belongs to another history. Switch to that history to reconnect."
                    return
                }
                var selected = matched ?? Source(id: device.id.uuidString, model: device.family.title, peripheralID: device.id)
                if linkCurrent || (matched == nil && source.source.peripheralID == nil && source.id == "local") {
                    selected = source.source
                    selected.peripheralID = device.id
                }
                selected.model = device.family.title
                next = selected
                offline = false
            case .offline(let saved, let owner):
                guard owner == source.token, saved.id != source.id, !saved.archived else { return }
                next = saved
                offline = true
            }
            await training.flush()
            try await source.check()
            guard !training.isActive else { throw StorageError.concurrentChange }
            wrist.stopSearch()
            if next == source.source {
                await requestReconnect()?.value
                return
            }
            let oldClient = wrist.radio
            let session: SourceSession
            var retired = false
            do {
                try await oldClient?.quiesce()
                try await source.check()
                guard !training.isActive, !training.isPresented else { throw StorageError.concurrentChange }
                if !launch.quiet {
                    // Neither an offline file nor a lock-screen action may outlive
                    // the durable source selection. Restore the old binding on failure.
                    guard !strava.busy else { throw StorageError.concurrentChange }
                    retired = true
                    await strava.stop()
                    await live.end()
                    guard live.widgetPublisher.issue == nil, !training.isActive, !training.isPresented else {
                        throw StorageError.concurrentChange
                    }
                    try await source.check()
                }
                try Task.checkCancellation()
                if offline {
                    let token = try await source.store.openOffline(next, replacing: source.token)
                    session = try SourceSession(store: source.store, source: next, token: token)
                } else {
                    session = try await SourceSession.activate(next, in: source.store)
                }
            } catch {
                if (try? await source.store.currentToken()) == source.token {
                    if offline, (try? await source.store.requiresReconnect()) != needsConnection {
                        // A failed switch can leave the original history intentionally offline.
                        await retireSurfaces()
                        training.reset()
                        do { try await bind(source, connect: false) } catch { await cutoverFailed() }
                        notice = "Couldn’t switch histories. Check your current WHOOP before reconnecting."
                        return
                    }
                    if retired {
                        let original = try? await source.store.libraries().contains {
                            $0.open && $0.id == "original" && $0.restoredAt == nil
                        }
                        strava.bind(source, original: original == true, testing: launch.quiet || launch.demo,
                                    offline: needsConnection)
                        live.bind(source, preferences: preferences, testing: needsConnection)
                    }
                    oldClient?.resumeAfterQuiesce()
                    if preferences.value.autoConnect && !needsConnection { wrist.reconnect() }
                    notice = "Couldn’t finish saving your current WHOOP. Your current history is still selected. Try switching again."
                    return
                }
                await cutoverFailed()
                return
            }
            await retireSurfaces()
            training.reset()
            var reconnectFailed = false
            if !offline {
                do {
                    try await session.store.allowReconnect(for: session.token)
                    preferences.value.autoConnect = true
                } catch { reconnectFailed = true }
            }
            do {
                if offline { panel = nil; tab = .today }
                try await bind(session, connect: !offline && !reconnectFailed)
                if reconnectFailed { notice = "Your history is selected. Reopen NOOP to finish reconnecting." }
            } catch { await cutoverFailed() }
        } catch {
            notice = "Couldn’t change WHOOP. Reopen Devices to check your active source."
        }
    }

    private func cutoverFailed() async {
        await retireSurfaces()
        dashboard.reset()
        training.reset()
        source = nil
        started = false
        startupFailure = "Couldn’t open the selected history. Unlock this iPhone and try again."
    }

    /// Capture the intent in the tap itself. A Stop during a storage await,
    /// even for the same WHOOP, must win over the suspended request.
    @discardableResult
    func requestReconnect() -> Task<Void, Never>? {
        guard let source, wrist.paired, reconnectRequest == nil else { return nil }
        let request = UUID()
        reconnectRequest = request
        return Task { [weak self] in await self?.reconnect(source, request: request) }
    }

    func disconnectWrist() {
        guard !training.isActive, !changingSource else { return }
        reconnectRequest = nil
        preferences.value.autoConnect = false
        wrist.disconnect()
    }

    private func reconnect(_ source: SourceSession, request: UUID) async {
        func current() -> Bool {
            !Task.isCancelled && reconnectRequest == request && self.source?.token == source.token
        }
        defer { if reconnectRequest == request { reconnectRequest = nil } }
        guard current() else { return }
        do {
            try await source.store.allowReconnect(for: source.token)
            guard current() else { return }
            if needsConnection {
                let library = try await source.store.libraries().first(where: { $0.open })
                guard current() else { return }
                needsConnection = false
                strava.bind(source, original: library?.id == "original" && library?.restoredAt == nil,
                            testing: launch.quiet || launch.demo, offline: false)
                alerts.resumeSharing()
                live.bind(source, preferences: preferences, testing: launch.quiet)
                refreshSurfaces()
                await alerts.refreshPermission()
                guard current() else { return }
                await schedule()
                guard current() else { return }
            }
            preferences.value.autoConnect = true
            wrist.reconnect()
            if health == nil {
                connectHealth(source)
                startHealthIfNeeded()
            }
        } catch {
            if current() { notice = "Reopen NOOP to finish switching histories before reconnecting." }
        }
    }

    /// The old workout clock had no owner. Offer time-only review for the
    /// original active strap, never after a replacement, import or reconnect.
    private func configureTraining(_ session: SourceSession) async {
        var canReview = false
        if !launch.quiet, !needsConnection, !session.store.isIsolated, session.token.generation == 1,
           session.source.kind == "liveBLE", session.source.peripheralID != nil,
           session.store.legacyUpgrade?.resolution == .unchanged,
           session.store.legacyUpgrade?.pairing == .remembered {
            canReview = (try? await session.store.libraries().contains { $0.open && $0.next && $0.restoredAt == nil }) == true
        }
        guard source?.token == session.token else { return }
        training.configure(
            load: { try await session.data(in: "training", for: $0) },
            save: { key, data in try await session.set(data, in: "training", for: key) },
            saveDraft: { draft, blocks, removed in
                try await session.store.commitTrainingDraft(draft, blocks: blocks, removingRoute: removed, for: session.token)
            },
            publish: { [weak self] value in self?.trainingChanged(value) },
            complete: { [weak self] record in
                let export: Bool
                if record.eligibleForSensorAnalysis, await self?.mayExport(session) == true {
                    export = await HealthBridge.exportEnabled(for: session, at: record.start)
                } else { export = false }
                let sharing = await self?.runConsent(record, session: session)
                try await session.record(record, exportToHealth: export, sharing: sharing)
                await self?.finished(session)
            },
            legacyLift: { session.store.isIsolated ? nil : try await session.store.legacyLiftState(source: session.id) },
            onSchedule: { [weak self] plans in
                guard let self, self.source?.token == session.token else { return }
                self.alerts.plansChanged(plans)
                // A retry can finish after a damaged draft prevented the initial handoff.
                if self.ready {
                    Task { @MainActor [weak self] in
                        guard let self, self.source?.token == session.token, self.training.isReady else { return }
                        self.reconcileWorkoutRadio()
                        self.wrist.radio?.holdAutomaticHistory(false)
                    }
                }
            },
            reminderState: { [weak self] plan in
                self?.alerts.reminderState(for: plan, owner: session.token) ?? .unavailable
            },
            legacyWorkouts: { try await session.pastWorkouts() },
            legacyZones: { try await session.legacyZones(for: $0) },
            enrich: { [weak self] record in
                guard let options = await self?.options else { throw StorageError.staleSource }
                return try await session.enrich(record, profile: options.profile)
            },
            onCue: { [weak self] cue in
                guard let self else { return }
                if self.preferences.value.live.wristCues && self.wrist.verified { self.wrist.radio?.buzz() }
                if self.foreground { UINotificationFeedbackGenerator().notificationOccurred(.success) }
            },
            loadRecorded: { try await session.loadRecorded($0) },
            workbook: { try WorkbookZIP.xmlFiles($0) },
            remove: { [weak self] id, changes in
                let journal = changes.map { BlobChange(namespace: "training", id: $0.key, data: $0.value) }
                let jobs = ["finished", "health.export"].map { BlobChange(namespace: $0, id: id.uuidString, data: nil) }
                try await session.store.deleteWorkout(id: id, for: session.token, blobs: journal + jobs)
                await self?.strava.deleted(id, in: session)
                await self?.finished(session)
            },
            analyze: { [weak self] record in
                guard let options = await self?.options else { throw StorageError.staleSource }
                return try await session.analyze(record, profile: options.profile, recovery: true)
            },
            heartDetails: { [weak self] record in
                guard let options = await self?.options else { throw StorageError.staleSource }
                return try await session.heartDetails(for: record, profile: options.profile)
            },
            allowLegacyWorkoutReview: canReview,
            removedImportWorkouts: { try await session.store.removedImportWorkouts(for: session.token) },
            reconcileRemovedWorkouts: { expected, updates in
                let blobs = updates.map { BlobChange(namespace: "training", id: $0.key, data: $0.value) }
                try await session.store.reconcileRemovedWorkouts(blobs, expected: expected, for: session.token)
            },
            correct: { [weak self] record, receipt, timeline, changes in
                let scoring = try await session.correctLift(record, expectedReceipt: receipt,
                                                            expectedTimeline: timeline, changes: changes)
                await self?.refreshCorrection(session, scoring: scoring)
            }
        )
        applyProfile()
    }

    private func refreshCorrection(_ session: SourceSession, scoring: Bool) async {
        guard ready, !changingSource, source?.token == session.token else { return }
        if scoring { await rescore(.workout, reload: true, reconcile: false, publishHealth: false) }
        else { await reload() }
    }

    func applyProfile() {
        let profile = options.profile
        training.setProfile(maxHR: Int(profile.effectiveMaximumHR.rounded()), metric: units.metric,
                            strain100: units.strain100, restingHR: profile.restingHR)
        lastProfile = profile
    }

    // isActive protects unsaved edits and source ownership. A review-only
    // draft has no recorder, and must not indefinitely block history.
    private func reconcileWorkoutRadio(ending: Bool = false) {
        let active = !ending && training.controllableLive != nil
        if trainingActive != active {
            trainingActive = active
            zoneCues.interrupt()
            if active { wrist.cancelBackgroundSync() }
        }
        wrist.radio?.setWorkout(active)
    }

    private func trainingChanged(_ current: TrainingLive?) {
        // reset() publishes nil just before releasing the old session.
        if trainingActive != (current != nil) { reconcileWorkoutRadio(ending: current == nil) }
        guard ready, !changingSource, !needsConnection else { return }
        live.update(training: current, heart: wrist.heart.last, foreground: foreground, sync: manualSync, trace: wrist.heart.recent)
    }

    private func runConsent(_ record: TrainingRecord, session: SourceSession) async -> RunSharing? {
        guard session.token == source?.token, !changingSource, !needsConnection, !launch.quiet,
              !launch.demo, !session.store.isIsolated, StravaRun.isEligible(record) else { return nil }
        return await strava.consent(for: record, session: session)
    }

    private func finished(_ session: SourceSession) {
        Task { [weak self] in
            guard let self, self.source?.token == session.token else { return }
            await self.drainFinished(session)
            await self.rescore(.workout, reload: true)
            await self.health?.exportPending()
        }
    }

    func drainFinished(_ session: SourceSession) async {
        guard !needsConnection, session.token == source?.token else { return }
        strava.refresh()
        guard !draining else { return }
        draining = true
        defer { draining = false }
        do {
            let ids = try await session.store.blobIDs(namespace: "finished", source: session.id)
            for key in ids {
                try await session.check()
                if let uuid = UUID(uuidString: key), let item = try await session.loadRecorded(uuid) {
                    guard await alerts.workout(item) else { continue }
                }
                try await session.set(nil, in: "finished", for: key)
            }
        } catch is CancellationError { }
        catch { if source?.token == session.token { notice = "A workout summary is waiting to sync." } }
    }

    // The pulse shown on screen can precede its database write. Start the
    // periodic read only after a successful commit, off the writer's path.
    private func liveBatchSaved(_ session: SourceSession) {
        let now = Date()
        guard now.timeIntervalSince(lastRefresh) >= (foreground ? 300 : 1800) || now < lastRefresh else { return }
        lastRefresh = now
        Task {
            guard ready, !changingSource, source?.token == session.token, source?.store === session.store else { return }
            await rescore(foreground ? .foreground : .background)
            guard ready, !changingSource, source?.token == session.token, source?.store === session.store else { return }
            await maintain(session, backup: false)
        }
    }

    private func received(_ event: StrapEvent) {
        guard let session = source else { return }
        switch event {
        case .status(let status):
            if manualSync != nil {
                if case .syncing = status { } else {
                    manualSync = nil
                    if self.ready { updateLive() }
                }
            }
            let ready = wrist.verified
            if ready { reconcileWorkoutRadio() }
            if !ready || wrist.busy { zoneCues.interrupt() }
            wake.connection(ready)
            alerts.connection(ready: ready, paired: !needsConnection && wrist.paired && preferences.value.autoConnect)
            if self.ready && !self.changingSource && !ready { live.update(training: training.controllableLive, heart: nil, foreground: foreground, sync: manualSync) }
        case .sample(let sample):
            let pulse = wrist.heart.last?.at == sample.date ? wrist.heart.bpm(at: Date()) : nil
            if let pulse, sample.bpm == pulse { training.ingest(bpm: pulse, at: sample.date) }
            if ready && !changingSource && sample.worn == false && wrist.heart.worn == false {
                live.update(training: training.controllableLive, heart: nil, foreground: foreground, sync: manualSync)
            } else if ready && (!trainingActive || training.controllableLive?.paused == true) && live.needsPulse {
                updateLive()
            }
            wake.observe(worn: wrist.heart.worn, at: sample.date)
            alerts.observeWear(wrist.heart.worn, pulse: pulse != nil, at: sample.date)
            zoneCues.observe(sample, in: self)
        case .battery(let reading):
            let value = reading.level, time = reading.observedAt, charging = reading.charging
            publishWidgets()
            Task {
                let point = SensorSample(.battery, at: time, value: Double(value), tertiary: charging.map { $0 ? 1.0 : 0.0 }, transport: "event")
                do {
                    let row = try await session.store.ingest(SensorBatch(id: "battery.\(time.timeIntervalSince1970)", samples: [point]), for: session.token)
                    try await session.store.markAnalyzed([row], for: session.token)
                    guard session.token == source?.token else { return }
                    guard time == wrist.batteryAt, wrist.battery == value,
                          let radio = wrist.radio, radio.isCurrent(reading), radio.isCharging == charging else { return }
                    await alerts.battery(value, charging: charging, at: time)
                } catch { if session.token == source?.token { notice = "Couldn’t save the latest battery reading." } }
            }
        case .synced:
            publishWidgets()
            alerts.observedSync()
            guard managedSync != session.token else { return }
            Task {
                guard session.token == source?.token else { return }
                await rescore(foreground ? .sync : .backgroundSync, reload: foreground)
            }
        case .alarm(_, let alarm): wake.received(alarm)
        case .tap(let device, let time):
            wake.tapped(time)
            handleStrapTap(from: device, at: time)
            if training.isReady, let data = dashboard.today {
                Task {
                    guard training.isReady, session.token == source?.token else { return }
                    await alerts.summary(data, active: training.isActive, options: options)
                }
            }
        case .issue, .discovered, .syncFailed, .powerChanged: break
        }
    }

    func reload() async {
        guard let source else { return }
        await dashboard.load(source, tiles: preferences.value.tiles)
        guard source.token == self.source?.token else { return }
        refreshSurfaces()
    }

    var historyEnabled: Bool { source?.store.isIsolated == false && !preferences.isolated }

    @discardableResult
    func syncNow() -> Bool {
        guard ready, !changingSource, !needsConnection, historyEnabled, wrist.verified,
              let radio = wrist.radio, let id = source?.source.peripheralID, radio.activeID == id else { return false }
        guard manualSync == nil, radio.sync(),
              case .syncing(let device) = radio.status, device.id == id else { return false }
        manualSync = ManualSync(device: id, started: Date())
        updateLive()
        return true
    }

    // A temporary live reading for a detail view or sync fallback must never
    // opt Automatic mode into a persistent Lock Screen activity.
    var automaticHeartRate: Bool {
        historyEnabled && !wrist.tools.alwaysLive && wrist.status.verifiedDevice?.family != .whoop4
    }

    /// Rechecked by the radio when iOS wakes it without a SwiftUI render.
    var needsLiveHeart: Bool {
        guard ready, !changingSource, !needsConnection, historyEnabled else { return true }
        // Always Live is enforced by the radio. An old ActivityKit tile
        // must never cause a new stream request in Automatic mode.
        if let next = wake.next, next.mode != .exactTime, next.date.timeIntervalSinceNow <= 3600 { return true }
        let prompts = alerts.prompts
        if prompts.enabled(.returned) || prompts.enabled(.patterns) || prompts.enabled(.movement) { return true }
        guard foreground else { return false }
        if panel == .breathe || (dashboard.current && (panel == .measure(.heartRate) || panel == .measure(.stress))) {
            return true
        }
        if tab == .today, panel == nil, let id = source?.source.peripheralID {
            return StrapTapSetting(preferences, device: id).choice != nil
        }
        return false
    }

    func updateLive() {
        guard ready, !needsConnection, !changingSource else { return }
        live.update(training: training.controllableLive, heart: wrist.heart.last, foreground: foreground, sync: manualSync, trace: wrist.heart.recent)
    }

    func refresh() async {
        guard ready, !changingSource, let source, !refreshing, !Task.isCancelled else { return }
        let id = UUID()
        refreshID = id
        defer { if refreshID == id { refreshID = nil } }
        syncNow()
        _ = await health?.refresh()
        guard refreshID == id, !Task.isCancelled, ready, !changingSource,
              self.source?.token == source.token, self.source?.store === source.store else { return }
        await rescore(.manual, reload: true)
    }

    @discardableResult
    func rescore(_ reason: ScoringService.Reason, reload: Bool = false, reconcile: Bool = true,
                 publishHealth: Bool = true) async -> Bool {
        guard let source else { return false }
        let token = source.token
        let marker = Diagnostics.signposts.beginInterval("Calculate daily scores")
        defer { Diagnostics.signposts.endInterval("Calculate daily scores", marker) }
        do {
            let rolled = dashboard.rollDay()
            let changed = launch.demo ? false : try await scorer.refresh(source, options: options, reason: reason)
            guard self.source?.token == token, !Task.isCancelled else { return false }
            if changed || rolled || reload {
                if !dashboard.current && (changed || rolled || dashboard.today == nil) {
                    await dashboard.updateToday(source, tiles: preferences.value.tiles)
                }
                guard self.source?.token == token else { return false }
                if dashboard.current || reload || rolled { await self.reload() }
                else { refreshSurfaces() }
            }
            if changed && self.source?.token == token {
                if publishHealth { await self.health?.exportPending() }
                if reconcile && self.source?.token == token { await self.schedule() }
            }
            return !Task.isCancelled && self.source?.token == token
        } catch is CancellationError { return false }
        catch {
            if self.source?.token == token && foreground {
                notice = "Couldn’t refresh all scores. Your recordings are saved. Pull down to retry."
            }
            return false
        }
    }

    func select(_ date: Date) {
        dashboard.select(date, source: source, tiles: preferences.value.tiles)
    }

    // The permission sheet and Control Center can make the scene inactive
    // without suspending the strap. Never accept delayed gestures from then.
    func suspendInteraction() { activeSince = nil }
    func resumeInteraction() {
        activeSince = Date()
        updateLive()
    }

    func setForeground(_ active: Bool) {
        guard foreground != active else { return }
        foreground = active
        activeSince = active ? .now : nil
        // The central can already have a standing connection while the
        // dashboard and workout draft are still loading.
        wrist.radio?.setBackground(!active)
        guard let source, ready else { return }
        reconcileWorkoutRadio()
        if active {
            dashboard.rollDay()
            training.foreground()
            startHealthIfNeeded()
            wake.refresh()
            maintenance?.cancel()
            maintenance = Task { [weak self] in
                guard let self else { return }
                await self.alerts.refreshPermission()
                guard !Task.isCancelled, self.source?.token == source.token else { return }
                self.health?.checkAccess()
                await self.drainFinished(source)
                await self.rescore(.foreground, reload: self.dashboard.data == nil, reconcile: false)
                await self.schedule()
                await self.maintain(source)
            }
        } else {
            training.background()
            saveBeforeSuspending()
        }
        refreshSurfaces()
    }

    private func saveBeforeSuspending() {
        guard backgroundLease == .invalid else { return }
        leaseNumber &+= 1
        let ticket = leaseNumber
        backgroundLease = UIApplication.shared.beginBackgroundTask(withName: "Save WHOOP session") { [weak self] in
            self?.endLease(ticket)
        }
        Task {
            async let save: Void = training.flush()
            await wrist.radio?.flushLive()
            await save
            async let sent: Void = strava.drain()
            await live.drain()
            await live.widgetPublisher.drain()
            await sent
            endLease(ticket)
        }
    }

    private func endLease(_ ticket: UInt64) {
        if ticket == leaseNumber && backgroundLease != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundLease)
            backgroundLease = .invalid
        }
    }

    func refreshSurfaces() {
        updateLive()
        publishWidgets()
    }

    private func publishWidgets() {
        guard ready, !needsConnection, !changingSource, let source else { return }
        live.widgets(data: dashboard.today, wrist: wrist, session: source, clock: clock)
    }

    func beginJob() { scheduledJobs += 1 }
    func finishJob() { scheduledJobs -= 1 }

    /// The caller owns the single scoring pass after the radio reports completion.
    func backgroundHistory(for session: SourceSession) async -> Bool {
        guard historyEnabled, !session.store.isIsolated, source?.token == session.token,
              training.controllableLive == nil, !needsConnection, managedSync == nil, preferences.value.autoConnect else { return false }
        reconcileWorkoutRadio()
        managedSync = session.token
        defer { managedSync = nil }
        return await wrist.backgroundSync()
    }

    func schedule() async {
        guard let session = source, !Task.isCancelled else { return }
        wake.refresh()
        if training.restoring { await training.restore() }
        guard !Task.isCancelled, session.token == source?.token else { return }
        // A damaged training draft cannot block changed wake backups, privacy
        // settings or wind-down. Skip coaching until workout status is known.
        await alerts.schedule(dashboard: dashboard, plans: training.isReady ? training.scheduled : nil)
        guard training.isReady, session.token == source?.token, !Task.isCancelled else { return }
        if let data = dashboard.today {
            await alerts.summary(data, active: training.isActive, options: options)
        }
    }

    /// A live tile, notification, or icon opens current data. In-app exploration
    /// uses open(_:) to keep the selected date. A dated URL always wins.
    func openExternal(_ route: ExternalRoute) {
        guard !changingSource else { return }
        guard ready else { pendingRoute = route; return }
        guard preferences.value.allows(route) else { return }
        if panel == .journal, journalEditing, let source {
            afterJournal = (source.token, route)
            return
        }
        cancelNavigation()
        afterJournal = nil
        if let source {
            if sleepEditorPresented {
                editorLink = (source.token, route)
                return
            }
            if training.hasPendingEditor {
                switch route {
                case .train:
                    // Let Train apply the requested day when its editor closes.
                    panel = nil
                    requestedTrainingDay = clock.start(of: Date())
                    tab = .train
                    return
                case .beginWorkout where training.isPresented, .active where training.isPresented:
                    // A second start while setup or recording is visible is
                    // already satisfied. Never start again after finishing.
                    return
                case .workout, .plan, .beginWorkout, .active:
                    panel = nil
                    tab = .train
                    editorLink = (source.token, route)
                    return
                default: break
                }
            }
        }
        if case .journal = route { journalRevision &+= 1 }
        switch route {
        case .today: rootVersions[.today, default: 0] &+= 1
        case .journal(.some), .device, .alerts, .widgets, .alarms, .active, .breathe: break
        case .heart, .journal(nil), .coach, .train, .sleep, .trends, .beginWorkout, .workout, .plan:
            select(Date())
            switch route {
            case .train, .beginWorkout, .plan, .workout: rootVersions[.train, default: 0] &+= 1
            case .sleep: rootVersions[.sleep, default: 0] &+= 1
            case .trends(.heartRate), .heart: rootVersions[.today, default: 0] &+= 1
            case .trends: rootVersions[.trends, default: 0] &+= 1
            default: break
            }
        }
        open(route)
    }

    private func openTrainingSetup(plan: UUID?) {
        panel = nil
        tab = .train
        guard !training.hasPendingEditor else { return }
        if training.isReady {
            if let plan { training.openPlan(plan) }
            else if training.isActive { training.openSession() }
            else { training.openSetup(lift: false) }
            return
        }
        guard let source else { return }
        workoutRoute = Task {
            await training.restore()
            guard !Task.isCancelled, self.source?.token == source.token, tab == .train, panel == nil,
                  training.isReady, !changingSource, !training.isPresented else { return }
            openTrainingSetup(plan: plan)
        }
    }

    func optionalAction(_ route: ExternalRoute) -> (@MainActor () -> Void)? {
        guard preferences.value.allows(route) else { return nil }
        return { [weak self] in self?.open(route) }
    }

    /// The workout sheet belongs to the root. Opening a receipt on Today
    /// should keep that date and scroll position, even on a two-workout day.
    func reviewTodayWorkout(_ id: UUID) {
        guard ready, tab == .today, panel == nil, !training.hasPendingEditor else {
            open(.workout(id))
            return
        }
        cancelNavigation()
        presentWorkout(id)
    }

    private func presentWorkout(_ id: UUID) {
        guard !training.hasPendingEditor else { return }
        workoutRoute = Task { [weak self] in
            guard let self, !Task.isCancelled, !training.hasPendingEditor else { return }
            await training.openDetail(id)
        }
    }

    func open(_ route: ExternalRoute) {
        guard ready else { pendingRoute = route; return }
        guard preferences.value.allows(route) else { return }
        cancelNavigation()
        switch route {
        case .today(let key):
            panel = nil
            tab = .today
            select(key.flatMap(clock.start) ?? Date())
        case .breathe: panel = .breathe
        case .beginWorkout: openTrainingSetup(plan: nil)
        case .plan(let id): openTrainingSetup(plan: id)
        case .train:
            panel = nil
            requestedTrainingDay = dashboard.day
            tab = .train
        case .active:
            panel = nil
            tab = .train
            // An expired Live Activity can outlive the session it represents.
            if training.isActive, !training.hasPendingEditor { training.openSession() }
        case .workout(let id):
            panel = nil
            tab = .train
            presentWorkout(id)
        case .sleep: panel = nil; tab = .sleep
        case .alarms: tab = .sleep; panel = .alarms
        case .trends(.heartRate): tab = .today; panel = .measure(.heartRate)
        case .trends(let metric): panel = nil; tab = .trends; if let metric { trend = metric }
        case .alerts: panel = .alerts
        case .widgets: panel = .widgets
        case .device: panel = .device
        case .coach: panel = .coach
        case .heart: tab = .today; panel = .measure(.heartRate)
        case .journal(let key):
            if let day = key.flatMap(clock.start) { select(day) }
            panel = .journal
        }
    }
}
