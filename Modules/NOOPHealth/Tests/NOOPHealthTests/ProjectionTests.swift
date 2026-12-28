import Foundation
import Testing
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining
@testable import NOOPHealth

private let base = Date(timeIntervalSince1970: 1_800_000_000)
private func instant(_ seconds: Double) -> Date { base.addingTimeInterval(seconds) }
private let clock = DayClock(TimeZone(secondsFromGMT: 0)!)

private func activity() -> TrainingRecord {
    var record = TrainingRecord(id: UUID(), title: "Session", sport: "Running", start: instant(1), end: instant(100))
    record.workingPeriods = [DateInterval(start: instant(1), end: instant(41)),
                             DateInterval(start: instant(60), end: instant(100))]
    record.route = [2, 12, 62, 72].map {
        TrainingPoint(date: instant($0), latitude: 0, longitude: 0, segment: $0 < 41 ? 0 : 1, accuracy: 4)
    }
    return record
}

struct ProjectionTests {
    @Test func separateOptInDatesAndChildren() throws {
        var value = HealthOptions()
        #expect(value.enabled.isEmpty)
        value.apply([.steps, .route], at: base)
        #expect(value.enabled == [.steps])
        value.apply([.steps, .route, .workout], at: instant(10))
        #expect(value.permits(.steps, at: instant(5)))
        #expect(!value.permits(.route, at: instant(5)))
        #expect(value.permits(.route, at: instant(10)))
        value.apply([.steps], at: instant(20))
        value.apply([.workout, .steps], at: instant(30))
        #expect(!value.permits(.workout, at: instant(10)))
        #expect(try JSONDecoder().decode(HealthOptions.self, from: JSONEncoder().encode(value)) == value)
    }

    @Test func breaksAndInvalidGPSNeverJoin() {
        var record = activity()
        #expect(Projection.pauses(record) == [DateInterval(start: instant(41), end: instant(60))])
        #expect(Projection.routes(record).map(\.count) == [2,2])
        record.route.insert(.init(date: instant(4), latitude: 120, longitude: 0, accuracy: 1), at: 1)
        #expect(Projection.routes(record).map(\.count) == [2])
        record.workingPeriods.append(.init(start: instant(30), end: instant(50)))
        #expect(Projection.pauses(record).isEmpty)
    }

    @Test func noFeedbackAndMinutePrefersRecordedHR() throws {
        let samples = [
            SensorSample(.heartRate, at: instant(2), value: 55, transport: "healthKit"),
            SensorSample(.heartRate, at: instant(10), value: 60, transport: "standard"),
            SensorSample(.heartRate, at: instant(15), value: 100, transport: "historical"),
            SensorSample(.heartRate, at: instant(30), value: 110, transport: "historical"),
            SensorSample(.heartRate, at: instant(31), value: 180, transport: "realtime"),
            SensorSample(.heartRate, at: instant(32), value: 126, transport: "historical", suspect: true),
            SensorSample(.heartRate, at: instant(70), value: 110, transport: "standard")
        ]
        let result = Projection.rate(samples, through: instant(90))
        #expect(result.count == 1 && result.first?.value == 105)
        let other = try #require(Projection.rate([samples[1]], through: instant(90)).first)
        #expect(result.first?.key("a") == other.key("a"))
        #expect(result.first?.key("b") != other.key("a"))
    }

    @Test func variabilityIsSampleStandardDeviationFromContiguousRR() throws {
        var beats = (0..<300).map { i in
            SensorSample(.rr, at: instant(Double(i)), value: i.isMultiple(of: 2) ? 980 : 1020, transport: "historical")
        }
        let value = try #require(Projection.sdnn(beats, wake: instant(300)))
        #expect(abs(value.value - sqrt(120_000.0 / 299.0)) < 0.0001)
        beats.removeSubrange(50...60)
        #expect(Projection.sdnn(beats, wake: instant(300)) == nil)
        #expect(Projection.sdnn([], wake: instant(300)) == nil)
    }
}

@MainActor
private final class Port: HealthPort {
    var available = true, fail = false, denySetup = false
    var denied: Set<HealthFeed> = []
    var requests: [Set<HealthFeed>] = []
    var subscribed: Set<HealthFeed> = []
    var unsubscribed: Set<HealthFeed> = []
    var callback: ReadUpdate?
    var interrupt: ReadUpdate?
    var total = HealthTotals(active: 150, basal: 1200, weight: 70, steps: 4600)
    var reads = 0
    var lastRange: DateInterval?

    var fieldsRead: [Set<HealthFeed>] = []
    var shared = [SharedWorkout]()
    private var accepted = [String: TrainingRecord]()
    var external = [HealthFeed: Double]()
    func sharedWorkouts(from: Date, to: Date, scope: HealthScope) async throws -> [SharedWorkout] {
        await interrupt?()
        let mine = accepted.compactMap { key, training -> SharedWorkout? in
            guard let id = scope.workoutID(key) else { return nil }
            return SharedWorkout(id: id, start: training.start, end: training.end, repeated: false)
        }
        return (shared + mine).filter { $0.start >= from && $0.start < to }
    }
    var values: [String: HealthRow] = [:]
    var revisions: [Int] = []
    var ids: Set<String> = []
    var routes: [String: [[TrainingPoint]]] = [:]
    var uploads: [String] = []
    func request(_ fields: Set<HealthFeed>) async throws {
        requests.append(fields)
        if denySetup { throw HealthFailure.permissions }
    }
    func allows(_ field: HealthFeed) -> Bool { !denied.contains(field) }
    var pages = [HealthDelta]()
    var cursors = [Data?]()
    var failPast = false
    func delta(_ field: HealthFeed, since: Date, cursor: Data?) async throws -> HealthDelta {
        cursors.append(cursor)
        if !pages.isEmpty { return pages.removeFirst() }
        return .init(touched: [], deletion: false, cursor: cursor ?? Data([1]), more: false)
    }
    func readings(_ fields: Set<HealthFeed>, from: Date, to: Date, current: Bool) async throws -> HealthReadings {
        reads += 1
        fieldsRead.append(fields)
        lastRange = DateInterval(start: from, end: to)
        await interrupt?()
        if failPast && !current { throw HealthFailure.incomplete }
        var result = HealthReadings()
        var values: [HealthFeed: Double?] = [.steps: total.steps.map(Double.init), .weight: total.weight,
                                            .active: total.active, .basal: total.basal, .fat: 15]
        for (field, value) in external { values[field] = value }
        for (field, value) in values where fields.contains(field) {
            if let value {
                result.rows[field] = Reading(value: value, date: from, origin: .init(bundle: "test", product: "iPhone"))
            }
        }
        return result
    }
    func observe(_ fields: Set<HealthFeed>, update: @escaping ReadUpdate) async throws {
        subscribed = fields
        callback = update
    }
    func unsubscribe(_ fields: Set<HealthFeed>) async { unsubscribed.formUnion(fields) }
    func stop() { subscribed = []; callback = nil }
    func save(_ rows: [HealthRow], prefix: String, revision: Int, check: @escaping Fence) async throws {
        try await check()
        for row in rows { values[row.key(prefix)] = row }
        revisions.append(revision)
        if fail { throw HealthFailure.incomplete }
    }
    func workout(_ training: TrainingRecord, key: String, extras: Set<HealthFeed>,
                 segments: [[TrainingPoint]], check: @escaping Fence) async throws {
        await interrupt?()
        try await check()
        uploads.append(key)
        ids.insert(key)
        accepted[key] = training
        if fail { throw HealthFailure.incomplete }
        routes[key] = segments
    }
}

@MainActor
private final class Mock {
    let root = FileManager.default.temporaryDirectory.appending(path: "NOOPHealth-" + UUID().uuidString)
    let session: SourceSession
    let port = Port()
    var now = base
    var changes = [HealthTotals]()
    lazy var bridge = HealthBridge(session: session, port: port, clock: clock, now: { [unowned self] in self.now },
                                   priorRequest: true, onUpdate: { [unowned self] in self.changes.append($0) })
    init() async throws {
        let store = try HealthStore.openSelected(under: root)
        session = try await .activate(.init(id: "mock", model: "WHOOP 5", peripheralID: UUID()), in: store)
    }
    deinit { try? FileManager.default.removeItem(at: root) }
}

@MainActor
struct BridgeTests {
    @Test func legacySheetCompletionIsNotPermission() async throws {
        let f = try await Mock()
        await f.bridge.start()
        #expect(f.bridge.hadRequest)
        #expect(f.port.requests.isEmpty && f.port.reads == 0)
        #expect(f.port.ids.isEmpty && f.port.values.isEmpty)
        #expect(await !HealthBridge.exportEnabled(for: f.session, at: base))
    }

    @Test func observerPublishesOnlyWhenTotalsChangeAndCanStop() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.weight, .steps])
        #expect(f.port.requests == [[.weight, .steps]])
        #expect(f.port.subscribed == [.weight, .steps])
        let callback = try #require(f.port.callback)
        await callback()
        #expect(f.changes.count == 1)
        f.port.total = HealthTotals(active: 60, basal: nil, weight: 70, steps: 9010)
        await callback()
        #expect(f.changes.count == 2)
        let saved = try await f.session.load(HealthTotals.self, in: "health", for: clock.key(base))
        #expect(saved == HealthTotals(active: nil, basal: nil, weight: 70, steps: 9010))
        await f.bridge.apply([])
        #expect(f.port.unsubscribed == [.weight, .steps])
        #expect(try await f.session.data(in: "health", for: clock.key(base)) == nil)
        let reads = f.port.reads
        await callback()
        #expect(f.port.reads == reads)
    }

    @Test func cancelledPromptDoesNotRestoreRemovedWrites() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.workout])
        #expect(await HealthBridge.exportEnabled(for: f.session, at: base))
        f.port.denySetup = true
        await f.bridge.apply([.weight])
        #expect(await !HealthBridge.exportEnabled(for: f.session, at: base))
        #expect(f.bridge.problem != nil && f.port.reads == 0)
    }

    @Test func cancelledInitialObserverSetupCanBeRetriedOnTheNextForeground() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.steps])
        f.bridge.stop()
        let start = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await f.bridge.start()
        }
        await start.value
        #expect(!f.bridge.running)
        await f.bridge.start()
        #expect(f.bridge.running)
        #expect(f.port.subscribed == [.steps])
    }

    @Test func pendingRouteSurvivesRestartWithoutDuplicatingWorkout() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.workout, .route])
        f.now = instant(110)
        let record = activity()
        try await f.session.record(record, exportToHealth: true)
        f.port.fail = true
        await f.bridge.exportPending()
        #expect(f.bridge.pending == 1 && f.port.ids.count == 1)
        f.bridge.stop()
        f.port.fail = false
        let retry = HealthBridge(session: f.session, port: f.port, clock: clock, now: { instant(110) })
        await retry.start()
        #expect(f.port.requests.count == 1)
        #expect(retry.pending == 0 && f.port.uploads.count == 2 && f.port.ids.count == 1)
        #expect(f.port.routes.values.first?.map(\.count) == [2,2])
        #expect(try await f.session.data(in: "health.export", for: record.id.uuidString) == nil)
        await retry.exportPending()
        #expect(f.port.uploads.count == 2)
    }

    @Test func aWeekOldUnfinishedWorkoutPreservesLocalSetsWithoutReadingTheWholeGap() async throws {
        let f = try await Mock()
        var record = activity()
        record.end = record.start.addingTimeInterval(8 * 86_400)
        #expect(!record.eligibleForSensorAnalysis)
        let saved = try await f.session.enrich(record, profile: .init())
        #expect(saved.id == record.id && saved.end == record.end)
        try await f.session.record(saved, exportToHealth: true)
        #expect(try await f.session.data(in: "health.export", for: record.id.uuidString) == nil)
    }

    @Test func reviewedLegacyTimeWindowsNeverReachHealthEvenWithAStaleJob() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.workout, .route])
        f.now = instant(110)
        var record = activity()
        record.reviewedLegacyWorkout = true
        try await f.session.record(record, exportToHealth: true)
        let id = record.id.uuidString
        #expect(try await f.session.data(in: "health.export", for: id) == nil)
        #expect(try await f.session.loadRecorded(record.id)?.reviewedLegacyWorkout == true)
        try await f.session.save(record.end, in: "health.export", for: id)
        await f.bridge.exportPending()
        #expect(f.port.uploads.isEmpty)
        #expect(f.port.routes.isEmpty)
        #expect(f.bridge.pending == 0)
        #expect(try await f.session.data(in: "health.export", for: id) == nil)
    }

    @Test func rejectedOrPreConsentWorkoutsStayPrivate() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.workout])
        f.now = instant(110)
        try await f.session.record(activity(), exportToHealth: true)
        f.port.denied = [.workout]
        await f.bridge.exportPending()
        #expect(f.bridge.denied == [.workout] && f.bridge.pending == 1)
        await f.bridge.apply([])
        f.port.denied = []
        await f.bridge.apply([.workout])
        #expect(f.port.uploads.isEmpty)
        #expect(f.bridge.pending == 0)
    }

    @Test func newSourceAndStopInvalidateInFlightBatches() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.workout])
        f.now = instant(110)
        try await f.session.record(activity(), exportToHealth: true)
        let store = f.session.store
        f.port.interrupt = {
            _ = try? await store.activate(.init(id: "other", model: "WHOOP 4"))
        }
        await f.bridge.exportPending()
        #expect(f.port.uploads.isEmpty)
        #expect(try await store.blobIDs(namespace: "health.export", source: "mock").count == 1)
    }

    @Test func retiredReadCannotChangeTheOldDay() async throws {
        let f = try await Mock()
        await f.bridge.start()
        f.port.interrupt = { [weak f] in f?.bridge.stop() }
        await f.bridge.apply([.steps])
        #expect(f.port.reads == 1 && f.changes.isEmpty)
        #expect(try await f.session.data(in: "health", for: clock.key(base)) == nil)
    }

    @Test func pulseLedgerRetriesExactlyAndSkipsUnchangedMinutes() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.heartRate])
        let sample = SensorSample(.heartRate, at: instant(5), value: 75, transport: "historical")
        try await f.session.store.ingest(SensorBatch(id: "a", samples: [sample]), for: f.session.token)
        f.now = instant(63)
        f.port.fail = true
        await f.bridge.exportPending()
        #expect(f.bridge.writeProblem != nil)
        f.port.fail = false
        await f.bridge.exportPending()
        await f.bridge.exportPending()
        #expect(f.port.values.count == 1 && f.port.revisions == [1,1])
        let newer = SensorSample(.heartRate, at: instant(7), value: 85, transport: "historical")
        try await f.session.store.ingest(SensorBatch(id: "b", samples: [newer]), for: f.session.token)
        await f.bridge.exportPending()
        #expect(f.port.revisions == [1,1,2])
        #expect(f.port.values.values.first?.value == 80)
    }
}

extension BridgeTests {
    @Test func freshNightPublishesStagesAndVitalsWithoutRelabelingRMSSD() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.sleep, .resting, .variability, .oxygen, .respiration])
        f.now = instant(3900)
        let stages = """
        [{"start":1800000000,"end":1800001800,"stage":"light"},
         {"start":1800001800,"end":1800003600,"stage":"rem"}]
        """
        let night = StoredSleep(start: base, end: instant(3600), stagesJSON: stages, origin: "noop3")
        var day = DaySummary(day: clock.key(instant(3600)), model: "noop3-test")
        day.hrv = 59
        day.restingHR = 53
        day.spo2 = 95
        day.respiration = 14
        try await f.session.store.publish([day], receipts: [], for: f.session.token, sleep: [night])
        await f.bridge.exportPending()
        let result = f.port.values.values
        #expect(result.filter { $0.field == .resting }.first?.value == 53)
        #expect(result.filter { $0.field == .oxygen }.first?.value == 0.95)
        #expect(result.filter { $0.field == .respiration }.first?.value == 14)
        #expect(result.filter { $0.field == .variability }.isEmpty)
        #expect(Set(result.compactMap(\.stage)) == ["light","rem"])
    }
}

extension BridgeTests {
    @Test func historicalReadIsExplicitIncrementalAndNeverScoresOlderDays() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.steps])
        #expect(f.port.reads == 1 && f.port.cursors.isEmpty)
        await f.bridge.apply([.steps], history: true)
        #expect(f.port.reads == 15 && f.bridge.review.days.count == 13)
        let past = clock.shifted(base, by: -3)
        #expect(try await f.session.data(in: "health", for: clock.key(past)) == nil)
        #expect(f.changes.count == 1)
        await f.port.callback?()
        #expect(f.port.reads == 16 && f.port.cursors.last == Data([1]))
        f.port.pages = [
            .init(touched: [past, past], deletion: false, cursor: Data([2]), more: true),
            .init(touched: [past], deletion: false, cursor: Data([3]), more: false)
        ]
        await f.port.callback?()
        #expect(f.port.reads == 18 && f.port.cursors.last == Data([2]))
        f.port.pages = [.init(touched: [], deletion: true, cursor: Data([4]), more: false)]
        await f.port.callback?()
        #expect(f.port.reads == 32)
        #expect(f.port.values.isEmpty)
        await f.bridge.apply([.steps])
        #expect(f.bridge.review.days.isEmpty)
        #expect(try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key) == nil)
    }

    @Test func failedHistoryReadRetainsPriorAnchorAndBodyNeverEntersDailyTotals() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.fat], history: true)
        let old = try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key)
        #expect(old != nil && f.bridge.totals == nil && f.changes.isEmpty)
        #expect(f.bridge.current.rows[.fat]?.value == 15)
        let delta = HealthDelta(touched: [clock.shifted(base, by: -2)], deletion: false, cursor: Data([2]), more: false)
        f.port.pages = [delta]
        f.port.failPast = true
        await f.port.callback?()
        #expect(f.bridge.reviewProblem != nil)
        #expect(try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key) == old)
        f.port.pages = [delta]
        f.port.failPast = false
        await f.port.callback?()
        #expect(f.port.cursors.last == Data([1]) && f.bridge.reviewProblem == nil)
        #expect(try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key) != old)
    }

    @Test func observerDoesNotClaimXMLImport() async throws {
        let f = try await Mock()
        let key = clock.key(base)
        let file = HealthTotals(active: 120, basal: 290, weight: 80, steps: 1240)
        try await f.session.save(file, in: "health", for: key)
        await f.bridge.start()
        await f.bridge.apply([.steps])
        #expect(f.bridge.fileProtected && f.changes.isEmpty)
        await f.bridge.apply([])
        #expect(try await f.session.load(HealthTotals.self, in: "health", for: key) == file)
    }

    @Test func recheckGrantsAndStopSupersededWorkoutInFlight() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.workout])
        f.port.denied = [.workout]
        f.bridge.checkAccess()
        #expect(f.bridge.denied == [.workout] && f.port.requests.count == 1)
        f.port.denied = []
        f.now = instant(110)
        let record = activity(), session = f.session
        try await session.record(record, exportToHealth: true)
        f.port.interrupt = { try? await session.set(nil, in: "health.export", for: record.id.uuidString) }
        await f.bridge.exportPending()
        #expect(f.port.uploads.isEmpty)
    }

    @Test func movingSharedNightDoesNotCreateSecondRecord() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.resting])
        f.now = instant(4000)
        let night = StoredSleep(start: base, end: instant(3600), origin: "noop3")
        var day = DaySummary(day: clock.key(instant(3600)), model: "noop3-test")
        day.restingHR = 55
        try await f.session.store.publish([day], receipts: [], for: f.session.token, sleep: [night])
        await f.bridge.exportPending()
        day.restingHR = 56
        try await f.session.store.publish([day], receipts: [], for: f.session.token)
        await f.bridge.exportPending()
        #expect(f.port.revisions == [1, 2])
        let moved = StoredSleep(start: base, end: instant(3900), origin: "noop3")
        try await f.session.store.publish([day], receipts: [], for: f.session.token, sleep: [moved], replacingAutoStarts: [base])
        await f.bridge.exportPending()
        #expect(f.bridge.writeProblem != nil && f.port.values.count == 1 && f.port.revisions == [1, 2])
        #expect(f.bridge.held[day.day] == [.resting])
    }
}

@Test func noDuplicateEnergyAndNoOtherWearableSources() {
    let phone = Origin(bundle: "com.example.phone", product: "iPhone17,1")
    let app = Origin(bundle: "com.example.fit", product: "iPhone17,1")
    #expect(!phone.supported(own: phone.bundle, model: nil, manual: false))
    #expect(!app.supported(own: "test", model: "Apple Watch", manual: false))
    #expect(!Origin(bundle: "other", product: "Watch9,2").supported(own: "test", model: nil, manual: false))
    #expect(phone.supported(own: "test", model: nil, manual: false))
    var energy = Reduction(.active)
    energy.add(.init(value: 120, date: instant(30), origin: phone))
    energy.add(.init(value: 90, date: instant(5), origin: phone))
    energy.add(.init(value: 200, date: instant(1), origin: app))
    #expect(energy.result?.origin == phone && energy.result?.value == 210)
    var body = Reduction(.lean)
    body.add(.init(value: 63, date: instant(1), origin: phone))
    body.add(.init(value: 58, date: instant(2), origin: app))
    body.add(.init(value: .nan, date: instant(3), origin: phone))
    #expect(body.result?.value == 58 && body.result?.origin == app)
}

extension BridgeTests {
    @Test func disabledBridgeLeavesRestoredDailyInputsUntouched() async throws {
        let f = try await Mock()
        let cached = HealthTotals(active: 100, basal: nil, weight: nil, steps: 800)
        let key = clock.key(base)
        try await f.session.save(LiveTotals(cached), in: "health", for: key)
        await f.bridge.start()
        await f.bridge.refresh()
        #expect(try await f.session.load(HealthTotals.self, in: "health", for: key) == cached)
        #expect(f.port.reads == 0 && f.changes.isEmpty)
    }

    @Test func manualRebuildCanRecoverFromUnreadableAnchor() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await f.bridge.apply([.steps], history: true)
        try await f.session.set(Data([0xff]), in: ReviewWindow.group, for: ReviewWindow.key)
        await f.bridge.refresh()
        #expect(f.bridge.reviewProblem != nil && f.bridge.review.days.isEmpty)
        await f.bridge.refresh(rebuildReview: true)
        #expect(f.bridge.reviewProblem == nil && f.bridge.review.days.count == 13)
        #expect(try await f.session.load(ReviewWindow.self, in: ReviewWindow.group, for: ReviewWindow.key) == f.bridge.review)
    }
}

struct ReviewTests {
    private let phone = Origin(bundle: "a", product: "iPhone")
    private let app = Origin(bundle: "b", product: "iPhone")

    @Test func readConsentCannotAuthorizeAnExport() throws {
        #expect(HealthFeed.reads.isDisjoint(with: HealthFeed.exports))
        #expect(HealthFeed.reads.union(HealthFeed.exports) == Set(HealthFeed.allCases))
        var old = HealthOptions()
        old.apply([.heartRate, .resting, .variability, .oxygen, .respiration], at: base)
        let prior = try JSONDecoder().decode(HealthOptions.self, from: JSONEncoder().encode(old))
        #expect(prior.reads.isEmpty)
        old.apply(HealthFeed.reads, at: base)
        #expect(old.writes.isEmpty && !old.imports.contains(.dailyPulse))
        #expect(HealthFeed.legacy == [.steps, .active, .basal, .weight])
    }

    @Test func dailyMeasurementsAndIntakesStaySingleSource() throws {
        #expect(HealthFeed.dailyOxygen.displayed(0.98) == 98)
        #expect(HealthFeed.dailyOxygen.suffix == "%" && HealthFeed.dailySDNN.suffix == " ms")
        #expect(HealthFeed.caffeine.suffix == " mg" && HealthFeed.water.suffix == " mL")
        #expect(HealthFeed.dailyRespiration.suffix == " breaths/min")
        for field in [HealthFeed.water, .caffeine] {
            var total = Reduction(field)
            for value in [0, -1, .nan, .infinity] { total.add(.init(value: value, date: base, origin: phone)) }
            #expect(total.result == nil)
            total.add(.init(value: 100, date: instant(3), origin: phone))
            total.add(.init(value: 50, date: instant(2), origin: phone))
            total.add(.init(value: 145, date: instant(6), origin: app))
            let sum = try #require(total.result)
            #expect(sum.value == 150 && sum.origin == phone && sum.count == 2 && sum.date == instant(3))
        }
        for field in HealthFeed.vitals {
            var mean = Reduction(field)
            mean.add(.init(value: 60, date: instant(2), origin: phone))
            mean.add(.init(value: 90, date: instant(3), origin: phone))
            mean.add(.init(value: 94, date: instant(7), origin: app))
            mean.add(.init(value: .nan, date: instant(9), origin: phone))
            let row = try #require(mean.result)
            #expect(row.value == 75 && row.origin == phone && row.count == 2 && row.date == instant(3))
            #expect(row.peak == (field == .dailyPulse ? 90 : nil))
        }
    }

    @Test func oneDayBudgetAcceptsTerminalEmptyPageAndRejectsTruncation() throws {
        var budget = PulseBudget()
        for _ in 0..<192 { #expect(try budget.consume(512)) }
        #expect(try !budget.consume(0))
        #expect(throws: HealthFailure.incomplete) { try budget.consume(1) }
    }

    @MainActor @Test func workoutIdentifierRequiresExactSource() async throws {
        let f = try await Mock()
        let id = UUID()
        let original = HealthScope(f.session)
        let other = try await SourceSession.activate(.init(id: "other", model: "4"), in: f.session.store)
        let key = original.workoutPrefix + id.uuidString
        #expect(key == "noop3." + Data(f.session.id.utf8).contentID + ".workout." + id.uuidString)
        #expect(original.workoutID(key) == id)
        #expect(HealthScope(other).workoutID(key) == nil)
        #expect(original.workoutID(key + ".segment.1") == nil)
        await f.session.store.close()
    }
}

extension BridgeTests {
    @Test func optionalReviewNeverReadsDensePulseAutomaticallyOrChangesDailyScores() async throws {
        let f = try await Mock()
        let key = clock.key(base)
        let prior = HealthTotals(active: 600, basal: 800, weight: nil, steps: 7711)
        try await f.session.save(LiveTotals(prior), in: "health", for: key)
        await f.bridge.start()
        f.port.external = [.water: 700, .caffeine: 120, .dailyPulse: 68, .dailySDNN: 54, .dailyOxygen: 98]
        await f.bridge.apply([.dailyPulse, .water, .caffeine, .dailyOxygen, .dailySDNN], history: true)
        #expect(!f.port.subscribed.contains(.dailyPulse))
        #expect(!f.port.fieldsRead.contains { $0.contains(.dailyPulse) })
        #expect(f.bridge.review.days.count == 13)
        #expect(f.bridge.current.rows[.water]?.value == 700)
        #expect(f.bridge.review.days.values.allSatisfy { $0.rows[.dailyPulse] == nil && $0.rows[.dailySDNN]?.value == 54 })
        #expect(f.port.values.isEmpty && f.port.uploads.isEmpty && f.changes.isEmpty)
        #expect(try await f.session.load(HealthTotals.self, in: "health", for: key) == prior)
        #expect(try await f.bridge.pulse(daysAgo: 13)?.value == 68)
        #expect(f.port.fieldsRead.last == [.dailyPulse])
        await #expect(throws: HealthFailure.permissions) { try await f.bridge.pulse(daysAgo: 14) }
        await f.bridge.apply([.dailyPulse])
        #expect(f.port.subscribed.isEmpty && f.bridge.review.days.isEmpty)
        #expect(try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key) == nil)
        await #expect(throws: HealthFailure.permissions) { try await f.bridge.pulse(daysAgo: 1) }
        await f.bridge.apply([])
        await #expect(throws: HealthFailure.permissions) { try await f.bridge.pulse(daysAgo: 0) }
    }

    @Test func deletionRebuildsOnlyThatTypeAndKeepsOtherProvenance() async throws {
        let f = try await Mock()
        await f.bridge.start()
        f.port.external = [.water: 700, .caffeine: 120]
        await f.bridge.apply([.water, .caffeine], history: true)
        f.port.external = [.water: 700]
        f.port.pages = [.init(touched: [], deletion: true, cursor: Data([3]), more: false)]
        await f.port.callback?()
        #expect(f.port.fieldsRead.suffix(13).allSatisfy { $0 == [.caffeine] })
        #expect(f.bridge.review.days.count == 13)
        #expect(f.bridge.review.days.values.allSatisfy { $0.rows[.water]?.value == 700 && $0.rows[.caffeine] == nil })
        let prior = try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key)
        f.port.pages = [.init(touched: [], deletion: false, cursor: Data([3]), more: true)]
        await f.port.callback?()
        #expect(f.bridge.reviewProblem != nil)
        #expect(try await f.session.data(in: ReviewWindow.group, for: ReviewWindow.key) == prior)
    }

    @Test func onDemandReadRejectsLateResults() async throws {
        let f = try await Mock()
        await f.bridge.start()
        f.port.external = [.dailyPulse: 65]
        await f.bridge.apply([.dailyPulse])
        #expect(f.port.reads == 0 && f.port.subscribed.isEmpty)
        f.port.interrupt = { [weak bridge = f.bridge] in bridge?.stop() }
        await #expect(throws: HealthFailure.session) { try await f.bridge.pulse(daysAgo: 0) }
        #expect(f.bridge.current.rows.isEmpty && f.bridge.review.days.isEmpty)
    }

    @Test func workoutReviewIsReadOnlyAndChecksTimingAndScope() async throws {
        let f = try await Mock()
        await f.bridge.start()
        await #expect(throws: HealthFailure.permissions) { try await f.bridge.compareWorkouts() }
        await f.bridge.apply([.workout])
        f.now = instant(300)
        let original = activity(), edited = activity()
        try await f.session.record(original)
        try await f.session.record(edited)
        f.port.shared = [
            SharedWorkout(id: original.id, start: original.start, end: original.end, repeated: false),
            SharedWorkout(id: edited.id, start: edited.start, end: instant(200), repeated: false),
            SharedWorkout(id: UUID(), start: instant(20), end: instant(35), repeated: false),
            SharedWorkout(id: UUID(), start: instant(20), end: instant(35), repeated: true),
            SharedWorkout(id: UUID(), start: instant(-10), end: instant(15), repeated: false)
        ]
        let checks = try await f.bridge.compareWorkouts()
        #expect(checks.map(\.status) == [.matched, .changed, .missing, .repeated])
        #expect(f.port.uploads.isEmpty && f.port.values.isEmpty && f.port.requests.count == 1)
        #expect(try await f.session.loadRecorded(original.id) == original)
        f.port.denied = [.workout]
        await #expect(throws: HealthFailure.permissions) { try await f.bridge.compareWorkouts() }
    }
}

extension BridgeTests {
    @Test func journalComparisonRequiresATapAndTheExactFieldWithoutWrites() async throws {
        let f = try await Mock()
        await f.bridge.start()
        let token = f.session.token
        #expect(f.bridge.intakeReader(.hydration, on: base, clock: clock, for: token) == nil)
        #expect(f.port.requests.isEmpty && f.port.reads == 0)
        f.port.external = [.water: 750, .caffeine: 90]
        await f.bridge.apply([.water])
        #expect(f.bridge.intakeReader(.caffeine, on: base, clock: clock, for: token) == nil)
        #expect(f.bridge.intakeReader(.hydration, on: instant(-86400), clock: clock, for: token) == nil)
        let day = clock.key(base)
        let initial = JournalEntry(day: day, note: "Synthetic note",
                                   answers: ["noop.3/journal/water": .init(yes: true, value: 350, note: "Edited locally")])
        try await f.session.update(initial, replacing: JournalEntry(day: day))
        let reads = f.port.reads
        let query = try #require(f.bridge.intakeReader(.hydration, on: base, clock: clock, for: token))
        #expect(f.port.reads == reads)
        let amount = try #require(try await query())
        #expect(amount.amount == 750 && amount.source.contains("iPhone") && amount.count == 1)
        #expect(f.port.fieldsRead.last == [.water])
        #expect(f.port.lastRange?.start == clock.start(of: base) && f.port.lastRange?.end == base)
        f.port.external = [:]
        #expect(try await query() == nil)
        f.port.external = [.water: 0]
        #expect(try await query() == nil)
        f.port.failPast = true
        await #expect(throws: HealthFailure.self) { try await query() }
        #expect(f.port.requests == [[.water]])
        #expect(f.port.values.isEmpty && f.port.uploads.isEmpty)
        #expect(try await f.session.journal(on: day) == initial)
        await f.bridge.apply([])
        await #expect(throws: HealthFailure.self) { try await query() }
    }

    @Test(arguments: ["2026-03-08", "2026-11-01"])
    func journalReviewUsesOneLocalDayIncludingClockChanges(_ key: String) async throws {
        let f = try await Mock()
        let local = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let day = try #require(local.start(key))
        let tomorrow = local.shifted(day, by: 1)
        let bridge = HealthBridge(session: f.session, port: f.port, clock: local,
                                  now: { tomorrow.addingTimeInterval(3600) })
        f.port.external = [.caffeine: 112.5]
        await bridge.start()
        await bridge.apply([.caffeine], history: true)
        let query = try #require(bridge.intakeReader(.caffeine, on: day, clock: local, for: f.session.token))
        let row = try #require(try await query())
        #expect(row.amount == 112.5)
        #expect(f.port.fieldsRead.last == [.caffeine])
        #expect(f.port.lastRange?.duration == (key == "2026-03-08" ? 23.0 : 25.0) * 3600)
        #expect(bridge.intakeReader(.caffeine, on: day, clock: clock, for: f.session.token) == nil)
        #expect(bridge.intakeReader(.caffeine, on: local.shifted(day, by: -13), clock: local, for: f.session.token) == nil)
        #expect(bridge.intakeReader(.caffeine, on: local.shifted(day, by: 2), clock: local, for: f.session.token) == nil)
    }

    @Test(arguments: ["source", "grant", "library", "stop"])
    func journalReviewDropsInFlightResultsAfterConsentOrSourceChanges(_ event: String) async throws {
        let f = try await Mock()
        await f.bridge.start()
        f.port.external = [.water: 400]
        await f.bridge.apply([.water])
        let query = try #require(f.bridge.intakeReader(.hydration, on: base, clock: clock, for: f.session.token))
        let session = f.session
        f.port.interrupt = { [weak f] in
            switch event {
            case "source": _ = try? await session.store.activate(.init(id: "other", model: "4"))
            case "grant": try? await session.set(nil, in: "settings", for: HealthOptions.key)
            case "library": try? await session.store.selectOnRestart("original", for: session.token)
            default: f?.bridge.stop()
            }
        }
        await #expect(throws: (any Error).self) { try await query() }
    }
}

extension BridgeTests {
    @Test func originalAndTwoRestoresUseSeparateHealthKeysAcrossRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backup = root.appending(path: "backup")
        let port = Port()
        let strap = Source(id: "local", model: "WHOOP 5", peripheralID: UUID())
        let record = activity()
        let unowned = activity()
        var scopes = [String]()
        var libraries = [String]()
        let fields: Set<HealthFeed> = [.heartRate, .workout, .route]
        for copy in 0..<3 {
            let store = try HealthStore.openSelected(under: root)
            let session: SourceSession
            if copy == 0 {
                session = try await .activate(strap, in: store)
                #expect(store.restoredLibraryID == nil)
            } else {
                session = try #require(await SourceSession.current(in: store))
                #expect(try await store.requiresReconnect())
                try await store.allowReconnect(for: session.token)
                let id = try #require(store.restoredLibraryID)
                #expect(!HealthScope(session).prefix.contains(id))
            }
            #expect(session.id == "local")
            if copy == 1 {
                // A restored copy from before Health identifiers were isolated
                // must not resume exports using a different key.
                var old = HealthOptions()
                old.apply(fields, at: instant(-100))
                try await session.save(old, in: "settings", for: HealthOptions.key)
                try await session.record(unowned, exportToHealth: true)
                #expect(try await session.data(in: "health.export", for: unowned.id.uuidString) != nil)
                #expect(await !HealthBridge.exportEnabled(for: session, at: record.start))
            }
            let selected = try #require(await store.libraries().first(where: { $0.open }))
            libraries.append(selected.id)
            let prefix = HealthScope(session).prefix
            #expect(!scopes.contains(prefix) && !prefix.contains("local"))
            scopes.append(prefix)
            var time = base
            let bridge = HealthBridge(session: session, port: port, clock: clock, now: { time })
            await bridge.start()
            #expect(bridge.options.enabled.isEmpty && port.requests.count == copy)
            await bridge.apply(fields)
            if copy == 1 {
                #expect(try await session.loadRecorded(unowned.id) == unowned)
                #expect(try await session.data(in: "health.export", for: unowned.id.uuidString) == nil)
            }
            if copy == 0 { try await store.backup(to: backup) }
            time = instant(180)
            #expect(try await bridge.compareWorkouts().isEmpty)
            // Same strap, minute and workout UUID across all three libraries.
            try await session.record(record, exportToHealth: true)
            let pulse = SensorSample(.heartRate, at: instant(5), value: Double(70 + copy), transport: "historical")
            _ = try await store.ingest(SensorBatch(id: "hr", samples: [pulse]), for: session.token)
            await bridge.exportPending()
            #expect(port.values.count == copy + 1 && port.ids.count == copy + 1)
            #expect(port.routes[prefix + ".workout." + record.id.uuidString]?.count == 2)
            #expect(try await bridge.compareWorkouts().map(\.status) == [.matched])
            bridge.stop()
            if copy < 2 { try await store.restoreOnRestart(from: backup, for: session.token) }
            else { try await store.selectOnRestart(libraries[1], for: session.token) }
            await store.close()
        }
        for index in [1, 0] {
            let store = try HealthStore.openSelected(under: root)
            let previous = try #require(await SourceSession.current(in: store))
            try await store.allowReconnect(for: previous.token)
            let other = try await SourceSession.activate(.init(id: "other", model: "4"), in: store)
            #expect(!scopes.contains(HealthScope(other).prefix))
            let session = try await SourceSession.activate(strap, in: store)
            #expect(session.token != previous.token && HealthScope(session).prefix == scopes[index])
            let bridge = HealthBridge(session: session, port: port, clock: clock, now: { instant(180) })
            await bridge.start()
            #expect(bridge.options.enabled == fields)
            #expect(try await bridge.compareWorkouts().map(\.status) == [.matched])
            #expect(port.uploads.count == 3 && port.requests.count == 3 && port.revisions.count == 3)
            bridge.stop()
            if index == 1 { try await store.selectOnRestart("original", for: session.token) }
            await store.close()
        }
    }
}
