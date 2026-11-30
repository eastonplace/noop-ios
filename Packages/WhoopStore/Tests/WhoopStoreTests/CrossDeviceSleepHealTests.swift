import XCTest
import GRDB
@testable import WhoopStore

final class CrossDeviceSleepHealTests: XCTestCase {
    private func session(_ start: Int, _ end: Int, edited: Bool = false) -> CachedSleepSession {
        CachedSleepSession(startTs: start, endTs: end, efficiency: nil, restingHr: nil,
                           avgHrv: nil, stagesJSON: nil, userEdited: edited)
    }
    private func rows(_ store: WhoopStore, _ id: String) async throws -> [CachedSleepSession] {
        try await store.sleepSessions(deviceId: id, from: 0, to: 1_000_000, limit: 100)
    }
    private func heal(_ store: WhoopStore, _ id: String, fresh: Set<Int> = [],
                      window: Range<Int> = 0..<1_000_000) async throws -> SleepAuxiliaryMutationResult {
        try await store.applySleepAuxiliaryMutations(deviceId: id, motionByStart: [:], sleepStateByStart: [:],
                                                     deduplicatingWakeWindow: window, freshStarts: fresh)
    }

    func testDeviceScopeIsUniqueAndExactWorkStaysWithItsSource() {
        XCTAssertEqual(SleepSessionDedup.healDeviceIds(computedId: "my-whoop-noop",
            registeredIds: ["oura", "my-whoop", "oura", "", "my-whoop-noop"]),
            ["my-whoop", "my-whoop-noop", "oura"])
        XCTAssertEqual(SleepSessionDedup.healDeviceIds(computedId: "my-whoop-noop",
            registeredIds: ["other-strap", "oura"], exactSourceId: "my-whoop"),
            ["my-whoop", "my-whoop-noop"])
    }

    func testEachDeviceKeepsItsOwnSurvivorAndFreshWitness() async throws {
        let store = try await WhoopStore.inMemory()
        let long = session(100_000, 136_000)
        let fresh = session(100_500, 129_300)
        for id in ["my-whoop-noop", "second-strap"] {
            _ = try await store.upsertSleepSessions([long, fresh], deviceId: id)
        }
        let computed = try await heal(store, "my-whoop-noop", fresh: [fresh.startTs])
        let raw = try await heal(store, "second-strap")
        XCTAssertEqual(computed.sessionsDeleted, 1)
        XCTAssertEqual(raw.sessionsDeleted, 1)
        let computedRows = try await rows(store, "my-whoop-noop")
        let rawRows = try await rows(store, "second-strap")
        XCTAssertEqual(computedRows.map(\.startTs), [fresh.startTs])
        XCTAssertEqual(rawRows.map(\.startTs), [long.startTs])
        let repeated = try await heal(store, "second-strap")
        XCTAssertEqual(repeated.totalChanged, 0)
    }

    func testAnEditAfterTheEarlierReadIsProtectedByTheTransaction() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await store.upsertSleepSessions([session(100_000, 128_800), session(100_500, 129_300)], deviceId: "d")
        let earlier = try await rows(store, "d")
        XCTAssertEqual(earlier.count, 2)
        try store.registryWriter.write { db in
            try db.execute(sql: "UPDATE sleepSession SET userEdited = 1 WHERE deviceId = 'd' AND startTs = 100000")
        }
        _ = try await heal(store, "d", fresh: [100_500])
        let kept = try await rows(store, "d")
        XCTAssertEqual(kept.map(\.startTs), [100_000])
        XCTAssertTrue(kept[0].userEdited)
    }

    func testMalformedRowsAndSessionsOutsideTheWakeWindowSurvive() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await store.upsertSleepSessions([
            session(100_000, 128_800), session(100_500, 129_300), session(300_000, 328_800),
        ], deviceId: "d")
        try store.registryWriter.write { db in
            try db.execute(sql: "INSERT INTO sleepSession(deviceId,startTs,endTs,userEdited) VALUES('d',110000,110001,1)")
        }
        let result = try await heal(store, "d", fresh: [100_500], window: 120_000..<200_000)
        XCTAssertEqual(result.sessionsDeleted, 1)
        let kept = try await rows(store, "d")
        XCTAssertEqual(kept.map(\.startTs).sorted(), [100_500, 110_000, 300_000])
        // Bring the quarantined row into the wake window: dedup must still never delete it.
        _ = try await heal(store, "d")
        let again = try await rows(store, "d")
        XCTAssertTrue(again.contains { $0.startTs == 110_000 })
    }

    func testAuxiliaryUpdatesAndHealRollBackTogetherOnFailure() async throws {
        let store = try await WhoopStore.inMemory()
        _ = try await store.upsertSleepSessions([session(100_000, 128_800), session(100_500, 129_300)], deviceId: "d")
        try store.registryWriter.write { db in
            try db.execute(sql: """
                CREATE TEMP TRIGGER rejectSleepHeal BEFORE DELETE ON sleepSession
                BEGIN SELECT RAISE(ABORT, 'injected sleep failure'); END
                """)
        }
        do {
            _ = try await store.applySleepAuxiliaryMutations(deviceId: "d", motionByStart: [100_500: [0.1, 0.2]],
                sleepStateByStart: [100_500: [1, 1]], deduplicatingWakeWindow: 0..<1_000_000,
                freshStarts: [100_500])
            XCTFail("the injected write failure must propagate")
        } catch { }
        let kept = try await rows(store, "d")
        XCTAssertEqual(kept.count, 2)
        try store.registryWriter.read { db in
            let row = try XCTUnwrap(Row.fetchOne(db, sql: "SELECT motionJSON,sleepStateJSON FROM sleepSession WHERE deviceId='d' AND startTs=100500"))
            let motion: String? = row["motionJSON"]
            let sleep: String? = row["sleepStateJSON"]
            XCTAssertNil(motion)
            XCTAssertNil(sleep)
        }
    }
}
