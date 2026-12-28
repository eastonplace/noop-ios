import Foundation
import Testing
@testable import NOOPStorage

private let strap = Source(id: "strap", model: "WHOOP 5")
private let other = Source(id: "other", model: "WHOOP 4")

private extension HealthStore {
    func fillLive(_ count: Int) throws {
        // Synthetic one-batch-per-second receipts with non-time-ordered digest IDs.
        try db.exec("""
            WITH RECURSIVE pulses(n) AS (
                VALUES (1) UNION ALL SELECT n+1 FROM pulses WHERE n<\(count)
            )
            INSERT INTO receipt(source,id,digest,firstTs,lastTs,scanned)
            SELECT 'strap','live.01234567-8910-1112-1314-151617181920.'||hex(randomblob(32)),
                   randomblob(32),n,n,1 FROM pulses
            """)
    }

    func receiptCount() throws -> Int {
        Int(try db.scalar("SELECT count(*) FROM receipt") ?? "") ?? -1
    }
}

@Test func cleanupOnlyExpiresAnalyzedLiveOrBatteryReceipts() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let previous = try await store.activate(other)
    func packet(_ id: String, _ time: Double = 10, raw: Data? = nil, cursor: Data? = nil) -> SensorBatch {
        SensorBatch(id: id, samples: [.init(.heartRate, at: at(time), value: 81, transport: "standard")],
                    raw: raw, cursor: cursor)
    }
    let peer = try await store.ingest(packet("live.peer"), for: previous)
    try await store.markAnalyzed([peer], for: previous)
    let token = try await store.activate(strap)
    let protected = [packet("live.raw", raw: Data([9])), packet("live.cursor", cursor: Data([7])),
                     packet("history.strap.digest"), packet("history.extra.strap.digest"),
                     packet("external"), packet("live.boundary", 100), packet("live.future", 200)]
    for item in protected + [packet("live.old"), packet("battery.10.0")] {
        let row = try await store.ingest(item, for: token)
        try await store.markAnalyzed([row], for: token)
    }
    let pending = try await store.ingest(packet("live.pending"), for: token)
    let queued = try await store.pendingReceipts(source: token.id)
    let samples = try await store.latestSamples(.heartRate, source: token.id, limit: 12)
    #expect(queued.map(\.sequence) == [pending.sequence])
    #expect(samples.count == 3)
    let cleaner = LiveReceiptCleanup()
    await #expect(throws: StorageError.staleSource) {
        try await cleaner.run(on: store, before: at(100), for: previous)
    }
    #expect(try await cleaner.run(on: store, before: at(100), for: token) == 2)
    #expect(try await store.pendingReceipts(source: token.id) == queued)
    #expect(try await store.latestCursor(source: token.id) == Data([7]))
    #expect(try await store.rawBatch(id: "live.raw", source: token.id) == Data([9]))
    #expect(try await store.latestSamples(.heartRate, source: token.id, limit: 12) == samples)
    for item in protected {
        #expect(try await store.ingest(item, for: token).replayed)
    }
    try await store.markAnalyzed([pending], for: token)
    #expect(try await cleaner.run(on: store, before: at(100), for: token) == 1)
    let rebound = try await store.activate(other)
    #expect(try await store.ingest(packet("live.peer"), for: rebound).replayed)
    await store.close()
}

@Test func cleanupResumesWithinSnapshotThenRevisitsDeferredRows() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(strap)
    let cleaner = LiveReceiptCleanup()
    try await store.fillLive(6_000)
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try await cleaner.run(on: store, before: at(10_000), for: token)
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    #expect(try await store.receiptCount() == 6_000)
    #expect(try await cleaner.sweep(on: store, before: at(10_000), for: token, slices: 1) == 512)
    try await store.fillLive(200)
    // Advance exactly the remaining 11 slices, independent of host speed.
    var removed = 0
    for _ in 0..<11 {
        removed += try await cleaner.sweep(on: store, before: at(10_000), for: token, slices: 1)
    }
    #expect(removed == 5_488)
    #expect(try await store.receiptCount() == 200)
    #expect(try await cleaner.run(on: store, before: at(10_000), for: token) == 200)
    try await store.fillLive(900)
    #expect(try await cleaner.sweep(on: store, before: at(10_000), for: token, slices: 1) == 512)
    await store.close()
    let reopened = try HealthStore(url: box.db)
    try await reopened.fillLive(100)
    #expect(try await cleaner.run(on: reopened, before: at(10_000), for: token) == 488)
    try await reopened.fillLive(900)
    #expect(try await cleaner.sweep(on: reopened, before: at(10_000), for: token, slices: 1) == 512)
    _ = try await reopened.activate(other)
    let next = try await reopened.activate(strap)
    try await reopened.fillLive(100)
    #expect(try await cleaner.run(on: reopened, before: at(10_000), for: next) == 488)
    await reopened.close()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["NOOP_RECEIPT_BENCH"] == "1"))
func liveReceiptMaintenanceTiming() async throws {
    let seed = try Sandbox()
    defer { seed.destroy() }
    let source = try HealthStore(url: seed.db)
    let token = try await source.activate(strap)
    try await source.fillLive(3 * 86_400)
    await source.close()
    for sliced in [false, true] {
        let box = try Sandbox()
        defer { box.destroy() }
        try FileManager.default.createDirectory(at: box.db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: seed.db, to: box.db)
        let store = try HealthStore(url: box.db)
        let cleaner = LiveReceiptCleanup()
        let cutoff = at(86_401)
        let start = ContinuousClock.now
        var count = 0, pauses = [Duration]()
        while count < 86_400 {
            let begin = ContinuousClock.now
            let rows = try await sliced
                ? cleaner.sweep(on: store, before: cutoff, for: token, slices: 1)
                : store.pruneLiveReceipts(before: cutoff, for: token, limit: 5_000)
            pauses.append(begin.duration(to: .now))
            try #require(rows > 0)
            count += rows
        }
        let elapsed = start.duration(to: .now)
        // Finish the new sweep's still-retained tail before comparing no-op runs.
        if sliced { _ = try await cleaner.run(on: store, before: cutoff, for: token) }
        let begin = ContinuousClock.now
        let rows = try await sliced
            ? cleaner.run(on: store, before: cutoff, for: token)
            : store.pruneLiveReceipts(before: cutoff, for: token, limit: 5_000)
        let retained = begin.duration(to: .now)
        #expect(rows == 0)
        #expect(try await store.receiptCount() == 172_800)
        let ordered = pauses.sorted()
        print("sliced=\(sliced) removed=\(count) elapsed=\(elapsed) median=\(ordered[ordered.count / 2]) max=\(ordered.last!) retained=\(retained)")
        await store.close()
    }
}
