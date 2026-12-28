import Foundation
import Testing

@testable import NOOPTraining

actor Fixture {
    var files: [String: Data] = [:]
    var delivered: [UUID: TrainingRecord] = [:]
    var failCompletion = false
    var failKey: String?
    var scoreCount = 0
    var completions = 0
    func fail(_ key: String?) { failKey = key }
    func completeFailure(_ next: Bool) { failCompletion = next }
    func read(_ key: String) -> Data? { files[key] }
    func put(_ key: String, _ bytes: Data) throws {
        guard key != failKey else { throw TrainingProblem.offline }
        files[key] = bytes
    }
    func enrich(_ row: TrainingRecord) -> TrainingRecord {
        scoreCount += 1
        var result = row
        result.strain = 13.25
        result.energyKcal = 350
        return result
    }
    func complete(_ row: TrainingRecord) throws {
        completions += 1
        delivered[row.id] = row
        if failCompletion { throw TrainingProblem.offline }
    }
    @MainActor func connect(_ model: TrainingModel, legacy: Data? = nil) {
        model.configure(
            load: { key in await self.read(key) },
            save: { key, data in try await self.put(key, data) },
            publish: { _ in }, complete: { row in try await self.complete(row) },
            legacyLift: { legacy }, enrich: { row in await self.enrich(row) })
    }
}

@MainActor @Test func restoredWorkoutHonorsIdentityAndRetainsRouteChunks() async throws {
    let disk = Fixture()
    let source = TrainingModel()
    disk.connect(source)
    await source.restore()
    #expect(source.isReady)
    await source.start(TrainingLaunch(), at: noon)
    let id = try #require(source.live?.id)
    source.apply(.pause, id: UUID(), at: plus(1))
    #expect(source.live?.paused == false)
    for n in 0..<600 {
        let t = Double(n)
        source.ingest(point: fix(t, 0.00002 * t), now: plus(t))
    }
    await source.flush()
    #expect(source.session?.track.blocks == 2)
    #expect(source.session?.track.tail.count == 88)
    source.reset()
    let restored = TrainingModel()
    disk.connect(restored)
    await restored.restore()
    #expect(restored.isPresented)
    #expect(restored.session?.id == id)
    #expect(restored.session?.track.last == nil)
    restored.ingest(point: fix(605, 1), now: plus(605))
    restored.apply(.pause, id: id, at: plus(650))
    await restored.finish(title: "Trail", note: "hello", effort: 7)
    #expect(restored.session == nil)
    let stored = try #require(await disk.delivered[id])
    #expect(stored.route.count == 601)
    #expect(stored.route.last?.segment == 1)
    #expect((1300...1400).contains(stored.meters))
    #expect(stored.strain == 13.25)
    #expect(stored.energyKcal == 350)
    #expect(stored.effort == 7 && stored.note == "hello")
    #expect(await disk.read(TrainingPersistence.routeKey(id, 0)) == Data())
    let again = TrainingModel()
    disk.connect(again)
    await again.restore()
    #expect(!again.isActive && again.latestID == id)
    await again.openDetail(id)
    guard case .detail(let row) = again.screen else {
        Issue.record("Missing detail")
        return
    }
    #expect(row == stored)
}

@MainActor @Test func completionCanRetryAfterTerminationWithoutMutatingHistory() async throws {
    let disk = Fixture()
    let source = TrainingModel()
    disk.connect(source)
    await source.restore()
    await source.start(TrainingLaunch(), at: noon)
    let id = try #require(source.live?.id)
    source.apply(.pause, id: id, at: plus(120))
    await disk.completeFailure(true)
    await source.finish(title: "Original", note: "1", effort: 4)
    #expect(source.errorMessage != nil)
    #expect(source.latestID == nil && source.session?.ending == true)
    await source.discard()
    #expect(source.session != nil)
    source.reset()
    let restored = TrainingModel()
    disk.connect(restored)
    await restored.restore()
    #expect(restored.session?.ending == true)
    await disk.completeFailure(false)
    await restored.finish(title: "New", note: "2", effort: 1)
    let saved = try #require(await disk.delivered[id])
    #expect(saved.title == "Original" && saved.note == "1")
    #expect(await disk.completions == 2)
    #expect(await disk.scoreCount == 1)
    #expect(await disk.delivered.count == 1)
    #expect(restored.latestID == id)
}

@MainActor @Test func failedInitialWriteAndBadIndexAreNeverPresentedAsSuccess() async throws {
    let disk = Fixture()
    let source = TrainingModel()
    disk.connect(source)
    await source.restore()
    await disk.fail(TrainingPersistence.activeKey)
    await source.start(TrainingLaunch(), at: noon)
    #expect(source.live == nil && source.session == nil && source.errorMessage != nil)
    let bytes = Data([0x01, 0x03])
    try await disk.put(TrainingPersistence.indexKey, bytes)
    disk.connect(source)
    await source.restore()
    #expect(source.isReady == false)
    #expect(await disk.read(TrainingPersistence.indexKey) == bytes)
}

@MainActor @Test func failedDraftWriteDoesNotLoseLiveEdits() async throws {
    let disk = Fixture()
    let source = TrainingModel()
    disk.connect(source)
    await source.restore()
    await source.start(TrainingLaunch(), at: noon)
    let id = try #require(source.live?.id)
    await disk.fail(TrainingPersistence.activeKey)
    source.apply(.pause, id: id, at: plus(40))
    await source.flush()
    #expect(source.checkpointMessage != nil)
    await disk.fail(nil)
    await source.flush()
    #expect(source.checkpointMessage == nil)
    source.reset()
    disk.connect(source)
    await source.restore()
    #expect(source.live?.paused == true)
    #expect(source.live?.elapsed == 40)
    await source.discard()
    #expect(!source.isActive)
    #expect(await disk.delivered.isEmpty)
}

@MainActor @Test func migrationReadsReceiptDataAndDoesNotRepublishHistoricalScores() async throws {
    let source = TrainingModel()
    let disk = Fixture()
    let routine = UUID()
    let first = UUID()
    let active = UUID()
    let movement = try #require(Movement.lookup(25)).id
    let bytes = Data(
        """
        {"schemaVersion":2,"userExercises":[],"routines":[
          {"id":"\(routine)","name":"Test","notes":"Day 1","trainingMode":"strength",
           "exerciseIDs":["\(movement)"],"exercisePlans":[{"exerciseID":"\(movement)","sets":"4",
           "reps":"6-8","rest":"2 min","targetEffort":"RPE 8","notes":"pause","targetWeightPounds":135}]}],
          "sessions":[{"id":"\(first)","routineID":"\(routine)","title":"Completed","startedAt":"2026-07-01T13:00:00Z",
          "endedAt":"2026-07-01T14:00:00Z","sets":[{"id":"\(UUID())","exerciseID":"\(movement)","weight":100,"reps":8,
          "rpe":8,"isWarmup":false,"effortRated":false,"notes":"slow","completedAt":"2026-07-01T13:05:00Z"}]}],
          "activeSession":{"id":"\(active)","routineID":"\(routine)","title":"Still here","startedAt":"2026-07-12T14:00:00Z","sets":[]},
          "scheduledWorkouts":[{"id":"\(UUID())","routineID":"\(routine)","plannedAt":"2027-01-01T08:00:00Z","note":""}]}
        """.utf8)
    let start = try Date("2026-07-01T13:00:00Z", strategy: .iso8601)
    let historical: TrainingRecord = {
        var row = TrainingRecord(
            id: first, title: "Strength Training", sport: "Strength Training", start: start,
            end: start.addingTimeInterval(3600), averageBPM: 122, maxBPM: 161, note: "Completed")
        row.strain = 9.8
        row.energyKcal = 310
        return row
    }()
    source.configure(
        load: { await disk.read($0) }, save: { try await disk.put($0, $1) }, publish: { _ in },
        complete: { try await disk.complete($0) }, legacyLift: { bytes }, legacyWorkouts: { [historical] },
        enrich: { await disk.enrich($0) })
    await source.restore()
    #expect(source.latestID == first && source.live?.id == active)
    #expect(source.recentWorkoutCount == 1)
    let combined = try await source.record(first)
    #expect(combined.title == "Completed" && combined.sets.count == 1)
    #expect(combined.strain == 9.8 && combined.energyKcal == 310 && combined.averageBPM == 122)
    #expect(combined.note.isEmpty)
    #expect(source.scheduled.first?.remind == false)
    #expect(source.session?.currentItem?.restSeconds == 120)
    #expect(source.session?.currentItem?.move.name.lowercased() == "barbell bench press")
    let previous = try #require(source.index.progress(movement).first)
    #expect(abs(previous.weightKg - 45.359237) < 1e-7)
    #expect(previous.peakRPE == nil)
    #expect(await disk.completions == 0)
    #expect(await disk.scoreCount == 0)
    source.reset()
    disk.connect(source, legacy: Data("not json".utf8))
    await source.restore()
    #expect(source.live?.id == active && source.latestID == first)
}

@MainActor @Test func importsLargeHistoryInPagesAndSeeksByIdentity() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    let history = (0..<1_024).map { n -> TrainingRecord in
        let start = plus(-86_400 * Double(n))
        return TrainingRecord(
            id: UUID(), title: "Day \(n)", sport: "Running", start: start, end: start.addingTimeInterval(900))
    }
    model.configure(
        load: { key in await disk.read(key) }, save: { key, data in try await disk.put(key, data) },
        publish: { _ in }, complete: { _ in }, legacyWorkouts: { history })
    await model.restore()
    #expect(model.recentWorkoutCount == history.count)
    #expect(await disk.files.count == 10)
    await model.openDetail(history[512].id)
    guard case .detail(let loaded) = model.screen else {
        Issue.record("No detail")
        return
    }
    #expect(loaded == history[512])
}

@MainActor @Test func staleRestoreCannotPublishAcrossDeviceChanges() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    let state = AsyncStream<Void>.makeStream()
    let gate = AsyncStream<Void>.makeStream()
    model.configure(
        load: { _ in
            state.continuation.yield(())
            for await _ in gate.stream { break }
            throw TrainingProblem.offline
        }, save: { _, _ in }, publish: { _ in }, complete: { _ in })
    let task = Task { await model.restore() }
    for await _ in state.stream { break }
    disk.connect(model)
    await model.restore()
    gate.continuation.finish()
    await task.value
    #expect(model.isReady)
    #expect(model.errorMessage == nil)
}

@MainActor @Test func timedRoutineCompletesOnceAndNewExercisesPersist() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    disk.connect(model)
    await model.restore()
    let move = Movement(name: "New movement", muscle: "Chest", equipment: "Cable")
    let routine = Routine(name: "Push", items: [Prescription(move: move)])
    let plan = TrainingPlan(id: UUID(), date: noon, title: routine.name, remind: true, routineID: routine.id)
    let saved = await model.editIndex {
        $0.plans = [plan]
        $0.routines = [routine]
    }
    #expect(saved)
    model.openPlan(plan.id)
    guard case .setup(let launch) = model.screen else {
        Issue.record("Expected setup")
        return
    }
    await model.start(launch, at: noon)
    let id = try #require(model.live?.id)
    model.changeSession { session in
        session.add(TrainingSet(movement: move, kg: 25, reps: 8, rpe: 9, warmup: false, at: plus(40)), at: plus(40))
    }
    model.apply(.pause, id: id, at: plus(120))
    await model.finish(title: "Push", note: "Training", effort: 6)
    #expect(model.index.plans.first?.completedID == id)
    #expect(!model.isActive && model.scheduled.isEmpty)
    #expect(model.index.exercises.contains(move))
    await model.finish(title: "Duplicate", note: "", effort: nil)
    #expect(await disk.completions == 1)
}

@MainActor @Test func importRefreshUsesPayloadAndAvoidsDuplicateRows() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    host.configure(
        load: { await disk.read($0) }, save: { try await disk.put($0, $1) },
        publish: { _ in }, complete: { _ in },
        legacyWorkouts: { await disk.delivered.values.map { $0 } },
        loadRecorded: { id in await disk.delivered[id] })
    await host.restore()
    var row = TrainingRecord(id: UUID(), title: "Imported", sport: "Running", start: noon, end: plus(350))
    row.heartRate = [TrainingPulse(date: noon, bpm: 120, segment: 0)]
    try await disk.complete(row)
    #expect(await host.refreshHistory())
    #expect(await host.refreshHistory())
    #expect(host.recentWorkoutCount == 1)
    await host.openDetail(row.id)
    guard case .detail(let actual) = host.screen else {
        Issue.record("Missing detail")
        return
    }
    #expect(actual == row)
    #expect(await disk.completions == 1)
}

@MainActor @Test func routineReviewsRequireKnownExercisesAndUniqueNames() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    disk.connect(model)
    await model.restore()
    let candidates = await model.exercises(matching: "squat")
    #expect(candidates.count <= 24)
    let id = try #require(candidates.first?.id)
    #expect(await model.saveRoutine(name: "Coach day", exerciseIDs: [id]))
    #expect(!(await model.saveRoutine(name: "Coach DAY", exerciseIDs: [id])))
    #expect(!(await model.saveRoutine(name: "Unknown", exerciseIDs: [UUID()])))
    #expect(!(await model.saveRoutine(name: "Duplicate", exerciseIDs: [id, id])))
    #expect(model.savedRoutines.last?.items.map(\.id) == [id])
}

@Test func historyWindowMatchesLinearScanAcrossTenThousandWorkouts() throws {
    var archive = TrainingIndex()
    archive.summaries = (0..<10000).map { n in
        let date = plus(Double(-3600 * (n / 2)))
        return TrainingSummary(
            TrainingRecord(
                id: UUID(), title: "Run", sport: "Running", start: date,
                end: date.addingTimeInterval(90)))
    }
    _ = try archive.validated()
    let windows = (0..<96).map { offset in
        let date = plus(Double((offset - 81) * 86400))
        return DateInterval(start: date, duration: offset.isMultiple(of: 2) ? 86400 : 604800)
    }
    var linear: [[UUID]] = []
    var bounded: [[UUID]] = []
    let before = ContinuousClock().measure {
        linear = windows.map { interval in
            archive.summaries.filter { $0.start >= interval.start && $0.start < interval.end }.map(\.id)
        }
    }
    let after = ContinuousClock().measure {
        bounded = windows.map { archive.workouts(from: $0.start, before: $0.end).map(\.id) }
    }
    #expect(linear == bounded)
    #expect(archive.workouts(from: noon, before: noon).isEmpty)
    print("Training history 96 windows × 10,000 receipts. Linear \(before), bounded \(after)")
}

extension Fixture {
    fileprivate func remove(_ id: UUID, changes: [String: Data?]) throws {
        guard failKey == nil else { throw TrainingProblem.offline }
        guard delivered[id] != nil, changes.keys.contains(TrainingPersistence.recordKey(id)),
            changes.keys.contains(TrainingPersistence.indexKey)
        else { throw TrainingProblem.invalid }
        delivered[id] = nil
        for (key, data) in changes { files[key] = data }
    }
}

@MainActor @Test func candidateRequiresReviewAndDeletionIsAtomic() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    host.configure(
        load: { await disk.read($0) }, save: { try await disk.put($0, $1) },
        publish: { _ in }, complete: { try await disk.complete($0) },
        remove: { try await disk.remove($0, changes: $1) })
    #expect(!host.reviewCandidate(sport: "Running", start: noon, end: plus(1800)))
    await host.restore()
    #expect(!host.reviewCandidate(sport: "Running", start: plus(5), end: noon))
    #expect(!host.reviewCandidate(sport: " ", start: noon, end: plus(100)))
    #expect(host.reviewCandidate(sport: "Running", start: noon, end: plus(1800)))
    #expect(!host.reviewCandidate(sport: "Cycling", start: noon, end: plus(1800)))
    guard case .candidate("Running", let start, let end) = host.screen else {
        Issue.record("Expected manual editor")
        return
    }
    #expect(start == noon && end == plus(1800))
    host.minimize()
    #expect(await disk.completions == 0)
    #expect(host.recentWorkoutCount == 0)
    #expect(host.reviewCandidate(sport: "Running", start: noon, end: plus(1800)))
    await host.saveManual(sport: "Cycling", start: plus(60), end: plus(1740), meters: 2000, note: "Edited")
    let id = try #require(host.latestID)
    let record = try #require(await disk.delivered[id])
    #expect(record.sport == "Cycling" && record.start == plus(60) && record.end == plus(1740))
    #expect(record.meters == 2000 && record.note == "Edited")
    #expect(host.canRemove(id))
    await host.openDetail(id)
    await disk.fail("deletion")
    await host.removeWorkout(id)
    #expect(host.recentWorkoutCount == 1 && host.isPresented)
    #expect(await disk.delivered[id] != nil)
    await disk.fail(nil)
    await host.removeWorkout(id)
    #expect(host.recentWorkoutCount == 0 && !host.isPresented)
    #expect(await disk.delivered[id] == nil)
    #expect(await disk.files[TrainingPersistence.recordKey(id)] == nil)
    disk.connect(host)
    await host.restore()
    #expect(host.recentWorkoutCount == 0)
}

@MainActor @Test func legacyWorkoutsCanBeReviewedButRemainReadOnly() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    let row = TrainingRecord(
        id: UUID(), title: "Old manual entry", sport: "Running", start: noon, end: plus(900), note: "Old note")
    host.configure(
        load: { await disk.read($0) }, save: { try await disk.put($0, $1) },
        publish: { _ in }, complete: { try await disk.complete($0) }, legacyWorkouts: { [row] },
        remove: { try await disk.remove($0, changes: $1) })
    await host.restore()
    await host.openDetail(row.id)
    guard case .detail(let detail) = host.screen else {
        Issue.record("Expected legacy workout")
        return
    }
    #expect(detail == row)
    #expect(!host.canRemove(row.id))
    await host.removeWorkout(row.id)
    #expect(host.recentWorkoutCount == 1)
}

@MainActor @Test func manualSaveFailureRemainsResumableWhileMinimized() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    disk.connect(host)
    await host.restore()
    await disk.completeFailure(true)
    await host.saveManual(sport: "Walking", start: noon, end: plus(300), meters: 0, note: "")
    host.minimize()
    #expect(host.isActive && host.live == nil && !host.isPresented)
    #expect(!host.reviewCandidate(sport: "Cycling", start: noon, end: plus(2000)))
    host.openSession()
    guard case .review = host.screen else {
        Issue.record("Expected interrupted save review")
        return
    }
    await disk.completeFailure(false)
    await host.finish(title: "", note: "", effort: nil)
    #expect(host.recentWorkoutCount == 1)
    #expect(!host.isActive)
}

@MainActor @Test func shortcutSetupIsReviewOnlyAndCannotReplaceSession() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    #expect(!model.openSetup(lift: true))
    await model.restore()
    let previous = await disk.files
    #expect(model.openSetup(lift: true))
    guard case .setup(let launch) = model.screen else {
        Issue.record("Missing review")
        return
    }
    #expect(launch.routine?.items.isEmpty == true)
    #expect(!model.isActive && model.live == nil)
    #expect(!model.openSetup(lift: false))
    model.minimize()
    #expect(model.openSetup(lift: false))
    #expect(await disk.files == previous)
    await model.start(TrainingLaunch(), at: noon)
    let identity = try #require(model.live?.id)
    model.minimize()
    #expect(!model.openSetup(lift: true))
    #expect(model.live?.id == identity && model.live?.paused == false)
}

@MainActor @Test func failedRestoreOnlyAllowsLeavingIdleDamageUntilRetry() async throws {
    let model = TrainingModel()
    let fixture = Fixture()
    fixture.connect(model)
    #expect(!model.canLeaveFailedRestore)
    try await fixture.put(TrainingPersistence.indexKey, Data([0xde, 0xad]))
    await model.restore()
    #expect(model.canLeaveFailedRestore)
    #expect(!model.canRefreshHistory)
    let encoder = PropertyListEncoder()
    try await fixture.put(TrainingPersistence.indexKey, encoder.encode(TrainingIndex()))
    try await fixture.put(TrainingPersistence.activeKey, encoder.encode([String: String]()))
    await model.restore()
    #expect(!model.canLeaveFailedRestore)
    #expect(model.canRefreshHistory)
    await model.start(TrainingLaunch(), at: noon)
    #expect(!model.canLeaveFailedRestore && !model.canRefreshHistory)
}
