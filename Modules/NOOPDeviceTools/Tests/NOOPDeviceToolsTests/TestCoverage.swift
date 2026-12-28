import Foundation
import Testing
import NOOPPipeline
import NOOPStorage
@testable import NOOPDeviceTools

@Test func coverageCountsOnlyUniqueCompleteMinutesAndTrailingGaps() {
    let lane = SignalCoverage.Lane(minutes: 60, occupied: [-1, 0, 0, 4, 5, 60])
    #expect(lane.covered == 3)
    #expect(lane.bins.prefix(2) == [2, 1])
    #expect(lane.longestGap == 6..<60)
    let full = SignalCoverage.Lane(minutes: 1440, occupied: Array(0..<1440))
    #expect(full.bins == Array(repeating: 120, count: 12))
    #expect(full.longestGap.isEmpty)
}

@Test func coverageReadsOneSourceOfflineAndRejectsStaleSession() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try HealthStore(url: dir.appending(path: "coverage.sqlite"))
    let session = try await SourceSession.activate(.init(id: "A", model: "WHOOP 5"), in: store)
    let end = Date(timeIntervalSince1970: 1_800_000_000)
    let prior = end.addingTimeInterval(-1)
    try await store.ingest(.init(id: "one", samples: [
        .init(.heartRate, at: prior, value: 63, transport: "standard"),
        .init(.heartRate, at: prior, value: 62, transport: "historical"),
        .init(.rr, at: prior, value: 980, transport: "historical", suspect: true),
        .init(.rr, at: end, value: 983, transport: "standard"),
        .init(.gravity, at: end.addingTimeInterval(-3600), value: 1, secondary: 0, tertiary: 0, transport: "historical")
    ]), for: session.token)
    let a = try await SignalCoverage.read(.one, in: session, at: end.addingTimeInterval(59))
    #expect(a.start == end.addingTimeInterval(-3600))
    #expect(a.heart.covered == 1 && a.heart.bins.last == 1)
    #expect(a.intervals.covered == 0)
    #expect(a.gravity.bins.first == 1)
    let other = try await SourceSession.activate(.init(id: "B", model: "WHOOP 4"), in: store)
    let b = try await SignalCoverage.read(.one, in: other, at: end)
    #expect(b.heart.covered == 0 && b.gravity.covered == 0)
    await #expect(throws: (any Error).self) {
        try await SignalCoverage.read(.one, in: session, at: end)
    }
}
