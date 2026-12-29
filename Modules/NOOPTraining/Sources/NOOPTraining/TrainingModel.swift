import Foundation
import NOOPLogic
import NOOPMetrics
import Observation

public enum TrainingCue: Sendable { case work, recover, intervalsComplete, restComplete }

struct TrainingLaunch: Equatable {
    var sport = "Running"
    var gps = true
    var interval: TrainingInterval?
    var routine: Routine?
    // Snapshot the reviewed plan. A link can arrive while another setup is on screen.
    var plan: TrainingPlan?
    var planID: UUID? { plan?.id }
    var title: String { routine?.name ?? plan?.title ?? sport }

    /// Apply the activity and its GPS default before the picker can dismiss.
    /// Re-selecting the existing activity keeps any manual route choice.
    mutating func selectSport(_ next: String) {
        guard sport != next else { return }
        sport = next
        gps = Sports.outdoor.contains(next)
    }
}

enum PlanSaveIssue: String, Error {
    case changed = "This plan or routine changed. Reopen it to see the latest details."
    case expired = "Choose a future start time or turn off Remind me."
}

enum TrainingScreen {
    case intervals
    case setup(TrainingLaunch)
    case candidate(String, Date, Date)
    case interrupted(InterruptedWorkout)
    case countdown(TrainingLaunch, Date)
    case live
    case review
    case receipt(TrainingRecord)
    case detail(TrainingRecord)
}

@MainActor @Observable
public final class TrainingModel {
    private(set) var configurationID = UUID()
    public private(set) var isReady = false
    public private(set) var live: TrainingLive?

    /// A recovered draft can populate Review without advertising a Resume
    /// action on the Lock Screen or letting a delayed command resume GPS.
    public var controllableLive: TrainingLive? { controllableLive(at: .now) }

    func controllableLive(at now: Date) -> TrainingLive? {
        guard let session, !session.ending, !session.isManual, session.interruptedReview != true else { return nil }
        // A delayed intent can wake the app before the rest timer task runs.
        // Return the new control token without accepting the obsolete button.
        if let deadline = live?.restUntil, deadline <= now { return session.live(at: now) }
        return live
    }
    public private(set) var isActive = false
    private(set) var interrupted: InterruptedWorkout?
    @ObservationIgnored private var allowLegacyWorkoutReview = false
    public var isPresented = false
    // Preserve the editor across incoming workout and plan deep links.
    var editingLift = false {
        didSet { if editingLift { displayToken = UUID() } }
    }
    private var editors = Set<UUID>()

    /// Train owns unsaved navigation and sheet drafts even while another tab
    /// is visible. A minimized session, receipt or read-only detail can wait.
    public var hasPendingEditor: Bool {
        if editingLift || !editors.isEmpty { return true }
        guard isPresented else { return false }
        switch screen {
        case .detail, .receipt: return false
        case .setup, .intervals, .candidate, .interrupted, .countdown, .live, .review: return true
        }
    }

    func registerEditor(_ id: UUID, active: Bool) {
        if active {
            if editors.insert(id).inserted { displayToken = UUID() }
        } else {
            editors.remove(id)
        }
    }

    public private(set) var errorMessage: String?
    public var scheduled: [TrainingPlan] { scheduled(in: .current) }

    func hasUpcomingBlock(in calendar: Calendar, now: Date = .now) -> Bool {
        let today = calendar.startOfDay(for: now)
        return pendingPlans.contains { $0.blockID != nil && $0.scheduledDate(in: calendar) >= today }
    }

    /// A checkpoint owns its booking until completion or discard. Keep the
    /// stored plan intact so a discarded session can restore its reminder.
    var pendingPlans: LazyFilterSequence<[TrainingPlan]> {
        let activeID = session?.planID
        return index.plans.lazy.filter { $0.completedID == nil && $0.id != activeID }
    }

    func scheduled(in calendar: Calendar, completed: Bool = false) -> [TrainingPlan] {
        let plans = completed ? index.plans.filter { $0.completedID != nil } : Array(pendingPlans)
        return plans
            .map { ($0, $0.scheduledDate(in: calendar)) }
            .sorted { completed ? $0.1 > $1.1 : $0.1 < $1.1 }.map { $0.0 }
    }

    /// Both Today and Train use the selected civil day, including DST transitions.
    /// Sort the day's pending items only. Preserve custom order for equal times.
    public func plans(on date: Date, calendar: Calendar) -> [TrainingPlan] {
        guard !index.plans.isEmpty, let day = calendar.dateInterval(of: .day, for: date) else { return [] }
        let key = DayClock(calendar.timeZone).key(date)
        return pendingPlans.filter { $0.matches(day: day, key: key) }.sorted {
            if $0.hasTime != $1.hasTime { return !$0.hasTime }
            return $0.hasTime && $0.date < $1.date
        }
    }

    #if targetEnvironment(simulator)
    @ObservationIgnored public var simulateOutdoorRun = false

    public func prepareHybridWeek(_ date: Date, calendar: Calendar) async {
        guard isReady, index.plans.isEmpty, let routine = index.routines.dropFirst().first else { return }
        var draft = TrainingWeekPlan(start: date)
        draft.days[(calendar.component(.weekday, from: date) + 5) % 7] = .init(lift: 45, cardio: 20, routineID: routine.id)
        guard let plans = draft.build(calendar: calendar, routines: index.routines) else { return }
        await editIndex { _ = $0.scheduleBlock(plans, calendar: calendar) }
    }

    public func prepareExampleDay(_ date: Date, calendar: Calendar) async {
        await restore()
        guard isReady, index.plans.isEmpty, let routine = index.routines.dropFirst().first,
              let evening = calendar.date(bySettingHour: 20, minute: 30, second: 0, of: date),
              let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: date),
              let tomorrow = calendar.date(byAdding: .day, value: 1, to: morning) else { return }
        await editIndex { index in
            let strength = TrainingPlan(date: calendar.startOfDay(for: date), title: routine.name,
                                        remind: false, routineID: routine.id, calendar: calendar)
            let run = TrainingPlan(date: evening, title: "Easy run", remind: false, hasTime: true, sport: "Running")
            let stretch = TrainingPlan(date: tomorrow, title: "Stretching", remind: false, hasTime: true, sport: "Stretching")
            for plan in [strength, run, stretch] { _ = index.savePlan(plan, replacing: nil) }
        }
    }
    #endif

    public var latestID: UUID? { index.summaries.first?.id }
    /// Gate external imports and undo until the source timeline is loaded and idle.
    public var canRefreshHistory: Bool { isReady && !busy && !isActive && !isPresented && session == nil }
    /// Recovery is restricted by the host to returning from a failed
    /// restored library to its original. It grants no import or edit rights.
    public var canLeaveFailedRestore: Bool {
        restoreFailed && !isReady && !restoring && !busy && !isActive && !isPresented && session == nil
    }
    private var restoreFailed = false

    public var recentWorkoutCount: Int { index.summaries.count }

    private(set) var index = TrainingIndex() {
        didSet {
            previousSets.removeAll(keepingCapacity: false)
            outlines.removeAll(keepingCapacity: false)
            historyRevision &+= 1
        }
    }
    @ObservationIgnored var outlines: [UUID: WorkoutOutline?] = [:]
    private(set) var historyRevision: UInt64 = 0
    @ObservationIgnored private var previousSets: [UUID: Performance?] = [:]

    func previousPerformance(for id: UUID) -> Performance? {
        if let cached = previousSets[id] { return cached }
        let result = index.summaries.lazy.compactMap { $0.performance.first { $0.exerciseID == id } }.first
        previousSets.updateValue(result, forKey: id)
        return result
    }
    // Screens observe structural changes only. Sensor mutations update the same
    // underlying session in place and notify the live readouts independently.
    @ObservationIgnored private var stream: TrainingSession?
    @ObservationIgnored private var pendingSamples = false

    // Retain unlogged fields while the full-screen logger is minimized.
    // They never become part of a checkpoint, activity or published snapshot.
    var liftDrafts = LiftDrafts()

    private(set) var session: TrainingSession? {
        get {
            access(keyPath: \.session)
            return stream
        }
        set {
            if stream?.id != newValue?.id { liftDrafts = LiftDrafts() }
            withMutation(keyPath: \.session) { stream = newValue }
        }
    }

    var measuredSession: TrainingSession? { live == nil ? nil : stream }
    private(set) var units = Units(metric: false)
    private(set) var maximumHR = 190
    private(set) var restingHR: Double?
    private(set) var screen: TrainingScreen = .setup(TrainingLaunch())
    private(set) var busy = false
    public private(set) var restoring = false
    private(set) var gpsMessage: String?
    private(set) var checkpointMessage: String?
    private(set) var recentPulse: TrainingPulse?
    @ObservationIgnored private(set) var workbook: (@Sendable (Data) throws -> [String: Data])?
    @ObservationIgnored private var analyze: (@Sendable (TrainingRecord) async throws -> WorkoutReport)?
    @ObservationIgnored private var loadHeartDetails: (@Sendable (TrainingRecord) async throws -> WorkoutHeartDetails)?
    @ObservationIgnored private var correct: TrainingPersistence.Correct?
    @ObservationIgnored private var remove: (@Sendable (UUID, [String: Data?]) async throws -> Void)?
    @ObservationIgnored private var db: TrainingPersistence?
    @ObservationIgnored private var publish: @MainActor (TrainingLive?) -> Void = { _ in }
    @ObservationIgnored private(set) var reminderState: @MainActor (TrainingPlan) -> PlanReminderState = { _ in .unavailable }
    @ObservationIgnored private var schedule: @MainActor ([TrainingPlan]) -> Void = { _ in }
    @ObservationIgnored private var cue: @MainActor (TrainingCue) -> Void = { _ in }
    @ObservationIgnored private var lastSaved = Date.distantPast
    @ObservationIgnored private var writing: Task<Void, Never>?
    @ObservationIgnored private var restoration: Task<Void, Never>?
    private enum LaunchRoute { case session, plan(UUID) }
    @ObservationIgnored private var pendingRoute: LaunchRoute?
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var writeSeq = 0
    @ObservationIgnored private var displayToken = UUID()
    #if os(iOS)
        @ObservationIgnored private var location: TrainingLocation?
    #endif

    private let legacyDefaults: UserDefaults
    public convenience init() { self.init(legacyDefaults: .standard) }
    init(legacyDefaults: UserDefaults) { self.legacyDefaults = legacyDefaults }

    /// Closure owners must bind reads and writes to a single source. Never resolve "current"
    /// a second time mid-write. The host completion handler must upsert by TrainingRecord.id.
    public func configure(
        load: @escaping @Sendable (String) async throws -> Data?,
        save: @escaping @Sendable (String, Data) async throws -> Void,
        saveDraft: (@Sendable (Data, [String: Data], UUID?) async throws -> Void)? = nil,
        publish: @escaping @MainActor (TrainingLive?) -> Void,
        complete: @escaping @Sendable (TrainingRecord) async throws -> Void,
        legacyLift: @escaping @Sendable () async throws -> Data? = { nil },
        onSchedule: @escaping @MainActor ([TrainingPlan]) -> Void = { _ in },
        reminderState: @escaping @MainActor (TrainingPlan) -> PlanReminderState = { _ in .unavailable },
        legacyWorkouts: @escaping @Sendable () async throws -> [TrainingRecord] = { [] },
        legacyZones: @escaping @Sendable (TrainingRecord) async throws -> ImportedZoneSplit? = { _ in nil },
        enrich: @escaping @Sendable (TrainingRecord) async throws -> TrainingRecord = { $0 },
        onCue: @escaping @MainActor (TrainingCue) -> Void = { _ in },
        loadRecorded: @escaping @Sendable (UUID) async throws -> TrainingRecord? = { _ in nil },
        workbook: (@Sendable (Data) throws -> [String: Data])? = nil,
        remove: (@Sendable (UUID, [String: Data?]) async throws -> Void)? = nil,
        analyze: (@Sendable (TrainingRecord) async throws -> WorkoutReport)? = nil,
        heartDetails: (@Sendable (TrainingRecord) async throws -> WorkoutHeartDetails)? = nil,
        allowLegacyWorkoutReview: Bool = false,
        removedImportWorkouts: @escaping @Sendable () async throws -> Set<UUID> = { [] },
        reconcileRemovedWorkouts: (@Sendable (Set<UUID>, [String: Data?]) async throws -> Void)? = nil,
        correct: (@Sendable (TrainingRecord, Data, Data, [String: Data?]) async throws -> Void)? = nil
    ) {
        reset()
        db = TrainingPersistence(
            load: load, save: save, saveDraft: saveDraft, complete: complete, legacyLift: legacyLift,
            legacyWorkouts: legacyWorkouts, legacyZones: legacyZones, enrich: enrich, loadRecorded: loadRecorded,
            removedImportWorkouts: removedImportWorkouts, reconcileRemovedWorkouts: reconcileRemovedWorkouts)
        self.workbook = workbook
        self.correct = correct
        self.remove = remove
        self.analyze = analyze
        loadHeartDetails = heartDetails
        self.allowLegacyWorkoutReview = allowLegacyWorkoutReview
        self.publish = publish
        schedule = onSchedule
        self.reminderState = reminderState
        cue = onCue
    }

    public func reset() {
        #if targetEnvironment(simulator)
        simulateOutdoorRun = false
        #endif
        configurationID = UUID()
        editingLift = false
        editors.removeAll()
        workbook = nil
        correct = nil
        remove = nil
        analyze = nil
        loadHeartDetails = nil
        interrupted = nil
        allowLegacyWorkoutReview = false
        restingHR = nil
        maximumHR = 190
        lastSaved = .distantPast
        pendingSamples = false
        if let previous = db {
            Task { await previous.invalidate() }
            if live != nil { publish(nil) }
        }
        restoration?.cancel()
        restoration = nil
        pendingRoute = nil
        writing?.cancel()
        writing = nil
        stopTimersAndGPS()
        writeSeq += 1
        db = nil
        displayToken = UUID()
        screen = .setup(TrainingLaunch())
        live = nil
        isActive = false
        recentPulse = nil
        session = nil
        index = TrainingIndex()
        restoring = false
        restoreFailed = false
        isReady = false
        isPresented = false
        busy = false
        errorMessage = nil
        checkpointMessage = nil
        gpsMessage = nil
        publish = { _ in }
        schedule = { _ in }
        reminderState = { _ in .unavailable }
        cue = { _ in }
    }

    public func setProfile(maxHR: Int, metric: Bool, strain100: Bool = false, restingHR: Double? = nil) {
        self.restingHR = restingHR
        if (80...245).contains(maxHR) { maximumHR = maxHR }
        if units.metric != metric || units.strain100 != strain100 {
            if units.metric != metric, stream?.isLift == true { liftDrafts.invalidateLoads() }
            units = Units(metric: metric, strain100: strain100)
        }
    }

    /// An active draft (including v2 Lift) is fully restored before this returns.
    /// For an idle source, allow Today to open while Train finishes in the background.
    public func prepareForLaunch() async {
        guard !isReady else { return }
        if let restoration { await restoration.value; return }
        let (gate, release) = AsyncStream<Void>.makeStream()
        startRestore(idle: { release.finish() })
        for await _ in gate {}
        if Task.isCancelled { await restoration?.value }
    }

    /// Join an in-flight restore or explicitly retry a prior failure once.
    public func restore() async {
        guard !isReady else { return }
        if restoration == nil { startRestore(idle: nil) }
        await restoration?.value
    }

    private func startRestore(idle: (@Sendable () -> Void)?) {
        guard let db else {
            report(TrainingProblem.offline)
            idle?()
            return
        }
        restoring = true
        restoreFailed = false
        errorMessage = nil
        let maximum = maximumHR
        restoration = Task(priority: idle == nil ? .userInitiated : .utility) { [weak self] in
            // AsyncStream.finish is idempotent. Also release for failures,
            // cancellation and active drafts after model installation.
            defer { idle?() }
            do {
                let result = try await db.restore(maxHR: maximum, idle: idle)
                guard let self, self.db === db else { return }
                self.install(result.0, active: result.1)
            } catch {
                guard let self, self.db === db else { return }
                self.restoring = false
                self.restoreFailed = true
                self.restoration = nil
                self.report(error)
            }
        }
    }

    private func install(_ archive: TrainingIndex, active: TrainingSession?) {
        restoration = nil
        let route = pendingRoute
        pendingRoute = nil
        index = archive
        session = active
        if active == nil, allowLegacyWorkoutReview {
            interrupted = InterruptedWorkout.proposal(in: legacyDefaults, now: Date(), index: archive)
        }
        isReady = true
        restoring = false
        schedule(scheduled)
        if let active {
            isActive = true
            screen = active.ending || active.interruptedReview == true ? .review : .live
            isPresented = true
            if active.interruptedReview == true && !active.ending {
                live = active.live(at: .now)
            } else if !active.ending {
                publishState(now: Date(), restart: true)
                wireLocation()
            }
        }
        if active == nil {
            switch route {
            case .plan(let id): openPlan(id)
            case .session: openSession()
            case nil: break
            }
        }
    }

    public func background() {
        if pendingSamples || checkpointMessage != nil { checkpoint() }
    }

    public func foreground() {
        guard session?.ending == false, session?.interruptedReview != true else { return }
        publishState(now: Date(), restart: true)
        wireLocation()
    }

    public func ingest(bpm: Int, at date: Date) {
        guard (20...250).contains(bpm), date.timeIntervalSinceReferenceDate.isFinite,
            date <= Date().addingTimeInterval(2),
            date > (recentPulse?.date ?? .distantPast)
        else { return }
        recentPulse = TrainingPulse(date: date, bpm: bpm, segment: 0)
        guard let start = stream?.currentStart, date >= start, !busy,
            let maxHR = stream?.maxHR
        else { return }
        let previous = stream?.heart.previous?.date
        guard stream?.heart.add(bpm: bpm, at: date, maxHR: maxHR, restingHR: restingHR) == true else { return }
        pendingSamples = true
        let now = Date()
        // Account for every reading, but avoid rebuilding an ActivityKit
        // payload for subsecond bursts from a single sensor second.
        if previous?.timeIntervalSince1970.rounded(.down) != date.timeIntervalSince1970.rounded(.down) {
            publishState(now: now)
        }
        if now.timeIntervalSince(lastSaved) >= 30 { checkpoint() }
    }

    func ingest(point: TrainingPoint, now: Date = .now) {
        guard !busy, stream?.gps == true, let start = stream?.currentStart, point.date >= start,
            (-1...30).contains(now.timeIntervalSince(point.date)), let sport = stream?.sport,
            stream?.track.accept(point, sport: sport) == true
        else { return }
        pendingSamples = true
        if gpsMessage != nil { gpsMessage = nil }
        if now.timeIntervalSince(lastSaved) >= 15 { checkpoint() }
        if live == nil || now.timeIntervalSince(live?.asOf ?? .distantPast) >= 1 {
            publishState(now: now)
        }
    }

    /// Activity commands carry the exact version rendered by the widget. Persist before
    /// acknowledging so suspended or relaunched processes cannot replay a successful action.
    public func perform(_ action: TrainingCommand, sessionID: UUID, expected: String) async throws {
        guard let db, !busy, controllableLive?.id == sessionID, session?.controlToken(at: Date()) == expected else {
            throw TrainingProblem.stale
        }
        busy = true
        defer { if self.db === db { busy = false } }
        await writing?.value
        try Task.checkCancellation()
        let now = Date()
        guard self.db === db, controllableLive?.id == sessionID, var updated = session, updated.id == sessionID,
            updated.controlToken(at: now) == expected, updated.apply(action, at: now)
        else {
            throw TrainingProblem.stale
        }
        let blocks = try await db.checkpoint(updated)
        guard self.db === db, session?.id == sessionID else { throw TrainingProblem.stale }
        if blocks > updated.track.blocks {
            updated.track.tail.removeFirst((blocks - updated.track.blocks) * TrainingTrack.blockSize)
            updated.track.blocks = blocks
        }
        session = updated
        lastSaved = now
        pendingSamples = false
        checkpointMessage = nil
        if action == .resume, case .review = screen { screen = .live }
        if action == .resume || action == .pause { wireLocation() }
        publishState(now: Date(), restart: true)
    }

    public func send(_ command: TrainingCommand, sessionID: UUID) {
        apply(command, id: sessionID, at: Date())
    }

    func apply(_ command: TrainingCommand, id: UUID, at now: Date) {
        guard !busy, session?.id == id, session?.apply(command, at: now) == true else { return }
        if command == .resume, case .review = screen { screen = .live }
        checkpoint()
        if command == .pause || command == .resume { wireLocation() }
        publishState(now: now, restart: true)
    }

    /// Shortcut entry point. Opens a review screen with no countdown, sensor or location effects.
    @discardableResult public func openSetup(lift: Bool) -> Bool {
        guard isReady, !busy, session == nil, !isPresented else { return false }
        if lift {
            setup(TrainingLaunch(sport: "Strength", gps: false, routine: Routine(name: "Quick Lift", items: [])))
        } else {
            setup(TrainingLaunch())
        }
        return true
    }

    /// Opens a silent timer without recording a workout or starting the clock.
    @discardableResult public func openIntervals() -> Bool {
        guard isReady, !busy, session == nil, !isPresented else { return false }
        displayToken = UUID()
        screen = .intervals
        isPresented = true
        return true
    }

    func timerCue(_ feedback: TrainingCue) {
        guard case .intervals = screen, isPresented, session == nil, index.haptics else { return }
        cue(feedback)
    }

    public func openSession() {
        if restoring { pendingRoute = .session; return }
        guard isReady else {
            report(TrainingProblem.offline)
            return
        }
        guard !busy else { return }
        if let session {
            screen = session.ending || session.interruptedReview == true ? .review : .live
            isPresented = true
        } else {
            setup(TrainingLaunch())
        }
    }

    /// Refresh only after the host has committed external imports.
    @discardableResult public func refreshHistory() async -> Bool {
        let source = configurationID
        await restoration?.value
        guard source == configurationID, let db, isReady, session == nil, !busy else { return false }
        busy = true
        defer { if self.db === db { busy = false } }
        do {
            let updated = try await db.refreshing(index)
            guard self.db === db else { return false }
            index = updated
            schedule(scheduled)
            if case .detail(let record) = screen, !updated.summaries.contains(where: { $0.id == record.id }) {
                displayToken = UUID()
                screen = .setup(TrainingLaunch())
                isPresented = false
            }
            return true
        } catch {
            if self.db === db { report(error) }
            return false
        }
    }

    /// Recheck at commit, even if the picker was left open past the deadline.
    /// editIndex handles source changes and storage errors through its own alert.
    func commitPlan(_ candidate: TrainingPlan?, replacing previous: TrainingPlan?, now: Date = .now)
        async throws(PlanSaveIssue) -> TrainingPlan?
    {
        guard let candidate else { throw .changed }
        guard !candidate.remind || candidate.date > now else { throw .expired }
        var next = index
        guard next.savePlan(candidate, replacing: previous) else { throw .changed }
        guard await editIndex({ $0 = next }) else { return nil }
        return candidate
    }

    public func openPlan(_ id: UUID) {
        if restoring { pendingRoute = .plan(id); return }
        guard let plan = index.plans.first(where: { $0.id == id && $0.completedID == nil }), plan.validTarget else {
            report(TrainingProblem.missing)
            return
        }
        if let sport = plan.sport {
            setup(TrainingLaunch(sport: sport, gps: false, plan: plan))
        } else if let routine = index.routines.first(where: { $0.id == plan.routineID }) {
            setup(TrainingLaunch(sport: "Strength", gps: false, routine: routine, plan: plan))
        } else {
            report(TrainingProblem.missing)
        }
    }

    func analysis(for record: TrainingRecord) async throws -> WorkoutReport? {
        guard let db, let analyze else { return nil }
        let report = try await analyze(record)
        guard self.db === db else { throw TrainingProblem.stale }
        try Task.checkCancellation()
        return report
    }

    func heartDetails(for record: TrainingRecord) async throws -> WorkoutHeartDetails? {
        guard let db, let loadHeartDetails else { return nil }
        let details = try await loadHeartDetails(record)
        guard self.db === db, index.summaries.contains(where: { $0.id == record.id }) else {
            throw TrainingProblem.stale
        }
        try Task.checkCancellation()
        return details
    }

    public func record(_ id: UUID) async throws -> TrainingRecord {
        guard let db, isReady, index.summaries.contains(where: { $0.id == id }) else { throw TrainingProblem.missing }
        let value = try await db.detail(id, page: index.imported?[id])
        guard self.db === db, index.summaries.contains(where: { $0.id == id }) else { throw TrainingProblem.stale }
        return value
    }

    public func openDetail(_ id: UUID) async {
        guard !Task.isCancelled, !busy, !hasPendingEditor, !isPresented || session == nil else { return }
        // Claim before joining launch. An older waiter must not reclaim the
        // screen if a different route wins while both are waiting for history.
        let token = UUID()
        displayToken = token
        if let restoration {
            pendingRoute = nil
            await restoration.value
            guard !Task.isCancelled, token == displayToken, isReady, !isPresented, !busy, !hasPendingEditor else { return }
        }
        guard let db, isReady, index.summaries.contains(where: { $0.id == id }) else {
            report(TrainingProblem.missing)
            return
        }
        do {
            let record = try await db.detail(id, page: index.imported?[id])
            guard !Task.isCancelled, self.db === db, token == displayToken, !hasPendingEditor,
                  index.summaries.contains(where: { $0.id == id }) else { return }
            screen = .detail(record)
            isPresented = true
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, self.db === db, token == displayToken, !hasPendingEditor else { return }
            report(error)
        }
    }

    func setup(_ launch: TrainingLaunch, startImmediately: Bool = false) {
        guard isReady, !busy, !editingLift else { return }
        guard session == nil else {
            report(TrainingProblem.collision)
            return
        }
        displayToken = UUID()
        if startImmediately { countdown(launch) } else { screen = .setup(launch) }
        isPresented = true
    }

    func minimize() {
        guard !busy, !editingLift else { return }
        displayToken = UUID()
        isPresented = false
        if session == nil { screen = .setup(TrainingLaunch()) } else { checkpoint() }
    }

    func countdown(_ launch: TrainingLaunch) {
        guard !busy, isReady, session == nil else { return }
        screen = .countdown(launch, Date().addingTimeInterval(3))
    }

    func beginCountdownIfCurrent(_ deadline: Date) async {
        guard isPresented, case .countdown(let launch, let date) = screen, deadline == date else { return }
        await start(launch, at: Date())
    }

    func start(_ launch: TrainingLaunch, at date: Date) async {
        guard let db, isReady, !busy, session == nil else { return }
        guard !launch.sport.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            launch.routine?.items.isEmpty != true
        else {
            report(TrainingProblem.invalid)
            return
        }
        if let plan = launch.plan {
            guard index.plans.contains(plan), plan.matches(sport: launch.sport, routineID: launch.routine?.id) else {
                minimize()
                report(TrainingProblem.stale)
                return
            }
        }
        busy = true
        displayToken = UUID()
        var fresh = TrainingSession(
            sport: launch.sport, now: date, maximum: maximumHR, gps: launch.gps,
            interval: launch.interval, routine: launch.routine, planID: launch.planID)
        // The display name stays independent of the canonical sport and private plan notes.
        fresh.title = launch.title
        fresh.heart.meter = ActivityMeter(
            maximumHR: Double(maximumHR),
            restingHR: AthleteProfile(restingHR: restingHR).effectiveRestingHR)
        do {
            guard fresh.validInterval else { throw TrainingProblem.invalid }
            _ = try await db.checkpoint(fresh)
            guard self.db === db else { return }
            session = fresh
            isActive = true
            if fresh.planID != nil { schedule(scheduled) }
            lastSaved = date
            pendingSamples = false
            busy = false
            screen = .live
            isPresented = true
            wireLocation()
            publishState(now: date, restart: true)
        } catch {
            guard self.db === db else { return }
            busy = false
            screen = .setup(launch)
            report(error)
        }
    }

    func markLap(at date: Date = .now) {
        guard !busy, let current = session, !current.paused else { return }
        let elapsed = current.elapsed(at: date)
        guard elapsed - (current.laps.last ?? 0) >= 1 else { return }
        session?.laps.append(elapsed)
        checkpoint()
    }

    func changeSession(_ action: (inout TrainingSession) -> Void) {
        guard !busy, session?.ending == false else { return }
        if var updated = session {
            action(&updated)
            session = updated
            checkpoint()
            publishState(now: Date(), restart: true)
        }
    }

    func review() {
        guard !busy, let current = session, current.paused else { return }
        screen = .review
    }

    func returnToLive() {
        guard !busy, session?.ending == false else { return }
        if session?.interruptedReview == true {
            session?.interruptedReview = nil
            publishState(now: Date(), restart: true)
        }
        screen = .live
    }

    /// Presents an editable draft. Nothing is written until the user confirms.
    @discardableResult
    public func reviewCandidate(sport: String, start: Date, end: Date) -> Bool {
        let title = sport.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isReady, !isPresented, session == nil, !busy, !title.isEmpty,
            (1...86_400).contains(end.timeIntervalSince(start)), end <= Date()
        else { return false }
        displayToken = UUID()
        screen = .candidate(title, start, end)
        isPresented = true
        return true
    }

    func reviewInterrupted() {
        guard isReady, !isPresented, session == nil, !busy, let interrupted else { return }
        guard
            interrupted.workingPeriods(start: interrupted.start, end: interrupted.end, now: Date(), index: index) != nil
        else {
            self.interrupted = nil
            return
        }
        displayToken = UUID()
        screen = .interrupted(interrupted)
        isPresented = true
    }

    func hideInterrupted() { interrupted = nil }

    func canCorrect(_ record: TrainingRecord) -> Bool {
        correct != nil && isReady && session == nil && index.imported?[record.id] == nil
            && record.isLift && record.reviewedLegacyWorkout != true && !record.sets.isEmpty
            && record.start < record.end && record.end.timeIntervalSince(record.start) <= 7 * 86_400
            && index.summaries.contains { $0.id == record.id && $0.isLift }
    }

    func correctLift(_ draft: LiftCorrection) async throws {
        guard let db, let correct, !busy, draft.source == configurationID, isPresented,
            case .detail(let shown) = screen, shown == draft.original, canCorrect(shown)
        else { throw TrainingProblem.stale }
        busy = true
        displayToken = UUID()
        defer { if self.db === db { busy = false } }
        let (saved, updated) = try await db.correcting(draft, in: index, commit: correct)
        guard self.db === db else { throw TrainingProblem.stale }
        index = updated
        if case .detail(let current) = screen, current == shown { screen = .detail(saved) }
    }

    func canRemove(_ id: UUID) -> Bool {
        remove != nil && isReady && session == nil && index.imported?[id] == nil
            && index.summaries.contains { $0.id == id }
    }

    func removeWorkout(_ id: UUID) async {
        guard let db, let remove, !busy, !editingLift, canRemove(id), case .detail(let shown) = screen, shown.id == id else { return }
        busy = true
        do {
            let updated = try await db.removing(id, from: index, remove: remove)
            guard self.db === db else { return }
            index = updated
            schedule(scheduled)
            busy = false
            minimize()
        } catch {
            guard self.db === db else { return }
            busy = false
            report(error)
        }
    }

    func saveManual(
        sport: String, start: Date, end: Date, meters: Double, note: String, legacy: InterruptedWorkout? = nil
    ) async {
        guard !busy, session == nil, isReady, start < end, end <= .now,
            (0...86_400).contains(end.timeIntervalSince(start)), (0...1_000_000).contains(meters),
            !sport.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            report(TrainingProblem.invalid)
            return
        }
        var manual = TrainingSession(sport: sport, now: start, maximum: maximumHR)
        manual.isManual = true
        manual.track.meters = meters
        manual.apply(.pause, at: end)
        if let legacy {
            guard case .interrupted(let current) = screen, current == legacy, interrupted == legacy, isPresented,
                let periods = legacy.workingPeriods(start: start, end: end, now: .now, index: index)
            else {
                report(TrainingProblem.collision)
                return
            }
            manual.legacyReviewID = legacy.id
            manual.periods = periods
            manual.activeSeconds = periods.reduce(0) { $0 + $1.duration }
        }
        session = manual
        isActive = true
        screen = .review
        isPresented = true
        await finish(title: sport, note: note, effort: nil)
    }

    func finish(title: String, note: String, effort: Int?, treadmill: TreadmillDistance? = nil,
                reviewToken: String? = nil) async {
        guard let db, !busy, var current = session, current.paused else { return }
        // A Live Activity resume and pause can invalidate an already displayed review.
        if let reviewToken, reviewToken != current.controlToken(at: .now) { return }
        if let treadmill, !current.ending {
            guard current.acceptsTreadmillDistance, reviewToken != nil else { return }
            current.track.meters = treadmill.meters
        }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !current.isLift || !current.sets.isEmpty, current.activeSeconds > 0 else {
            report(TrainingProblem.invalid)
            return
        }
        busy = true
        stopTimersAndGPS()
        if !current.ending {
            current.title = trimmed.isEmpty ? current.title : String(trimmed.prefix(120))
            current.note = String(note.prefix(4000))
            current.effort = effort.flatMap { (1...10).contains($0) ? $0 : nil }
            current.ending = true
            session = current
        }
        await writing?.value
        guard self.db === db else { return }
        do {
            let (record, archive) = try await db.finish(current, index: index)
            guard self.db === db else { return }
            index = archive
            if current.legacyReviewID != nil { interrupted = nil }
            session = nil
            schedule(scheduled)
            live = nil
            isActive = false
            publish(nil)
            checkpointMessage = nil
            busy = false
            screen = .receipt(record)
            isPresented = true
        } catch {
            guard self.db === db else { return }
            busy = false
            report(error)
        }
    }

    func showDetail(_ record: TrainingRecord) { screen = .detail(record) }

    func discard() async {
        guard let db, !busy, let current = session, current.paused, !current.ending else { return }
        busy = true
        await writing?.value
        guard self.db === db else { return }
        do {
            try await db.clear(session ?? current)
            guard self.db === db else { return }
            stopTimersAndGPS()
            live = nil
            isActive = false
            publish(nil)
            session = nil
            if current.planID != nil { schedule(scheduled) }
            checkpointMessage = nil
            busy = false
            minimize()
        } catch {
            guard self.db === db else { return }
            busy = false
            report(error)
        }
    }

    @discardableResult
    func editIndex(_ action: (inout TrainingIndex) -> Void) async -> Bool {
        guard let db, isReady, session == nil, !busy else {
            report(TrainingProblem.collision)
            return false
        }
        var next = index
        action(&next)
        busy = true
        do {
            try await db.store(next)
            guard self.db === db else { return false }
            index = next
            schedule(scheduled)
            busy = false
            return true
        } catch {
            guard self.db === db else { return false }
            busy = false
            report(error)
            return false
        }
    }

    func checkpoint() {
        guard !busy, let db, let captured = session, !captured.ending else { return }
        lastSaved = .now
        pendingSamples = false
        writeSeq += 1
        let sequence = writeSeq
        let previous = writing
        writing = Task { [weak self] in
            await previous?.value
            guard let self, self.db === db, self.writeSeq == sequence, self.stream?.id == captured.id else { return }
            do {
                let blocks = try await db.checkpoint(captured)
                guard self.db === db, self.session?.id == captured.id else { return }
                if let existing = self.stream?.track.blocks, blocks > existing {
                    self.stream?.track.tail.removeFirst((blocks - existing) * TrainingTrack.blockSize)
                    self.stream?.track.blocks = blocks
                }
                if self.checkpointMessage != nil { self.checkpointMessage = nil }
            } catch {
                guard self.db === db else { return }
                self.checkpointMessage = "Changes are on this screen only. Tap to retry saving."
            }
            if self.writeSeq == sequence { self.writing = nil }
        }
    }

    public func flush() async {
        // background() may already have enqueued exactly this snapshot.
        guard let db else { return }
        background()
        while let task = writing, self.db === db {
            let sequence = writeSeq
            await task.value
            if sequence == writeSeq { break }
        }
    }

    func dismissError() { errorMessage = nil }
    func report(_ error: Error) {
        errorMessage =
            (error as? TrainingProblem)?.localizedDescription
            ?? (error as? PlanProblem)?.localizedDescription
            ?? "Training couldn’t access your saved data. Please retry."
    }

    private func stopTimersAndGPS() {
        cueTask?.cancel()
        cueTask = nil
        #if os(iOS)
            location?.stop()
            location = nil
        #endif
        gpsMessage = nil
    }

    private func wireLocation() {
        #if os(iOS)
            #if targetEnvironment(simulator)
            if simulateOutdoorRun { return }
            #endif
            guard let session, session.gps, !session.paused else {
                location?.stop()
                location = nil
                gpsMessage = nil
                return
            }
            guard location == nil else { return }
            let source = TrainingLocation()
            let id = session.id
            source.onPoint = { [weak self] point in
                guard self?.session?.id == id else { return }
                self?.ingest(point: point)
            }
            source.onMessage = { [weak self] text in
                guard self?.session?.id == id else { return }
                self?.gpsMessage = text
            }
            location = source
            source.start(sport: session.sport)
        #endif
    }

    private func publishState(now: Date, restart: Bool = false) {
        // Drop expired deadlines so the Lift rest clock stops ticking after suspension.
        if let deadline = stream?.restUntil, deadline <= now { session?.expireRest(at: now) }
        guard let session, !session.ending else { return }
        let snapshot = session.live(at: now)
        live = snapshot
        publish(snapshot)
        if restart { armCue(session, now: now) }
    }

    /// Only wake at an actual phase or rest boundary. The workout clock never depends on this task.
    private func armCue(_ session: TrainingSession, now: Date) {
        cueTask?.cancel()
        cueTask = nil
        guard !session.paused else { return }
        let boundary: Date
        let next: TrainingCue
        if let until = session.restUntil, until > now {
            boundary = until
            next = .restComplete
        } else if let interval = session.interval, let phase = interval.phase(at: session.elapsed(at: now)) {
            let elapsed = session.elapsed(at: now)
            boundary = now.addingTimeInterval(Double(phase.remaining) - elapsed.truncatingRemainder(dividingBy: 1))
            if phase.round == interval.rounds && phase.title == "Work" {
                next = .intervalsComplete
            } else {
                next = phase.title == "Work" && interval.recovery > 0 ? .recover : .work
            }
        } else {
            return
        }
        let id = session.id
        cueTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0.01, boundary.timeIntervalSinceNow))) } catch { return }
            guard let self, !Task.isCancelled, self.session?.id == id, self.session?.paused == false else { return }
            let date = Date()
            if self.index.haptics, (0...3).contains(date.timeIntervalSince(boundary)) {
                self.cue(next)
            }
            self.publishState(now: date, restart: true)
        }
    }
}
