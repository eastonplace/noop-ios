import Foundation
import Testing
@testable import NOOPStorage

@Test func undoRequiresExactDurableTrainAcknowledgement() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(.init(id: "active", model: "5"))
    let id = UUID(), page = "training.legacy.0"
    var input = ImportedHistory()
    input.workouts = [.init(id: id, start: at(100), end: at(200), sport: "Lift", origin: "import.hevy")]
    _ = try await store.importHistory(input, origin: "Hevy", fingerprint: "lift", for: token)
    let previous = BlobChange(namespace: "training", id: page, data: Data([1]))
    let cleanup = BlobChange(namespace: "training", id: page, data: nil)
    try await store.reconcileRemovedWorkouts([previous], expected: [], for: token)
    let imported = try #require(await store.reversibleImports(source: token.id).first)
    #expect(try await store.undoImport(imported, for: token) == 1)
    await store.close()

    let reopened = try HealthStore.openSelected(under: box.folder)
    #expect(try await reopened.removedImportWorkouts(for: token) == [id])
    await #expect(throws: StorageError.concurrentChange) {
        try await reopened.reconcileRemovedWorkouts([cleanup], expected: [], for: token)
    }
    await #expect(throws: StorageError.concurrentChange) {
        try await reopened.reconcileRemovedWorkouts([.init(namespace: "settings", id: "x", data: nil)], expected: [id], for: token)
    }
    #expect(try await reopened.blob(namespace: "training", id: page, source: token.id) == Data([1]))
    let backup = box.folder.appending(path: "export")
    try await reopened.backup(to: backup)
    try await reopened.restoreOnRestart(from: backup, for: token)
    await reopened.close()
    let copy = try HealthStore.openSelected(under: box.folder)
    let current = try #require(await copy.currentToken())
    #expect(try await copy.removedImportWorkouts(for: current) == [id])
    _ = try await copy.importHistory(input, origin: "Hevy", fingerprint: "lift", for: current)
    await #expect(throws: StorageError.concurrentChange) {
        try await copy.reconcileRemovedWorkouts([cleanup], expected: [id], for: current)
    }
    let again = try #require(await copy.reversibleImports(source: current.id).first)
    _ = try await copy.undoImport(again, for: current)
    let other = try await copy.activate(.init(id: "other", model: "4"))
    #expect(try await copy.removedImportWorkouts(for: other).isEmpty)
    await #expect(throws: StorageError.staleSource) {
        try await copy.reconcileRemovedWorkouts([cleanup], expected: [id], for: current)
    }
    let active = try await copy.activate(.init(id: "active", model: "5"))
    try await copy.reconcileRemovedWorkouts([cleanup], expected: [id], for: active)
    #expect(try await copy.removedImportWorkouts(for: active).isEmpty)
    #expect(try await copy.blob(namespace: "training", id: page, source: active.id) == nil)
    await copy.close()
}

@Test func analysisImportAndUndoInvalidateOnlyInsertedDaysAndRetainUnfinishedWork() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(.init(id: "active", model: "5"))
    let days = (10...14).map { "2026-11-" + String($0) }
    try await store.save(DaySummary(day: days[0], model: "3"), for: token, sealed: true)
    try await store.save(DaySummary(day: days[1], model: "3"), for: token)
    try await store.save(DaySummary(day: days[2], model: "previous"), for: token)
    let matching = try await store.analysisDays(from: days[0], through: days[4], for: token, model: "3")
    #expect(matching == [days[1]])
    var rows = ImportedHistory()
    rows.summaries = [days[0], days[3]].map { .init(day: $0, model: "import.whoop", recovery: 76) }
    rows.healthTotals[days[4]] = Data([42])
    _ = try await store.importHistory(rows, origin: "WHOOP", fingerprint: "daily", for: token)
    let initial = try await store.analysisBatch(for: token, until: .now, zone: "GMT")
    #expect(initial.hasWork && initial.ranges.isEmpty)
    #expect(initial.historyDays == [days[3]])
    #expect(initial.editedDays == [days[4]])
    try await store.publish([], receipts: [], for: token, batch: initial, remaining: [days[1]])
    let resumed = try await store.analysisBatch(for: token, until: .now, zone: "GMT")
    #expect(resumed.resume == [days[1]])
    let batch = try #require(await store.reversibleImports(source: token.id).first)
    _ = try await store.undoImport(batch, for: token)
    await #expect(throws: StorageError.concurrentChange) {
        try await store.publish([], receipts: [], for: token, batch: resumed)
    }
    let undo = try await store.analysisBatch(for: token, until: .now, zone: "GMT")
    #expect(undo.resume == nil && undo.historyDays == [days[3]])
    #expect(undo.editedDays == [days[1], days[3], days[4]])
    try await store.publish([], receipts: [], for: token, batch: undo)
    #expect(try await !store.analysisBatch(for: token, until: .now, zone: "GMT").hasWork)
    await store.close()
}

@Test func oldCursorReplansSleepAndWorkoutAfterUpgrade() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(.init(id: "active", model: "5"))
    var rows = ImportedHistory()
    rows.sleep = [("2026-11-12", .init(start: at(100), end: at(200), origin: "import.whoop"))]
    rows.workouts = [.init(id: UUID(), start: at(4000), end: at(4100), sport: "Run", origin: "import.whoop")]
    _ = try await store.importHistory(rows, origin: "WHOOP", fingerprint: "activity", for: token)
    let initial = try await store.analysisBatch(for: token, until: .now, zone: "GMT")
    #expect(Set(initial.ranges) == [at(100)...at(200), at(4000)...at(4100)])
    var old = initial.fence
    old.version = nil
    old.remaining = ["2026-11-13"]
    try await store.putBlob(JSONEncoder().encode(old), namespace: "analysis.cursor", id: "pages", for: token)
    let next = try await store.analysisBatch(for: token, until: .now, zone: "GMT")
    #expect(next.resume == nil && next.editedDays == old.remaining)
    #expect(Set(next.ranges) == Set(initial.ranges))
    await store.close()
}

@Test func separatelyPairedAliasesStayWithTheirOwnersEvenIfLineageMatches() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        UPDATE pairedDevice SET status='paired',historyLineage='shared';
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt,historyLineage)
            VALUES('other','WHOOP','4.0','liveBLE','hr','active',0,0,'shared'),
                  ('other-noop','WHOOP','4.0','liveBLE','hr','paired',0,0,'shared');
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES
            ('my-whoop-noop','2026-12-23',63),('other-noop','2026-12-23',38);
        INSERT INTO workout(deviceId,startTs,endTs,sport,source) VALUES ('my-whoop',100,300,'Run','manual');
        INSERT INTO sleepSession(deviceId,startTs,endTs) VALUES ('my-whoop-noop',500,1000);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    #expect(try await store.latestDay(source: "other") == nil)
    #expect(try await store.latestDay(source: "other-noop")?.recovery == 38)
    #expect(try await store.workouts(from: at(10), to: at(1200), source: "other").isEmpty)
    #expect(try await store.sleep(from: at(10), to: at(1200), source: "other").isEmpty)
    let prior = try #require(await store.sources().first { $0.id == "my-whoop" })
    let selected = try await store.activate(prior)
    #expect(try await store.latestDay(source: selected.id)?.recovery == 63)
    #expect(try await store.workouts(from: at(10), to: at(1200), source: selected.id).count == 1)
    #expect(try await store.sleep(from: at(10), to: at(1200), source: selected.id).count == 1)
    await store.close()
}

@Test func pendingTrainRefreshSurvivesRestartAndRejectsAnOlderImportSnapshot() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(.init(id: "A", model: "5"))
    let key = "training.import.pending.v1"
    let timeline = BlobChange(namespace: "training", id: "training.timeline.v1", data: Data([12]))
    var input = ImportedHistory()
    input.workouts = [.init(id: UUID(), start: at(100), end: at(200), sport: "Run", origin: "import.whoop")]
    _ = try await store.importHistory(input, origin: "WHOOP", fingerprint: "one", for: token)
    await store.close()

    let reopened = try HealthStore.openSelected(under: box.folder)
    let first = try #require(await reopened.blob(namespace: "training", id: key, source: token.id))
    #expect(try await reopened.blob(namespace: "training", id: key, source: "B") == nil)
    _ = try await reopened.importHistory(input, origin: "WHOOP", fingerprint: "duplicate", for: token)
    #expect(try await reopened.blob(namespace: "training", id: key, source: token.id) == first)
    input.workouts = [.init(id: UUID(), start: at(300), end: at(400), sport: "Run", origin: "import.whoop")]
    _ = try await reopened.importHistory(input, origin: "WHOOP", fingerprint: "two", for: token)
    let second = try #require(await reopened.blob(namespace: "training", id: key, source: token.id))
    #expect(second != first)
    let stale = BlobChange(namespace: "training", id: key, data: first)
    await #expect(throws: StorageError.concurrentChange) {
        try await reopened.reconcileRemovedWorkouts([timeline, stale], expected: [], for: token)
    }
    #expect(try await reopened.blob(namespace: "training", id: timeline.id, source: token.id) == nil)
    let current = BlobChange(namespace: "training", id: key, data: second)
    let batch = try #require(await reopened.reversibleImports(source: token.id).first { $0.id == "two" })
    let removed = input.workouts[0].id
    #expect(try await reopened.undoImport(batch, for: token) == 1)
    await #expect(throws: StorageError.concurrentChange) {
        try await reopened.reconcileRemovedWorkouts([timeline, current], expected: [], for: token)
    }
    #expect(try await reopened.blob(namespace: "training", id: key, source: token.id) == second)
    try await reopened.reconcileRemovedWorkouts([timeline, current], expected: [removed], for: token)
    #expect(try await reopened.blob(namespace: "training", id: timeline.id, source: token.id) == timeline.data)
    #expect(try await reopened.blob(namespace: "training", id: key, source: token.id) == nil)
    #expect(try await reopened.removedImportWorkouts(for: token).isEmpty)
    await reopened.close()
}

@Test func restoredCopyDropsDraftRouteBlocksOnlyAndKeepsPendingRefresh() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let original = try HealthStore.openSelected(under: box.folder)
    let token = try await original.activate(.init(id: "A", model: "5"))
    let archive = box.folder.appending(path: "backup")
    let route = "training.route.\(UUID().uuidString).0"
    let draft = "training.draft.v1"
    let retained = ["training.workout.\(UUID().uuidString)", "training.timeline.v1", "training.import.pending.v1"]
    let payload = Data([9, 7, 6])
    let trace = Data(String(repeating: "synthetic-route-point", count: 1024).utf8)
    for id in retained + [draft] {
        try await original.putBlob(payload, namespace: "training", id: id, for: token)
    }
    try await original.putBlob(trace, namespace: "training", id: route, for: token)
    try await original.backup(to: archive)
    let detached = try await HealthStore.restoreBackup(from: archive, to: box.folder.appending(path: "detached"))
    let sample = trace.prefix(256)
    #expect(try Data(contentsOf: archive.appending(path: "noop.sqlite")).range(of: sample) != nil)
    #expect(try Data(contentsOf: detached.database).range(of: sample) == nil)
    try await original.restoreOnRestart(from: archive, for: token)
    await original.close()
    let copy = try HealthStore.openSelected(under: box.folder)
    let active = try #require(await copy.currentToken())
    #expect(try await copy.blob(namespace: "training", id: route, source: active.id) == nil)
    let empty = try #require(await copy.blob(namespace: "training", id: draft, source: active.id))
    #expect(try PropertyListDecoder().decode([String: String].self, from: empty).isEmpty)
    for id in retained {
        #expect(try await copy.blob(namespace: "training", id: id, source: active.id) == payload)
    }
    try await copy.selectOnRestart("original", for: active)
    await copy.close()
    let back = try HealthStore.openSelected(under: box.folder)
    #expect(try await back.blob(namespace: "training", id: route, source: token.id) == trace)
    for id in retained + [draft] {
        #expect(try await back.blob(namespace: "training", id: id, source: token.id) == payload)
    }
    await back.close()
}
