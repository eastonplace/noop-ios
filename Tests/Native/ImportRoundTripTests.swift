#if targetEnvironment(simulator)
import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOP

/// Exercise the same source-bound closures as Settings. Each test owns a fresh
/// library and preferences suite. No sample seeding, radio or background jobs.
@MainActor
struct ImportRoundTripTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    private let fixture = "import-\(UUID().uuidString)"

    private func cleanup() {
        let suite = "NOOP3.fixture.\(fixture)"
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func bind(_ session: SourceSession) async throws -> Hub {
        let hub = Hub(launch: Launch(testRoot: root, testFixture: fixture))
        hub.beginJob()
        defer { hub.finishJob() }
        try await hub.bind(session, connect: false)
        await hub.training.restore()
        try #require(hub.training.canRefreshHistory)
        return hub
    }

    @Test func liveDemandFollowsOnlyCurrentDayViewsAndActiveSessions() async throws {
        defer { cleanup() }
        let store = try HealthStore.openSelected(under: root)
        let owner = Source(id: "owner", model: "WHOOP 5.0", peripheralID: UUID())
        let session = try await SourceSession.activate(owner, in: store)
        let hub = try await bind(session)
        hub.beginJob()
        defer { hub.setForeground(false); hub.finishJob() }
        hub.setForeground(true)
        hub.panel = nil
        hub.preferences.value.live.heart = true
        #expect(hub.automaticHeartRate)
        #expect(hub.live.activityPolicy?.heart == false)
        #expect(!hub.needsLiveHeart)
        hub.panel = .measure(.heartRate)
        #expect(hub.needsLiveHeart)
        #expect(hub.live.activityPolicy?.heart == false)
        hub.setForeground(false)
        #expect(!hub.needsLiveHeart)
        hub.setForeground(true)
        hub.panel = .measure(.stress)
        #expect(hub.needsLiveHeart)
        hub.dashboard.select(hub.clock.shifted(.now, by: -1), source: nil, tiles: [])
        #expect(!hub.needsLiveHeart)
        hub.panel = .measure(.heartRate)
        #expect(!hub.needsLiveHeart)
        hub.panel = .breathe
        #expect(hub.needsLiveHeart)
        hub.panel = nil
        #expect(!hub.needsLiveHeart)
    }

    @Test func anUnboundHistoryCanBeReopenedWithoutPairingOrMerging() async throws {
        defer { cleanup() }
        let store = try HealthStore.openSelected(under: root)
        let old = Source(id: "owner", model: "WHOOP 4.0")
        let new = Source(id: "second", model: "WHOOP 5.0", peripheralID: UUID())
        let a = try await SourceSession.activate(old, in: store)
        try await a.set(Data([1]), in: "journal", for: "record")
        let stamp = Date().addingTimeInterval(-7 * 86_400)
        let point = SensorSample(.heartRate, at: stamp, value: 70, transport: "simulator")
        _ = try await store.ingest(SensorBatch(id: "before", samples: [point]), for: a.token)
        let b = try await SourceSession.activate(new, in: store)
        try await b.set(Data([2]), in: "journal", for: "record")
        let hub = try await bind(b)
        hub.beginJob()
        defer { hub.finishJob() }
        await hub.viewHistory(old, replacing: a.token)
        #expect(hub.source?.token == b.token)
        await hub.viewHistory(old, replacing: b.token)
        let current = try #require(hub.source)
        #expect(current.source == old && hub.canLinkHistory)
        #expect(hub.dashboard.day == hub.clock.start(of: stamp))
        #expect(hub.needsConnection && hub.health == nil && !hub.wrist.verified)
        #expect(try await current.data(in: "journal", for: "record") == Data([1]))
        await hub.viewHistory(new, replacing: current.token)
        let next = try #require(hub.source)
        #expect(next.source == new && hub.needsConnection)
        #expect(try await next.data(in: "journal", for: "record") == Data([2]))
        hub.dashboard.reset()
        hub.training.reset()
        await store.close()
    }

    private func lift() throws -> TrainingRecord {
        let start = Date(timeIntervalSince1970: 1_735_732_800)
        var record = TrainingRecord(
            id: UUID(), title: "Imported legs", sport: "Strength", start: start,
            end: start.addingTimeInterval(600), note: "Receipt note", isLift: true)
        let set = try #require(TrainingSet.imported(
            exercise: "Barbell full squat", kg: 65, reps: 8, rpe: 7, warmup: false,
            at: start.addingTimeInterval(180), note: "Set note"))
        record.sets = [set]
        return record
    }

    private func insert(_ record: TrainingRecord, in session: SourceSession) async throws -> ImportBatch {
        var history = ImportedHistory()
        history.workouts = [
            StoredWorkout(id: record.id, start: record.start, end: record.end, sport: record.sport,
                          origin: "import.hevy", duration: record.seconds, notes: record.note,
                          payload: try PropertyListEncoder().encode(record))
        ]
        let receipt = try await session.store.importHistory(
            history, origin: "hevy", fingerprint: "synthetic-lift", for: session.token)
        try #require(receipt.inserted == 1)
        let batches = try await session.store.reversibleImports(source: session.id)
        return try #require(batches.first { $0.id == "synthetic-lift" })
    }

    @Test func historyRequestsStayOffForSeparateLibraries() async throws {
        defer { cleanup() }
        // Storage tests exercise the actual cleanup refusal and protected WAL.
        // This test binds each real store location with no external radio.
        for isolated in [false, true] {
            let folder = isolated ? root.appending(path: "NOOP3-Isolated") : root
            let store = try HealthStore.openSelected(under: folder)
            let session = try await SourceSession.activate(
                Source(id: "A", model: "WHOOP 4.0", peripheralID: UUID()), in: store)
            let hub = try await bind(session)
            #expect(hub.preferences.isolated == isolated)
            #expect(hub.historyEnabled == !isolated)
            #expect(!hub.syncNow())
            #expect(hub.manualSync == nil)
            #expect(await !hub.backgroundHistory(for: session))
        }
    }

    @Test func undoPurgesReceiptAndSharedPageAcrossReopen() async throws {
        defer { cleanup() }
        let store = try HealthStore.openSelected(under: root)
        let session = try await SourceSession.activate(Source(id: "A", model: "WHOOP 4.0"), in: store)
        let hub = try await bind(session)
        let record = try lift()
        let batch = try await insert(record, in: session)
        let refreshed = await hub.training.refreshHistory()
        try #require(refreshed)
        let loaded = try await hub.training.record(record.id)
        #expect(loaded == record)
        let page = try await session.data(in: "training", for: "training.legacy.0")
        try #require(page != nil)

        let removed = try await store.undoImport(batch, for: session.token)
        #expect(removed == 1)
        let pending = try await store.removedImportWorkouts(for: session.token)
        #expect(pending == [record.id])
        let reconciled = await hub.training.refreshHistory()
        #expect(reconciled && hub.training.recentWorkoutCount == 0)
        let acknowledged = try await store.removedImportWorkouts(for: session.token)
        #expect(acknowledged.isEmpty)
        hub.training.reset()
        await store.close()

        let reopened = try HealthStore.openSelected(under: root)
        let current = try await SourceSession.current(in: reopened)
        let restored = try #require(current)
        let next = try await bind(restored)
        #expect(next.training.recentWorkoutCount == 0)
        let payload = try await restored.loadRecorded(record.id)
        let oldPage = try await restored.data(in: "training", for: "training.legacy.0")
        #expect(payload == nil && oldPage == nil)
        next.training.reset()
        await reopened.close()
    }

    @Test func interruptedUndoFollowsOriginalSourceAndProtectsSameIDOnAnotherStrap() async throws {
        defer { cleanup() }
        let store = try HealthStore.openSelected(under: root)
        let a = try await SourceSession.activate(Source(id: "A", model: "WHOOP 4.0"), in: store)
        let original = try lift()
        let first = try await insert(original, in: a)
        let hubA = try await bind(a)
        try #require(hubA.training.latestID == original.id)
        _ = try await store.undoImport(first, for: a.token)

        // Switch after the SQL deletion and before Train can acknowledge it.
        let b = try await SourceSession.activate(Source(id: "B", model: "WHOOP 5.0"), in: store)
        var other = original
        other.note = "Second strap only"
        _ = try await insert(other, in: b)
        let hubB = try await bind(b)
        let stale = await hubA.training.refreshHistory()
        #expect(!stale)
        let protected = try await hubB.training.record(other.id)
        #expect(protected == other)
        hubA.training.reset()
        hubB.training.reset()

        let returned = try await SourceSession.activate(a.source, in: store)
        let pending = try await store.removedImportWorkouts(for: returned.token)
        try #require(pending == [original.id])
        let restored = try await bind(returned)
        #expect(restored.training.recentWorkoutCount == 0)
        let cleared = try await store.removedImportWorkouts(for: returned.token)
        let oldPage = try await returned.data(in: "training", for: "training.legacy.0")
        #expect(cleared.isEmpty && oldPage == nil)
        restored.training.reset()

        let again = try await SourceSession.activate(b.source, in: store)
        let retained = try await bind(again)
        let loaded = try await retained.training.record(other.id)
        #expect(loaded == other)
        retained.training.reset()
        await store.close()
    }
}
#endif
