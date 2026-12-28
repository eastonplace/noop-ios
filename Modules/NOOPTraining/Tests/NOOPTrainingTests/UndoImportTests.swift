import Foundation
import Testing

@testable import NOOPTraining

private actor UndoLibrary {
    var files: [String: Data] = [:]
    var rows: [TrainingRecord] = []
    var removed = Set<UUID>()
    var fail = false
    var commits = 0
    var historyReads = 0
    func history() -> [TrainingRecord] {
        historyReads += 1
        return rows
    }
    var legacy: Data?

    func set(_ rows: [TrainingRecord], removing ids: Set<UUID> = [], fail: Bool = false, legacy: Data? = nil) {
        self.rows = rows
        removed = ids
        self.fail = fail
        self.legacy = legacy
    }
    func read(_ key: String) -> Data? { files[key] }
    func write(_ key: String, _ value: Data) { files[key] = value }
    func reconcile(_ expected: Set<UUID>, _ changes: [String: Data?]) throws {
        guard !fail, expected == removed else { throw TrainingProblem.stale }
        for (key, data) in changes {
            if key == TrainingPersistence.pendingImportKey {
                guard data == files[key] else { throw TrainingProblem.stale }
                files[key] = nil
            } else { files[key] = data }
        }
        removed.removeAll()
        commits += 1
    }
    @MainActor func connect(_ model: TrainingModel) {
        model.configure(
            load: { await self.read($0) }, save: { await self.write($0, $1) }, publish: { _ in },
            complete: { _ in }, legacyLift: { await self.legacy }, legacyWorkouts: { await self.history() },
            removedImportWorkouts: { await self.removed },
            reconcileRemovedWorkouts: { try await self.reconcile($0, $1) })
    }
}

private func importedRun(_ n: Int) -> TrainingRecord {
    TrainingRecord(
        id: UUID(), title: "Run \(n)", sport: "Running", start: plus(-Double(n) * 600),
        end: plus(300 - Double(n) * 600), note: "Private note \(n)")
}

@MainActor @Test func undoImportScrubsOnlyRemovedIDsAndDismissesOldDetail() async throws {
    let disk = UndoLibrary(), host = TrainingModel()
    let rows = (0..<129).map(importedRun)
    await disk.set(rows)
    disk.connect(host)
    await host.restore()
    #expect(host.canRefreshHistory)
    await host.openDetail(rows[1].id)
    #expect(host.isPresented && !host.canRefreshHistory)
    // The workout query may stop returning older IDs or changed rows. Absence isn't deletion.
    await disk.set([], removing: [rows[1].id, rows[128].id])
    #expect(await host.refreshHistory())
    #expect(!host.isPresented && host.canRefreshHistory && host.recentWorkoutCount == 127)
    #expect(await disk.read("training.legacy.1") == nil)
    let page = try #require(await disk.read("training.legacy.0"))
    let kept = try PropertyListDecoder().decode([TrainingRecord].self, from: page)
    #expect(kept == rows.prefix(128).filter { $0.id != rows[1].id })
    #expect(host.index.imported?[rows[1].id] == nil)
    #expect(try await host.record(rows[2].id) == rows[2])
    await #expect(throws: TrainingProblem.missing) { try await host.record(rows[1].id) }
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(host.recentWorkoutCount == 127 && host.index.imported?.count == 127)
    #expect(await disk.commits == 2)
}

@MainActor @Test func undoImportRetryOnLaunchAfterFailedReconciliation() async throws {
    let disk = UndoLibrary(), host = TrainingModel()
    let row = importedRun(0)
    await disk.set([row])
    disk.connect(host)
    await host.restore()
    let previous = await disk.files
    await disk.set([], removing: [row.id], fail: true)
    #expect(await host.refreshHistory() == false)
    #expect(await disk.files == previous)
    #expect(await disk.removed == [row.id])
    host.reset()
    await disk.set([], removing: [row.id])
    disk.connect(host)
    await host.restore()
    #expect(host.isReady && host.recentWorkoutCount == 0)
    #expect(await disk.read("training.legacy.0") == nil)
    #expect(await disk.removed.isEmpty)
    await disk.set([row])
    #expect(await host.refreshHistory())
    #expect(try await host.record(row.id) == row)
}

@MainActor @Test func undoImportLeavesNativeRecordsAndHistoricLiftReceipts() async throws {
    let disk = UndoLibrary(), host = TrainingModel()
    let v2ID = UUID(), imported = importedRun(1)
    let legacy = Data("""
        {"schemaVersion":2,"userExercises":[],"routines":[],"sessions":[{
        "id":"\(v2ID)","title":"Old lift","sets":[],"startedAt":"2025-06-03T09:00:00Z",
        "endedAt":"2025-06-03T10:00:00Z"}]}
        """.utf8)
    await disk.set([imported], legacy: legacy)
    disk.connect(host)
    await host.restore()
    let start = Date().addingTimeInterval(-100)
    await host.start(TrainingLaunch(gps: false), at: start)
    let nativeID = try #require(host.live?.id)
    host.send(.pause, sessionID: nativeID)
    await host.finish(title: "Native", note: "Manual entry", effort: nil)
    await disk.set([], removing: [nativeID, v2ID, imported.id], legacy: legacy)
    #expect(await host.refreshHistory())
    #expect(host.recentWorkoutCount == 2)
    #expect(try await host.record(nativeID).note == "Manual entry")
    #expect(try await host.record(v2ID).title == "Old lift")
}

@MainActor @Test func missedImportCallbackRecoversOnceWithConcurrentUndoAndNoRoutineScan() async throws {
    let disk = UndoLibrary(), host = TrainingModel()
    let prior = importedRun(3), kept = importedRun(2), added = importedRun(1)
    await disk.set([prior, kept])
    disk.connect(host)
    await host.restore()
    #expect(await disk.historyReads == 1)
    let pending = "training.import.pending.v1"
    let nonce = Data(UUID().uuidString.utf8)
    // A completed import and an undo both committed before Train refreshed.
    await disk.write(pending, nonce)
    await disk.set([added, kept], removing: [prior.id], fail: true)
    let before = await disk.files
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(!host.isReady)
    #expect(await disk.files == before)
    #expect(await disk.removed == [prior.id])
    await disk.set([added, kept], removing: [prior.id])
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(host.isReady && host.recentWorkoutCount == 2)
    #expect(try await host.record(added.id) == added)
    #expect(try await host.record(kept.id) == kept)
    #expect(host.index.imported?[prior.id] == nil)
    #expect(await disk.read(pending) == nil)
    #expect(await disk.removed.isEmpty)
    let reads = await disk.historyReads
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(host.isReady && host.recentWorkoutCount == 2)
    #expect(await disk.historyReads == reads)
    #expect(await disk.commits == 2)
}

@MainActor @Test func olderTimelineRepairsConsumedNonceOnceAfterFailedCommit() async throws {
    let disk = UndoLibrary(), host = TrainingModel()
    let known = importedRun(1), missing = importedRun(2)
    await disk.set([known])
    disk.connect(host)
    await host.restore()
    var prior = host.index
    prior.completeWorkoutScan = nil // Older build had no coverage field or pending import.
    host.reset()
    await disk.write(TrainingPersistence.indexKey, try PropertyListEncoder().encode(prior))
    await disk.set([known, missing], fail: true)
    let original = await disk.files
    disk.connect(host)
    await host.restore()
    #expect(!host.isReady)
    #expect(await disk.files == original)
    await disk.set([known, missing])
    await host.restore()
    #expect(host.recentWorkoutCount == 2)
    #expect(try await host.record(known.id) == known)
    #expect(try await host.record(missing.id) == missing)
    let reads = await disk.historyReads
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(host.index.completeWorkoutScan == true)
    #expect(await disk.historyReads == reads)
    #expect(await disk.commits == 2)
}

@MainActor @Test func scanRepairLeavesInterruptedFinishUnderNativeReceiptOwnership() async throws {
    let disk = Fixture(), host = TrainingModel()
    disk.connect(host)
    await host.restore()
    await host.start(TrainingLaunch(gps: false), at: noon)
    let id = try #require(host.live?.id)
    host.apply(.pause, id: id, at: plus(120))
    await disk.completeFailure(true)
    await host.finish(title: "Trail", note: "Original notes", effort: 4)
    let saved = try #require(await disk.delivered[id])
    var prior = host.index
    prior.completeWorkoutScan = nil
    host.reset()
    try await disk.put(TrainingPersistence.indexKey, PropertyListEncoder().encode(prior))
    await disk.completeFailure(false)
    host.configure(
        load: { await disk.read($0) }, save: { try await disk.put($0, $1) },
        publish: { _ in }, complete: { try await disk.complete($0) },
        legacyWorkouts: { [saved] })
    await host.restore()
    #expect(host.session?.ending == true)
    #expect(host.recentWorkoutCount == 0)
    await host.finish(title: "Retry", note: "", effort: nil)
    #expect(host.recentWorkoutCount == 1)
    #expect(host.index.imported?[id] == nil)
    #expect(try await host.record(id) == saved)
}
