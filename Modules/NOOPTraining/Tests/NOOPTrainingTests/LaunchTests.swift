import Foundation
import Testing

@testable import NOOPTraining

private actor LaunchStore {
    var table: [String: Data] = [:]
    var reads: [String] = []
    var legacyRequests = 0
    var fail = false
    var blockingKey: String?
    private var blocker: CheckedContinuation<Void, Never>?
    var blocked: Bool { blocker != nil }
    func block(_ key: String) { blockingKey = key }
    func release() {
        blockingKey = nil
        blocker?.resume()
        blocker = nil
    }
    func failing(_ value: Bool) { fail = value }
    func read(_ key: String) async -> Data? {
        reads.append(key)
        if blockingKey == key { await withCheckedContinuation { blocker = $0 } }
        return table[key]
    }
    func put(_ key: String, _ value: Data) { table[key] = value }
    func history() async throws -> [TrainingRecord] {
        legacyRequests += 1
        if blockingKey == "legacy" { await withCheckedContinuation { blocker = $0 } }
        if fail { throw TrainingProblem.offline }
        return [TrainingRecord(id: UUID(), title: "Run", sport: "Run", start: .distantPast, end: .distantPast)]
    }

    @MainActor func bind(_ model: TrainingModel, lift: Data? = nil) {
        model.configure(
            load: { await self.read($0) }, save: { await self.put($0, $1) },
            publish: { _ in }, complete: { _ in }, legacyLift: { lift },
            legacyWorkouts: { try await self.history() })
    }
}

private func awaitBlock(_ store: LaunchStore) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while await !store.blocked, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
    try #require(await store.blocked)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func idleLaunchJoinsMigrationAndHydrationWithoutDoubleReads() async throws {
    let store = LaunchStore(), model = TrainingModel()
    store.bind(model)
    await store.block("legacy")
    await model.prepareForLaunch()
    #expect(!model.isReady && model.restoring && !model.isActive)
    try await awaitBlock(store)
    let join = Task { await model.restore() }
    model.openSession()
    await store.release()
    await join.value
    #expect(model.isReady && model.isPresented && model.recentWorkoutCount == 1)
    guard case .setup = model.screen else { Issue.record("Missing queued setup"); return }
    model.minimize()
    await model.restore()
    #expect(await store.legacyRequests == 1)
    #expect(await store.reads == [TrainingPersistence.activeKey, TrainingPersistence.indexKey])
    let id = try #require(model.latestID)

    store.bind(model)
    await store.block(TrainingPersistence.indexKey)
    await model.prepareForLaunch()
    try await awaitBlock(store)
    #expect(model.restoring && !model.isReady)
    let detail = Task { await model.openDetail(id) }
    await store.release()
    await detail.value
    #expect(model.isReady && model.isPresented)
    guard case .detail(let shown) = model.screen else { Issue.record("Missing queued detail"); return }
    #expect(shown.id == id)
    #expect(await store.legacyRequests == 1)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func launchRecoversActiveDraftBeforeReturning() async throws {
    let store = LaunchStore(), model = TrainingModel()
    store.bind(model)
    await model.restore()
    await model.start(TrainingLaunch(gps: false), at: Date.now.addingTimeInterval(-120))
    let id = try #require(model.live?.id)
    model.send(.pause, sessionID: id)
    await model.flush()
    store.bind(model)
    await model.prepareForLaunch()
    #expect(model.isReady && model.isActive && model.isPresented && !model.restoring)
    #expect(model.live?.id == id && model.live?.paused == true)
    #expect(await store.legacyRequests == 1)
    model.reset()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func activeLegacyLiftBlocksLaunchAndOriginalIsReadOnly() async throws {
    let store = LaunchStore(), model = TrainingModel(), id = UUID()
    let bytes = Data("""
        {"schemaVersion":2,"userExercises":[],"routines":[],"sessions":[],
         "activeSession":{"id":"\(id)","title":"Strength","startedAt":"2026-07-12T14:00:00Z","sets":[]}}
        """.utf8)
    store.bind(model, lift: bytes)
    await model.prepareForLaunch()
    #expect(model.isReady && model.isActive && model.live?.id == id)
    #expect(await store.legacyRequests == 1)
    model.reset()
}

@MainActor @Test(.timeLimit(.minutes(1)))
func failedMigrationAllowsOneExplicitRetryOnly() async throws {
    let store = LaunchStore(), model = TrainingModel()
    await store.failing(true)
    store.bind(model)
    await model.prepareForLaunch()
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while model.restoring && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
    #expect(!model.restoring && !model.isReady && model.errorMessage != nil)
    #expect(await store.legacyRequests == 1)
    #expect(await store.table.isEmpty)
    await store.failing(false)
    await model.restore()
    #expect(model.isReady && model.errorMessage == nil && model.recentWorkoutCount == 1)
    #expect(await store.legacyRequests == 2)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func switchedSourceCannotPublishOrWriteDeferredHistory() async throws {
    let old = LaunchStore(), next = LaunchStore(), model = TrainingModel()
    old.bind(model)
    await old.block("legacy")
    await model.prepareForLaunch()
    try await awaitBlock(old)
    model.openSession()
    let wait = Task { await model.restore() }
    await Task.yield()
    next.bind(model)
    await old.release()
    await wait.value
    await model.restore()
    #expect(!model.isPresented && model.isReady && model.recentWorkoutCount == 1)
    #expect(await old.table.isEmpty)
    #expect(await next.legacyRequests == 1)
}

@MainActor @Test func missingTimelineCannotOverwriteAUniqueActiveDraft() async throws {
    let store = LaunchStore(), model = TrainingModel()
    store.bind(model)
    await model.restore()
    await model.start(TrainingLaunch(gps: false), at: Date.now.addingTimeInterval(-120))
    let draft = try #require(await store.table[TrainingPersistence.activeKey])
    let broken = LaunchStore()
    await broken.put(TrainingPersistence.activeKey, draft)
    broken.bind(model)
    await model.prepareForLaunch()
    #expect(!model.isReady && model.errorMessage != nil)
    #expect(await broken.table == [TrainingPersistence.activeKey: draft])
}

@MainActor @Test(.timeLimit(.minutes(1)))
func cancelledWorkoutLinkDuringLaunchNeverDisplaysOrReportsMissing() async throws {
    let store = LaunchStore(), model = TrainingModel()
    store.bind(model)
    await store.block("legacy")
    await model.prepareForLaunch()
    try await awaitBlock(store)
    let request = Task { await model.openDetail(UUID()) }
    await Task.yield()
    request.cancel()
    await store.release()
    await request.value
    await model.restore()
    #expect(model.isReady && !model.isPresented && model.errorMessage == nil)
}

@MainActor @Test(.timeLimit(.minutes(1)), arguments: [true, false])
func cancelledWorkoutReadIsSilentEvenWhenStorageFails(fail: Bool) async throws {
    let store = LaunchStore(), model = TrainingModel()
    model.configure(load: { await store.read($0) }, save: { await store.put($0, $1) },
                    publish: { _ in }, complete: { _ in }, legacyWorkouts: { try await store.history() },
                    loadRecorded: { _ in
                        _ = await store.read("suspended")
                        if fail { throw TrainingProblem.offline }
                        return nil
                    })
    await model.restore()
    let id = try #require(model.latestID)
    await store.block("suspended")
    let request = Task { await model.openDetail(id) }
    try await awaitBlock(store)
    request.cancel()
    await store.release()
    await request.value
    #expect(!model.isPresented && model.errorMessage == nil)
    // Ordinary storage errors still reach the user and successful reads remain usable.
    await model.openDetail(id)
    #expect(model.isPresented == !fail)
    #expect((model.errorMessage != nil) == fail)
}

@MainActor @Test(.timeLimit(.minutes(1)))
func laterEditorSupersedesSuspendedWorkoutEvenAfterDismissal() async throws {
    let store = LaunchStore(), model = TrainingModel()
    store.bind(model)
    await model.restore()
    let id = try #require(model.latestID)
    await store.block("training.legacy.0")
    let request = Task { await model.openDetail(id) }
    try await awaitBlock(store)
    let owner = UUID()
    model.registerEditor(owner, active: true)
    model.registerEditor(owner, active: false)
    await store.release()
    await request.value
    #expect(!model.isPresented && model.errorMessage == nil && !model.hasPendingEditor)
}

@MainActor @Test func editorProtectionTracksNestedDraftsAndSourceReset() async throws {
    let store = LaunchStore(), model = TrainingModel()
    store.bind(model)
    await model.restore()
    let id = try #require(model.latestID)
    let outer = UUID(), inner = UUID()
    model.registerEditor(outer, active: true)
    model.registerEditor(inner, active: true)
    model.registerEditor(inner, active: true)
    model.registerEditor(inner, active: false)
    #expect(model.hasPendingEditor)
    await model.openDetail(id)
    #expect(!model.isPresented && model.errorMessage == nil)
    model.registerEditor(outer, active: false)
    #expect(!model.hasPendingEditor)
    await model.openDetail(id)
    #expect(model.isPresented && !model.hasPendingEditor)
    model.editingLift = true
    #expect(model.hasPendingEditor)
    model.editingLift = false
    model.minimize()
    #expect(model.openSetup(lift: true))
    #expect(model.hasPendingEditor)
    model.minimize()
    #expect(!model.hasPendingEditor)
    await model.start(TrainingLaunch(gps: false), at: noon)
    let session = try #require(model.live?.id)
    #expect(model.hasPendingEditor)
    model.minimize()
    #expect(model.isActive && !model.hasPendingEditor)
    model.openSession()
    model.apply(.pause, id: session, at: plus(80))
    model.review()
    #expect(model.hasPendingEditor)
    model.registerEditor(outer, active: true)
    model.reset()
    #expect(!model.hasPendingEditor)
    model.registerEditor(inner, active: true)
    model.registerEditor(outer, active: false)
    #expect(model.hasPendingEditor)
    model.registerEditor(inner, active: false)
    #expect(!model.hasPendingEditor)
}

@Test func editorDestinationsProtectHiddenTrainStack() {
    let plan = TrainingPlan(date: noon, title: "Run", remind: false, sport: "Running")
    for item in [TrainDestination.plan(noon), .editPlan(plan), .newRoutine, .routine(UUID()),
                 .settings, .plates, .importRoutines, .manual] {
        #expect(item.protectsEditor)
        #expect(TrainDestination.requestedDay(noon, path: [.lift, item], covered: false) == nil)
    }
    for item in [TrainDestination.lift, .library, .progress, .history, .schedule(noon)] {
        #expect(!item.protectsEditor)
    }
}
