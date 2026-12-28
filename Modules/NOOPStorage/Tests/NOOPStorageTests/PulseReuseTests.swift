import Foundation
import Testing
@testable import NOOPStorage

private func pulseBatches(_ count: Int, mixed: Bool) -> [SensorBatch] {
    (0..<count).map { i in
        let date = at(Double(i) + 0.125)
        var points: [SensorSample] = [
            .init(.worn, at: date, value: 1, transport: "realtime"),
            .init(.heartRate, at: date, value: 60.1 + Double(i % 96), transport: "realtime"),
            .init(.rr, at: date, value: 651, transport: "realtime")
        ]
        if mixed {
            switch i % 20 {
            case 1: points = [.init(.heartRate, at: at(Double(i-1)+0.875), value: 108, transport: "standard")]
            case 2: points = [.init(.worn, at: date, value: 0, transport: "realtime")]
            case 3: points = [.init(.heartRate, at: at(Double(i-1)+0.125), value: 74, transport: "realtime")]
            case 4: points = [.init(.optical, at: date, value: 145, transport: "raw")]
            case 5: points = [.init(.heartRate, at: at(Double(i-1)), value: 107, transport: "standard")]
            case 6: points = [.init(.heartRate, at: at(Double(i+2)), value: 115, transport: "historical")]
            case 9: points = [.init(.heartRate, at: at(Double(i-1)+0.125), value: 112, transport: "realtime")]
            case 10: points = [.init(.heartRate, at: date, value: 190, transport: "standard", suspect: true)]
            case 11: points.append(.init(.heartRate, at: date, value: 73, transport: "standard"))
            default: break
            }
        }
        return SensorBatch(id: "live.\(i)", samples: points)
    }
}

private extension HealthStore {
    func feed(_ batches: [SensorBatch], token: SourceToken, reuse: Bool) throws {
        for batch in batches {
            if !reuse { pulseStatements = (nil, nil) }
            try ingest(batch, for: token)
        }
    }
}

// NOOP_PULSE_BENCH=1 swift test -j 2 -c release --filter pulseIngestStatementParity
@Test func pulseIngestStatementParity() async throws {
    let benchmark = ProcessInfo.processInfo.environment["NOOP_PULSE_BENCH"] == "1"
    let seconds = benchmark ? 3600 : 120
    for mixed in [false, true] {
        let batches = pulseBatches(seconds, mixed: mixed)
        var baseline: [[SampleBucket]]?
        for reuse in benchmark ? [false, true, true, false, false, true, true, false] : [false, true] {
            let box = try Sandbox()
            defer { box.destroy() }
            let store = try HealthStore.openSelected(under: box.folder)
            let token = try await store.activate(Source(id: "strap", model: "WHOOP 5"))
            let begin = ContinuousClock.now
            let cpu = clock()
            try await store.feed(batches, token: token, reuse: reuse)
            if benchmark {
                let milliseconds = 1000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
                print("pulse mixed=\(mixed) reuse=\(reuse) cpu=\(milliseconds)ms elapsed=\(begin.duration(to: .now))")
            }
            var charts: [[SampleBucket]] = []
            for (a, b, width) in [(0, seconds, 60), (0, seconds, 300), (0, seconds-2, 180), (1, seconds-1, 62)] {
                charts.append(try await store.buckets(.heartRate, from: at(Double(a)), to: at(Double(b)),
                                                      interval: Double(width), source: token.id))
            }
            #expect(charts[0].count == seconds / 60)
            if let baseline { #expect(baseline == charts) } else { baseline = charts }
            await store.close()
        }
    }
}

@Test func pulseStatementsRebindLegacyOriginAndBounds() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO hrSample VALUES ('my-whoop',10,65,0), ('my-whoop',120,93,0);
        INSERT INTO ppgHrSample VALUES ('my-whoop',72,84,1);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    try await store.ingest(.init(id: "first", samples: [
        .init(.heartRate, at: at(10.125), value: 99, transport: "realtime")
    ]), for: token)
    let legacy = try await store.buckets(.heartRate, from: at(0), to: at(180), interval: 60, source: token.id)
    #expect(legacy.map(\.mean) == [65, 84, 93])
    try await store.ingest(.init(id: "second", samples: [
        .init(.heartRate, at: at(72.875), value: 76, transport: "realtime"),
        .init(.worn, at: at(120.25), value: 0, transport: "realtime")
    ]), for: token)
    let other = try await store.activate(Source(id: "other", model: "WHOOP 4"))
    try await store.ingest(.init(id: "third", samples: [
        .init(.heartRate, at: at(72), value: 116, transport: "historical")
    ]), for: other)
    let current = try await store.buckets(.heartRate, from: at(66), to: at(78), interval: 12, source: other.id)
    #expect(current.map(\.mean) == [116])
    let original = try await store.buckets(.heartRate, from: at(0), to: at(180), interval: 60, source: token.id)
    #expect(original.map(\.mean) == [65, 76])
    await store.close()
    let reopened = try HealthStore(url: box.db, legacyURL: box.legacy)
    let restored = try await reopened.buckets(.heartRate, from: at(0), to: at(180), interval: 60, source: token.id)
    #expect(restored == original)
    await reopened.close()
}

private extension HealthStore {
    var pulseStatementsEmpty: Bool { pulseStatements.put == nil && pulseStatements.scan == nil }

    func failNextPulseWrites(_ fail: Bool) throws {
        try db.exec(fail ? """
            CREATE TEMP TRIGGER rejectPulse BEFORE INSERT ON pulseMinute
            BEGIN SELECT RAISE(ABORT, 'synthetic pulse fault'); END
            """ : "DROP TRIGGER rejectPulse")
    }
}

@Test func pulseWriteFailureCanRetryAndCloseCleanly() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(Source(id: "strap", model: "WHOOP 5"))
    let batches = pulseBatches(2, mixed: false)
    try await store.ingest(batches[0], for: token)
    try await store.failNextPulseWrites(true)
    await #expect(throws: StorageError.self) { try await store.ingest(batches[1], for: token) }
    try await store.failNextPulseWrites(false)
    let receipt = try await store.ingest(batches[1], for: token)
    #expect(!receipt.replayed)
    let bins = try await store.buckets(.heartRate, from: at(0), to: at(60), interval: 60, source: token.id)
    #expect(bins.first?.count == 2)
    try await store.deleteSource(token)
    #expect(await store.pulseStatementsEmpty)
    _ = try await store.buckets(.heartRate, from: at(0), to: at(2), interval: 1, source: token.id)
    #expect(await !store.pulseStatementsEmpty)
    await store.close()
    #expect(await store.pulseStatementsEmpty)
}
