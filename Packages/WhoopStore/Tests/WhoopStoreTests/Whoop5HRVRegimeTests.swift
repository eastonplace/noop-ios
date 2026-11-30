import XCTest
import GRDB
import WhoopProtocol
@testable import WhoopStore

final class Whoop5HRVRegimeTests: XCTestCase {
    func testOnlyPlausibleUnflaggedVerifiedBeatsSetTheBoundary() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await store.insert(Streams(rr: [
            RRInterval(ts: 100, rrMs: 800, source: .legacy),
            RRInterval(ts: 110, rrMs: 800, source: .whoop5Realtime),
            RRInterval(ts: 120, rrMs: 20, source: .whoop5Historical),
            RRInterval(ts: 130, rrMs: 800, source: .whoop5Historical),
            RRInterval(ts: 140, rrMs: 800, source: .whoop5Standard),
            RRInterval(ts: 150, rrMs: 800, source: .whoop5Historical),
        ]), deviceId: "five")
        try store.registryWriter.write { db in
            try db.execute(sql: "UPDATE rrInterval SET tsSuspect = 1 WHERE deviceId = 'five' AND ts = 130")
        }
        let boundary = try await store.whoop5HRVRegimeStart(deviceId: "five")
        XCTAssertEqual(boundary, 140)
    }

    func testKnownWHOOP4CannotAcquireAWHOOP5BoundaryFromStrayTags() async throws {
        let store = try await WhoopStore.inMemory()
        let registry = DeviceRegistryStore(dbQueue: store.registryWriter)
        try registry.add(PairedDevice(id: "four", brand: "WHOOP", model: "WHOOP 4.0",
            sourceKind: .liveBLE, capabilities: [.hr, .hrv], status: .paired, addedAt: 1, lastSeenAt: 1))
        _ = try await store.insert(Streams(rr: [RRInterval(ts: 100, rrMs: 800, source: .whoop5Historical)]), deviceId: "four")
        let boundary = try await store.whoop5HRVRegimeStart(deviceId: "four")
        XCTAssertNil(boundary)
    }

    func testSourcesRemainIndependentAndLegacyOnlyDataHasNoBoundary() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await store.insert(Streams(rr: [RRInterval(ts: 100, rrMs: 800, source: .legacy)]), deviceId: "old")
        _ = try await store.insert(Streams(rr: [RRInterval(ts: 200, rrMs: 800, source: .whoop5Historical)]), deviceId: "new")
        let oldBoundary = try await store.whoop5HRVRegimeStart(deviceId: "old")
        let newBoundary = try await store.whoop5HRVRegimeStart(deviceId: "new")
        XCTAssertNil(oldBoundary)
        XCTAssertEqual(newBoundary, 200)
    }
}
