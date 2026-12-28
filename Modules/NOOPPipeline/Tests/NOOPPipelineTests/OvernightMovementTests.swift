import Foundation
import NOOPLogic
import NOOPStorage
import Testing
@testable import NOOPPipeline

private extension Context {
    func stamp(_ seconds: Int) -> Date { instant.addingTimeInterval(Double(seconds)) }
    func movement(_ seconds: Int) async throws -> OvernightMovement? {
        try await client.overnightMovement(from: instant, to: stamp(seconds))
    }
    func motion(_ seconds: Int, _ value: Double, _ tag: String = "standard", suspect: Bool = false) -> SensorSample {
        SensorSample(.motion, at: stamp(seconds), value: value, transport: tag, suspect: suspect)
    }
    func gravity(_ seconds: Int, _ value: Double) -> SensorSample {
        SensorSample(.gravity, at: stamp(seconds), value: value, secondary: 0, tertiary: 1, transport: "historical")
    }
}

struct OvernightMovementTests {
    @Test func storedHalfMinuteEpochsRetainMissingSlotsAndClipLastBin() async throws {
        let c = try await Context()
        var row = StoredSleep(start: c.instant, end: c.stamp(93), origin: "noop3")
        row.motionJSON = "[0.5,0,2,1]"
        try await c.store.save(row, for: c.client.token)
        let before = try await c.store.editRevision(source: c.client.id)
        let trace = try #require(try await c.movement(93))
        #expect(trace.relative == [0.25,nil,1,0.5])
        #expect(trace.observed == 3)
        #expect(trace.peak == c.stamp(60))
        #expect(trace.end == c.stamp(93))
        #expect(try await c.movement(92) == nil)
        #expect(try await c.store.editRevision(source: c.client.id) == before)
        #expect(try await c.store.sleep(from: c.instant, to: c.stamp(93), source: c.client.id) == [row])
        try await c.finish()
    }

    @Test func invalidOrRetimeAmbiguousSeriesStayAbsent() async throws {
        let c = try await Context()
        var row = StoredSleep(start: c.instant, end: c.stamp(90), origin: "noop3")
        for json in ["", "[1,2]", "[0,0,0]", "[0,1,0]", "[1,-2,3]", "[1,null,3]", "[1,2,1e9999]"] {
            row.motionJSON = json
            #expect(OvernightMovement.persisted(row) == nil)
        }
        row.motionJSON = "[1,2,3]"
        row.adjustedStart = c.stamp(5)
        #expect(OvernightMovement.persisted(row) == nil)
        row.adjustedStart = nil
        row.userEdited = true
        #expect(OvernightMovement.persisted(row) == nil)
        row.userEdited = false
        row.origin = "import.whoop"
        try await c.store.save(row, for: c.client.token)
        #expect(try await c.movement(90) == nil)
        try await c.finish()
    }

    @Test func onlyVerifiedOnWristSecondsQualify() async throws {
        let c = try await Context()
        var rows = [c.motion(0, 0.5), c.motion(1, 0.5), c.motion(30, 1),
                    c.motion(31, 1, "standard", suspect: true), c.motion(32, -1), c.motion(33, 9)]
        for tag in ["other", "simulator", "healthKit", "legacy", "whoop4_historical"] {
            rows.append(c.motion(34, 1, tag))
        }
        rows += [.init(.worn, at: c.stamp(52), value: 0, transport: "event"),
                 c.motion(60, 1), c.motion(61, 1),
                 .init(.worn, at: c.stamp(88), value: 1, transport: "event"),
                 c.motion(90, 0.25, "whoop5_historical"), c.motion(91, 0.25),
                 c.motion(120, 6), c.motion(121, 7)]
        try await c.put(rows)
        let before = try await c.store.pendingReceipts(source: c.client.id)
        #expect(try await c.movement(120)?.relative == [1,nil,nil,0.5])
        #expect(try await c.store.pendingReceipts(source: c.client.id) == before)
        let other = try await SourceSession.activate(Source(id: "unverified", model: "WHOOP"), in: c.store)
        try await c.store.ingest(.init(id: "other", samples: rows), for: other.token)
        #expect(try await other.overnightMovement(from: c.instant, to: c.stamp(120)) == nil)
        await #expect(throws: StorageError.staleSource) { try await c.movement(120) }
        try await c.finish()
    }

    @Test func gravityContinuityAcrossPagesButNeverThroughDropout() async throws {
        let c = try await Context()
        try await c.put([c.gravity(0, 0), c.gravity(1, 0.125), c.gravity(2, 0),
                         c.gravity(40, 0.5), c.gravity(41, 0), c.gravity(42, 4),
                         c.gravity(7199, 0), c.gravity(7200, 0.25), c.gravity(7201, 0),
                         c.motion(7202, 7)])
        let trace = try #require(try await c.movement(7230))
        #expect(trace.observed == 2)
        #expect(trace.relative[0] == 0.5)
        #expect(trace.relative[1] == nil)
        #expect(trace.relative[240] == 1)
        #expect(trace.peak == c.stamp(7200))
        try await c.finish()
    }

    @Test func repeatedWallHoursStayAnHourApart() throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let start = try #require(clock.start("2026-11-01"))
        var values = [Double?](repeating: nil, count: 360)
        values[120] = 1
        values[240] = 3
        let trace = try #require(OvernightMovement(start: start, end: start.addingTimeInterval(10800), readings: values))
        #expect(trace.peak == start.addingTimeInterval(7200))
        #expect(clock.minute(trace.peak) == clock.minute(start.addingTimeInterval(3600)))
        #expect(trace.relative[120] == 1.0 / 3)
        #expect(trace.relative[240] == 1)
    }
}
