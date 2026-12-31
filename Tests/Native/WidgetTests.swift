#if targetEnvironment(simulator)
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
import WidgetKit
@testable import NOOP

struct WidgetTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let now = DayClock().start(of: Date()).addingTimeInterval(43_200)
    private var cache: WidgetCache { WidgetCache(url: root.appending(path: "test.plist")) }
    private let original = WidgetCache.Scope(owner: "a", generation: 5, vitals: true, coach: true)
    private let restricted = WidgetCache.Scope(owner: "a", generation: 5, vitals: false, coach: false)

    @Test func sessionAndSleepChangesRefreshToday() throws {
        var value = scores
        value.sessions = [.init(id: UUID(), title: "Running", strength: false, minutes: 30)]
        #expect(value.changedKinds(since: scores) == [.today])
        var edited = value
        edited.sleepMinutes = 495
        #expect(edited.changedKinds(since: value) == [.today])
        let encoded = try PropertyListEncoder().encode(edited)
        #expect(try PropertyListDecoder().decode(Glance.self, from: encoded) == edited)
    }

    private var scores: Glance {
        Glance(day: DayClock().key(now), updated: now, recovery: 84, strain: 12.6, sleep: 92,
               target: 14.8, stress: 1.2, bpm: nil, measured: nil, battery: 78, highScale: false)
    }
    @Test @MainActor func cachedBatteryKeepsItsObservationTimeAcrossWidgetsAndReopening() throws {
        let wrist = Wrist()
        let stamp = now.addingTimeInterval(-7199)
        wrist.cachedBattery([.init(.battery, at: stamp, value: 78, transport: "event")], now: now)
        wrist.cachedBattery([.init(.battery, at: now.addingTimeInterval(90), value: 91, transport: "event")], now: now)
        #expect(wrist.batteryAt == stamp && wrist.bandLevel(at: now) == 78)
        let expired = now.addingTimeInterval(1)
        #expect(wrist.bandLevel(at: expired) == nil)
        #expect(wrist.battery == 78)
        // Older widget payloads had only a publication date.
        let old = try PropertyListDecoder().decode(Glance.self, from: PropertyListEncoder().encode(scores))
        #expect(old.bandLevel(at: now) == nil)
        var glance = old
        glance.batteryAt = stamp
        #expect(glance.bandLevel(at: now) == 78)
        #expect(glance.bandLevel(at: expired) == nil)
        #expect(glance.changedKinds(since: old) == [.today])
        var renewed = glance
        renewed.batteryAt = now
        #expect(renewed.changedKinds(since: glance) == [.today])
        #expect(renewed.bandLevel(at: expired) == 78)
    }

    private var full: Glance {
        var sample = scores
        sample.trace = (-3...0).map { SignalPoint(now.addingTimeInterval(Double($0)), 65) }
        sample.hrv = 52
        sample.coach = WidgetAdvice(title: "Morning", text: "Sample", evidence: "Score",
                                    generatedAt: now, expiresAt: now.addingTimeInterval(300))
        return sample
    }

    @Test func withdrawingSharingRemovingDetailsOrChangingSourceRejectsLateWrites() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try !cache.prepare(original))
        try cache.save(full, for: original)
        #expect(try !cache.prepare(original))
        #expect(cache.read(at: now) == full)
        #expect(try cache.prepare(restricted))
        #expect(cache.read(at: now) == nil)
        #expect(throws: WidgetCache.Failure.expiredScope) { try cache.save(full, for: original) }
        #expect(throws: WidgetCache.Failure.excessiveData) { try cache.save(full, for: restricted) }
        var coachOnly = scores
        coachOnly.coach = full.coach
        #expect(throws: WidgetCache.Failure.excessiveData) { try cache.save(coachOnly, for: restricted) }
        try cache.save(scores, for: restricted)
        let payload = try Data(contentsOf: cache.url)
        for next in [WidgetCache.Scope(owner: "b", generation: 5, vitals: false, coach: false),
                     WidgetCache.Scope(owner: "a", generation: 6, vitals: false, coach: false)] {
            #expect(try cache.prepare(next))
            try payload.write(to: cache.url)
            #expect(cache.read(at: now) == nil)
            #expect(throws: WidgetCache.Failure.expiredScope) { try cache.save(scores, for: restricted) }
        }
        #expect(try cache.prepare(nil))
        #expect(!FileManager.default.fileExists(atPath: cache.permission.path))
        #expect(!FileManager.default.fileExists(atPath: cache.url.path))
        try payload.write(to: cache.url)
        #expect(cache.read(at: now) == nil)
        #expect(try cache.prepare(nil))
    }

    @Test @MainActor func publisherReopensWithSharingRevokedAndDoesNotPollWidgetKit() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.prepare(original)
        try cache.save(full, for: original)
        let url = cache.url
        var reloads = 0
        let publisher = WidgetPublisher(destination: { url }, reload: { _ in reloads += 1 })
        publisher.configure(nil)
        #expect(cache.read(at: now) == nil)
        publisher.configure(nil)
        #expect(reloads == 1)
        publisher.configure(original)
        try cache.save(full, for: original)
        publisher.configure(original)
        #expect(cache.read(at: now) == full)
        publisher.revoke()
        #expect(cache.read(at: now) == nil)
        #expect(publisher.issue == nil)
        #expect(reloads == 2)
    }

    @Test @MainActor func failedRevocationStaysVisibleUntilTheOldPayloadIsRemoved() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var destination: URL? = cache.url
        let publisher = WidgetPublisher(destination: { destination }, reload: { _ in })
        publisher.configure(original)
        try cache.save(full, for: original)
        destination = nil
        publisher.configure(nil)
        #expect(publisher.issue != nil)
        publisher.configure(nil)
        #expect(publisher.issue != nil)
        destination = cache.url
        publisher.configure(original)
        #expect(publisher.issue == nil)
        #expect(cache.read(at: now) == nil)
        try cache.save(full, for: original)
        destination = nil
        publisher.configure(restricted)
        #expect(publisher.issue != nil)
        publisher.configure(nil)
        #expect(publisher.issue != nil)
        destination = cache.url
        publisher.configure(nil)
        #expect(publisher.issue == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.permission.path))
        #expect(!FileManager.default.fileExists(atPath: cache.url.path))
    }

    @Test @MainActor func restartingAfterFailedCoachRemovalDoesNotRestoreTheOldBrief() throws {
        let suite = "NOOP3.widget.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let url = cache.url
        try cache.prepare(original)
        try cache.save(full, for: original)
        let blocked = WidgetPublisher(destination: { nil }, retryStore: defaults, reload: { _ in })
        blocked.revoke()
        #expect(blocked.issue != nil)
        let reopened = WidgetPublisher(destination: { url }, retryStore: defaults, reload: { _ in })
        reopened.configure(original)
        #expect(reopened.issue == nil)
        #expect(cache.read(at: now) == nil)
        try cache.save(scores, for: original)
        let fresh = WidgetPublisher(destination: { url }, retryStore: defaults, reload: { _ in })
        fresh.configure(original)
        #expect(cache.read(at: now) == scores)
    }

    @Test func widgetReaderChecksPermissionsEvenWithMatchingScope() throws {
        struct Record: Encodable {
            let scope: WidgetCache.Scope
            let value: Glance
        }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.prepare(restricted)
        var vitals = scores
        vitals.trace = full.trace
        var advice = scores
        advice.coach = full.coach
        for sample in [vitals, advice] {
            try PropertyListEncoder().encode(Record(scope: restricted, value: sample)).write(to: cache.url)
            #expect(cache.read(at: now) == nil)
        }
    }

    @Test @MainActor func pulseProjectionKeepsTheLatestPointAndItsTimeInRange() {
        let minute = SignalPoint(now.addingTimeInterval(-15), 83)
        let series = SignalSeries([SignalPoint(now.addingTimeInterval(-3_601), 75), minute])
        let direct = SignalPoint(now, 127)
        let tie = SignalPoint(minute.at, 90)
        let older = SignalPoint(now.addingTimeInterval(-17), 99)
        #expect(WidgetPublisher.trace(series, wrist: direct, now: now) == [minute, direct])
        #expect(WidgetPublisher.trace(series, wrist: tie, now: now) == [tie])
        #expect(WidgetPublisher.trace(series, wrist: older, now: now) == [minute])
        #expect(WidgetPublisher.trace(SignalSeries([]), wrist: direct, now: now.addingTimeInterval(901)).isEmpty)
    }

    @Test func clockFormatIsAdditiveAndDoesNotMoveTimersOrChangeScores() throws {
        let old = LiveStatus(title: "Lift", detail: "Set 1", elapsed: 625, asOf: now, restUntil: now.addingTimeInterval(50))
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let legacy = try decoder.decode(LiveStatus.self, from: encoder.encode(old))
        #expect(legacy.clockDisplay == nil)
        var current = legacy
        current.clockDisplay = .twentyFourHour
        #expect(current.shouldReplace(legacy, kind: .lift))
        #expect(current.timerOrigin == old.timerOrigin && current.expires(for: .lift) == old.expires(for: .lift))
        #expect(current.controlKey == legacy.controlKey)
        var snapshot = try decoder.decode(Glance.self, from: encoder.encode(scores))
        #expect(snapshot.clockDisplay == nil)
        snapshot.clockDisplay = .twentyFourHour
        #expect(snapshot.changedKinds(since: scores) == [.today, .pulse, .coach, .stress])
        #expect(snapshot.recovery == scores.recovery && snapshot.strain == scores.strain)
    }

    @Test func refreshTargetsOnlyFacesWithChangedContent() {
        let sample = full
        #expect(sample.changedKinds(since: nil) == Set(GlanceKind.allCases))
        #expect(sample.changedKinds(since: sample).isEmpty)
        var pulse = sample
        pulse.trace?.append(SignalPoint(now, 155))
        #expect(pulse.changedKinds(since: sample) == [.today, .pulse])
        var trend = sample
        trend.history = [SignalPoint(now, 1.2)]
        #expect(trend.changedKinds(since: sample) == [.today, .stress])
        var morning = sample
        morning.coach = nil
        #expect(morning.changedKinds(since: sample) == [.coach])
        var hrv = sample
        hrv.hrv = 90
        #expect(hrv.changedKinds(since: sample) == [.today])
    }

    @Test func morningRefreshAlsoUpdatesTheScheduledAfterBriefEntry() {
        let morning = full
        var changed = Glance(day: morning.day, updated: now, recovery: 84, strain: 13.1, sleep: 92,
                             target: 14.8, stress: 1.2, bpm: nil, measured: nil, battery: 78, highScale: false)
        changed.trace = morning.trace
        changed.hrv = morning.hrv
        changed.coach = morning.coach
        #expect(changed.brief != morning.brief)
        #expect(changed.changedKinds(since: morning) == [.today, .strain, .coach])
    }

    @Test @MainActor func revertingAnInFlightChangeKeepsTheCommittedWidget() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "widget", model: "WHOOP 4.0"), in: store)
        let url = cache.url
        var requests: [Set<GlanceKind>] = []
        let publisher = WidgetPublisher(destination: { url }, reload: { requests.append($0) })
        publisher.configure(WidgetCache.Scope(owner: "widget", generation: session.token.generation,
                                              vitals: false, coach: false))
        var settings = Personalization()
        settings.live.widgets = true
        let wrist = Wrist()
        let clock = DayClock()
        let data = DailyOverview(key: clock.key(now))
        func publish(_ scale: Bool) {
            settings.units.strain100 = scale
            publisher.publish(data: data, session: session, settings: settings, wrist: wrist, clock: clock, now: now)
        }
        publish(false)
        await publisher.drain()
        publish(true)
        publish(false)
        await publisher.drain()
        #expect(cache.read(at: now)?.highScale == false)
        #expect(requests == [Set(GlanceKind.allCases)])
        publish(true)
        publish(true)
        await publisher.drain()
        #expect(cache.read(at: now)?.highScale == true)
        #expect(requests == [Set(GlanceKind.allCases), [.today, .strain]])
        await store.close()
    }

    @Test func snapshotHasIndependentMidnightPulseAndBriefExpiry() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try cache.prepare(original)
        try cache.save(full, for: original)
        #expect(cache.read(at: now.addingTimeInterval(-6)) == nil)
        #expect(cache.read(at: now.addingTimeInterval(86_400)) == nil)
        #expect(full.advice(at: now) != nil)
        #expect(full.advice(at: now.addingTimeInterval(300)) == nil)
        #expect(full.recentTrace(at: now.addingTimeInterval(900)).count == 4)
        #expect(full.recentTrace(at: now.addingTimeInterval(901)).isEmpty)
        #expect(full.pulse(at: now.addingTimeInterval(901)) == nil)
        #expect(cache.read(at: now.addingTimeInterval(901))?.recovery == 84)
        try Data("bad data".utf8).write(to: cache.permission)
        #expect(cache.read(at: now) == nil)
    }

    @Test @MainActor func tilesLinkToVisibleDataAndSetupWithoutImplicitConsent() throws {
        for state in [GlanceState.setup, .preview] {
            let preview = GlanceFace(kind: .today, family: .systemSmall, data: full, date: now, state: state)
            #expect(preview.data == nil)
        }
        for kind in [GlanceKind.today, .pulse, .strain, .stress, .coach] {
            let setup = try #require(kind.url(for: nil, family: .systemSmall, state: .setup))
            #expect(ExternalRoute(url: setup) == .widgets)
            #expect(kind.url(for: full, family: .systemSmall, state: .preview) == nil)
        }
        let vital = try #require(GlanceKind.pulse.url(for: full, family: .systemSmall))
        let hidden = try #require(GlanceKind.pulse.url(for: scores, family: .systemMedium))
        let ring = try #require(GlanceKind.today.url(for: full, family: .accessoryCircular))
        #expect(ExternalRoute(url: vital) == .heart)
        #expect(ExternalRoute(url: hidden) == .widgets)
        #expect(ExternalRoute(url: ring) == .trends(.recovery))
        #expect(ExternalRoute(url: URL(string: "noop://widgets?enabled=true")!) == nil)
    }

    @Test @MainActor func scheduledExpiryTapsFollowTheVisibleState() throws {
        let last = now.addingTimeInterval(900)
        let expired = last.addingTimeInterval(1)
        let fresh = try #require(GlanceKind.pulse.url(for: full, family: .systemSmall, date: last))
        let stale = try #require(GlanceKind.pulse.url(for: full, family: .systemSmall, date: expired))
        let hidden = try #require(GlanceKind.pulse.url(for: scores, family: .systemSmall, date: expired))
        #expect(ExternalRoute(url: fresh) == .heart)
        #expect(ExternalRoute(url: stale) == .device)
        #expect(ExternalRoute(url: hidden) == .widgets)
        let empty = Glance(day: scores.day, updated: now, recovery: nil, strain: nil, sleep: nil,
                           target: nil, stress: nil, bpm: nil, measured: nil, battery: nil, highScale: false)
        for kind in [GlanceKind.today, .strain] {
            let missing = try #require(kind.url(for: empty, family: .accessoryCircular))
            #expect(ExternalRoute(url: missing) == .today(nil))
        }
        let sync = try #require(GlanceKind.stress.url(for: nil, family: .systemMedium))
        #expect(ExternalRoute(url: sync) == .device)
    }

    @Test func stressChartAndVoiceOverUseTheSameMeasuredDays() throws {
        let clock = DayClock()
        func sample(_ day: Int, _ value: Double) -> SignalPoint {
            SignalPoint(clock.shifted(now, by: day), value)
        }
        let invalid = [sample(-14, 3), sample(-5, .nan), sample(1, 2)]
        #expect(StressWindow(history: invalid, today: now).summary == nil)
        let window = StressWindow(history: invalid + [sample(-13, 0), sample(-1, 3), sample(-1, 1), sample(0, 2)], today: now)
        #expect(window.values[0] == 0)
        #expect(window.values[11] == nil)
        #expect(window.values[12] == 1)
        #expect(window.values[13] == 2)
        let units = DisplayUnits()
        let range = "\(units.value(0, .stress)) to \(units.value(2, .stress))"
        let summary = try #require(window.summary)
        #expect(summary.contains(range))
        #expect(summary.contains("3 of 14 days"))
    }

    @Test @MainActor func rapidLiveCommandsOnlyDebounceTheSameVersion() {
        let coordinator = LiveCoordinator()
        let id = UUID()
        let start = ContinuousClock.now
        #expect(coordinator.registerCommand(id: id, token: "active.1", at: start))
        #expect(!coordinator.registerCommand(id: id, token: "active.1", at: start.advanced(by: .milliseconds(10))))
        #expect(coordinator.registerCommand(id: id, token: "paused.2", at: start.advanced(by: .milliseconds(20))))
        #expect(!coordinator.registerCommand(id: id, token: "paused.2", at: start.advanced(by: .milliseconds(520))))
        // A failed persistence attempt can retry from the same tile.
        #expect(coordinator.registerCommand(id: id, token: "paused.2", at: start.advanced(by: .milliseconds(521))))
        #expect(coordinator.registerCommand(id: UUID(), token: "paused.2", at: start.advanced(by: .milliseconds(522))))
    }

    @Test func pausedWorkoutKeepsItsClockLabelWithAndWithoutSharedDistance() {
        for shared in [true, false] {
            let status = LiveStatus(title: shared ? "Running" : "Workout", detail: shared ? "Paused" : "",
                                    paused: true, elapsed: 123, asOf: now, metric: true,
                                    distance: shared ? 1520 : nil, controlToken: "paused.2")
            let face = ActivitySnapshot(id: UUID(), kind: .workout, state: status, isStale: false, now: now)
            #expect(face.clockCaption == "Paused")
            #expect(face.trainingSubtitle.isEmpty)
            #expect((face.distance != nil) == shared)
            #expect(!face.hasReading)
            #expect(face.state.controlKey == status.controlKey)
        }
    }

    @Test func staleWorkoutPulseLeavesClockDistanceAndControlsIntact() {
        let status = LiveStatus(title: "Running", elapsed: 123, asOf: now, bpm: 140, measuredAt: now,
                                distance: 450, controlToken: "active.3")
        let id = UUID()
        let live = ActivitySnapshot(id: id, kind: .workout, state: status, isStale: false, now: now.addingTimeInterval(8))
        let stale = ActivitySnapshot(id: id, kind: .workout, state: status, isStale: false, now: now.addingTimeInterval(9))
        #expect(live.hasReading && !stale.hasReading && stale.state.bpm == nil)
        #expect(stale.clockCaption == "Elapsed" && stale.distance == live.distance)
        #expect(stale.state.controlKey == status.controlKey && stale.state.timerOrigin == status.timerOrigin)
    }

    @Test func liveReadingAndRestHaveDifferentLifetimes() throws {
        let id = UUID()
        let rest = now.addingTimeInterval(75)
        let status = LiveStatus(title: "Lift", detail: "Bench press · Set 2", elapsed: 188, asOf: now,
                                restUntil: rest, bpm: 118, measuredAt: now, controlToken: "state")
        func snapshot(_ time: Date, stale: Bool = false) -> ActivitySnapshot {
            ActivitySnapshot(id: id, kind: .lift, state: status, isStale: stale, now: time)
        }
        #expect(!snapshot(now).hasReading)
        #expect(snapshot(now).trainingTitle == "Bench press")
        #expect(snapshot(now).trainingSubtitle == "Set 2")
        #expect(!snapshot(now, stale: true).hasReading)
        let isolated = LiveStatus(title: "Lift", asOf: now, restUntil: rest, controlToken: "rest.1")
        let prerender = ActivitySnapshot(id: id, kind: .lift, state: isolated, isStale: true, now: now)
        #expect(prerender.endedRest && prerender.restEnd == nil)
        let pulse = LiveStatus(title: "Workout", asOf: now, bpm: 95, measuredAt: now)
        #expect(ActivitySnapshot(id: id, kind: .workout, state: pulse, isStale: false, now: now).hasReading)
        #expect(!ActivitySnapshot(id: id, kind: .workout, state: pulse, isStale: false, now: rest).hasReading)
        let waiting = snapshot(now.addingTimeInterval(22))
        #expect(waiting.restEnd == rest && !waiting.hasReading)
        #expect(waiting.state.controlKey == status.controlKey)
        #expect(waiting.state.timerOrigin == status.timerOrigin)
        let complete = snapshot(rest)
        #expect(complete.restEnd == nil)
        #expect(complete.trainingTitle == snapshot(now).trainingTitle)
        #expect(complete.trainingSubtitle == snapshot(now).trainingSubtitle)
        #expect(complete.endedRest)
        #expect(complete.annotation == "Bench press" && complete.liftProgress == "Set 2")
        let active = try #require(complete.route)
        #expect(ExternalRoute(url: active) == .active)
    }

    @Test @MainActor func automaticModeMasksOnlyStandaloneHeartAndPreservesConsent() async throws {
        let name = "NOOP3.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "automatic", model: "WHOOP MG"), in: store)
        let prefs = Preferences(defaults)
        let saved = LiveChoices(heart: true, workout: true, lift: true, wristCues: true, widgets: true, sync: true)
        prefs.value.live = saved
        let live = LiveCoordinator()
        live.bind(session, preferences: prefs, testing: true)
        var automatic = saved
        automatic.heart = false
        #expect(live.activityPolicy == automatic)
        live.automaticHeartRate = { false }
        let queued = try #require(live.activityPolicy)
        #expect(queued == saved)
        live.automaticHeartRate = { true }
        #expect(live.activityPolicy != queued)
        #expect(live.activityPolicy == automatic)
        #expect(prefs.value.live == saved)
        prefs.value.live.heart = false
        live.automaticHeartRate = { false }
        #expect(live.activityPolicy?.heart == false)
        await store.close()
    }

    @Test @MainActor func aFinishedLiftCannotHideHeartRateResumeAfterRelaunch() async throws {
        let suite = "NOOP3.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "dismissal", model: "WHOOP 4.0"), in: store)
        let prefs = Preferences(defaults)
        let id = UUID()
        let live = LiveCoordinator()
        live.bind(session, preferences: prefs, testing: true)
        live.rememberDismissal(.lift, id: id)
        live.rememberDismissal(.heart, id: UUID())
        live.rememberDismissal(.sync, id: UUID())
        #expect(live.dismissedKind == .lift)
        let restored = LiveCoordinator()
        restored.bind(session, preferences: prefs, testing: true)
        restored.reconcileDismissals(training: id)
        #expect(restored.dismissedKind == .lift)
        restored.reconcileDismissals(training: nil)
        #expect(restored.dismissedKind == .heart)
        restored.restart()
        #expect(restored.dismissedKind == nil)
        let relaunched = LiveCoordinator()
        relaunched.bind(session, preferences: prefs, testing: true)
        #expect(relaunched.dismissedKind == nil)
        await store.close()
    }

    @Test @MainActor func editorLinksRespectUnfinishedEditsAndDisconnectSupersedesReconnect() async throws {
        let fixture = "route-\(UUID().uuidString)"
        let suite = "NOOP3.fixture.\(fixture)"
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "route", model: "WHOOP 4.0"), in: store)
        let hub = Hub(launch: Launch(testRoot: root, testFixture: fixture))
        hub.beginJob()
        defer { hub.finishJob() }
        try await hub.bind(session, connect: false)
        hub.tab = .sleep
        hub.sleepEditorPresented = true
        let previous = hub.rootVersions[.sleep, default: 0]
        hub.openExternal(.sleep)
        #expect(hub.protectsDraft(in: .sleep) && !hub.canOpenEditorLink)
        #expect(hub.rootVersions[.sleep, default: 0] == previous)
        hub.sleepEditorPresented = false
        #expect(hub.canOpenEditorLink)
        hub.resolveEditorLink()
        #expect(!hub.canOpenEditorLink && hub.rootVersions[.sleep] == previous + 1)
        hub.sleepEditorPresented = true
        hub.openExternal(.heart)
        hub.tab = .today
        hub.sleepEditorPresented = false
        hub.resolveEditorLink()
        #expect(hub.panel == nil && !hub.canOpenEditorLink)

        await hub.training.restore()
        hub.openExternal(.active)
        #expect(hub.tab == .train && !hub.training.isPresented)
        hub.openExternal(.beginWorkout)
        #expect(hub.training.isPresented && hub.protectsDraft(in: .train))
        hub.openExternal(.beginWorkout)
        hub.training.isPresented = false
        #expect(!hub.canOpenEditorLink)

        let first = hub.requestReconnect()
        let reconnect = try #require(first)
        #expect(hub.requestReconnect() == nil)
        hub.disconnectWrist()
        await reconnect.value
        #expect(!hub.preferences.value.autoConnect && hub.reconnectRequest == nil)
        let next = hub.requestReconnect()
        let retry = try #require(next)
        await retry.value
        #expect(hub.preferences.value.autoConnect && hub.reconnectRequest == nil)
        hub.dashboard.reset()
        hub.training.reset()
        await store.close()
    }

    @Test @MainActor func externalRoutesReturnToTodayAndRespectExplicitJournalDates() async throws {
        let fixture = "route-\(UUID().uuidString)"
        let suite = "NOOP3.fixture.\(fixture)"
        defer {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "route", model: "WHOOP 4.0"), in: store)
        let hub = Hub(launch: Launch(testRoot: root, testFixture: fixture))
        hub.beginJob()
        defer { hub.finishJob() }
        try await hub.bind(session, connect: false)
        let day = hub.clock.shifted(hub.clock.start(of: now), by: -3)
        let key = hub.clock.key(day)
        hub.select(day)
        hub.open(.heart)
        #expect(hub.dashboard.day == day && hub.panel == .measure(.heartRate))
        hub.openExternal(.heart)
        #expect(hub.dashboard.current && hub.panel == .measure(.heartRate))
        #expect(hub.rootVersions[.today] == 1)
        hub.openExternal(.journal(key))
        #expect(hub.panel == .measure(.heartRate) && hub.dashboard.current)
        hub.preferences.value.features.journal = true
        hub.openExternal(.journal(key))
        #expect(hub.panel == .journal && hub.dashboard.day == day)
        hub.journalEditing = true
        hub.openExternal(.today(nil))
        #expect(hub.panel == .journal && hub.dashboard.day == day && hub.waitingForJournal)
        hub.cancelJournalLink()
        #expect(!hub.waitingForJournal && hub.panel == .journal)
        hub.openExternal(.heart)
        #expect(hub.panel == .journal && hub.dashboard.day == day && hub.waitingForJournal)
        hub.panel = nil
        hub.dismissedPanel()
        #expect(hub.panel == .measure(.heartRate) && hub.dashboard.current && !hub.waitingForJournal)
        hub.openExternal(.journal(key))
        hub.openExternal(.journal(nil))
        #expect(hub.panel == .journal && hub.dashboard.current)
        hub.openExternal(.widgets)
        #expect(hub.panel == .widgets && !hub.preferences.value.live.widgets)
        hub.openExternal(.trends(.heartRate))
        #expect(hub.tab == .today && hub.panel == .measure(.heartRate))
        hub.openExternal(.trends(.strain))
        #expect(hub.tab == .trends && hub.trend == .strain && hub.panel == nil)
        hub.dashboard.reset()
        hub.training.reset()
        await store.close()
    }

    @Test @MainActor func grantChangeCancelsPendingWritesAndNeverSharesVitalsByDefault() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "widget", model: "WHOOP 4.0"), in: store)
        let url = cache.url
        let publisher = WidgetPublisher(destination: { url }, reload: { _ in })
        var settings = Personalization()
        settings.live.widgets = true
        settings.showCoach = false
        settings.live.widgetVitals = true
        let wrist = Wrist()
        let clock = DayClock()
        let data = DailyOverview(key: clock.key(now))
        let generation = session.token.generation
        let shared = WidgetCache.Scope(owner: "widget", generation: generation, vitals: true, coach: false)
        let basic = WidgetCache.Scope(owner: "widget", generation: generation, vitals: false, coach: false)
        publisher.configure(shared)
        publisher.publish(data: data, session: session, settings: settings, wrist: wrist, clock: clock, now: now)
        publisher.configure(basic)
        settings.live.widgetVitals = false
        publisher.publish(data: data, session: session, settings: settings, wrist: wrist, clock: clock, now: now)
        await publisher.drain()
        let saved = try #require(cache.read(at: now))
        #expect(saved.bpm == nil && saved.trace == nil && saved.hrv == nil && saved.history == nil)
        #expect(publisher.issue == nil)
        publisher.revoke()
        #expect(cache.read(at: now) == nil)
        await store.close()
    }
}
#endif
