import XCTest
@testable import StrandAnalytics
import WhoopProtocol

/// Compare every observable window field with the fork's pre-optimization implementation.
/// The upstream sweep is adapted to preserve this fork's half-open windows and overflow guards.
final class HrvWindowSweepOracleTests: XCTestCase {

    /// The bucketing exactly as it was before the sweep.
    private func naiveWindows(start: Int, end: Int, rr: [RRInterval],
                              stages: [StageSegment]) -> [SleepStager.HrvWindow] {
        let seg = rr.filter { $0.ts >= start && $0.ts <= end }
        guard !seg.isEmpty else { return [] }
        let windowS = 5 * 60
        var out: [SleepStager.HrvWindow] = []
        var t = start
        while t < end {
            let windowEnd = SleepTimestampMath.adding(windowS, to: t) ?? end
            let bucket = seg.filter { $0.ts >= t && $0.ts < windowEnd }.map { Double($0.rrMs) }
            let cleaned = HRVAnalyzer.cleanRRGapAware(bucket)
            let rmssd: Double? = (cleaned.nn.count >= HRVAnalyzer.minBeats)
                ? HRVAnalyzer.rmssdGapAware(cleaned.nn, cleaned.contiguous) : nil
            guard let center = SleepTimestampMath.adding(windowS / 2, to: t) else { return [] }
            let stage = stages.first { center >= $0.start && center < $0.end }?.stage ?? "?"
            out.append(SleepStager.HrvWindow(startTs: t, stage: stage,
                                             cleanBeats: cleaned.nn.count, rmssd: rmssd))
            guard let next = SleepTimestampMath.adding(windowS, to: t) else { break }
            t = next
        }
        return out
    }

    /// `HrvWindow` is not `Equatable`, so the comparison is explicit rather than a whole-array assert.
    /// Every field is checked, including `rmssd`: comparing only `cleanBeats` would pass while the number
    /// the wearer actually sees moved.
    private func assertSame(_ a: [SleepStager.HrvWindow], _ b: [SleepStager.HrvWindow],
                            _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, b.count, "\(label): window count", file: file, line: line)
        for (k, (x, y)) in zip(a, b).enumerated() {
            XCTAssertEqual(x.startTs, y.startTs, "\(label) w\(k) startTs", file: file, line: line)
            XCTAssertEqual(x.stage, y.stage, "\(label) w\(k) stage", file: file, line: line)
            XCTAssertEqual(x.cleanBeats, y.cleanBeats, "\(label) w\(k) cleanBeats", file: file, line: line)
            switch (x.rmssd, y.rmssd) {
            case (nil, nil): break
            // EXACT, not a tolerance. Both sides run the same HRVAnalyzer over the same bucket, so identical
            // bucketing must give bit-identical doubles. A tolerance here would quietly accept a real
            // difference in the number that reaches the daily row.
            case let (l?, r?): XCTAssertEqual(l, r, "\(label) w\(k) rmssd", file: file, line: line)
            default: XCTFail("\(label) w\(k) rmssd nil-ness differs", file: file, line: line)
            }
        }
    }

    private struct SplitMix {
        var state: UInt64
        init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
        mutating func next() -> UInt64 {
            state = state &+ 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    func testEndpointAndZeroLengthMatchExistingContract() {
        let start = 1_790_000_000
        let rr = (0...600).map { RRInterval(ts: start + $0, rrMs: 800 + $0 % 17) }
        for duration in [0, 1, 299, 300, 301, 599, 600] {
            assertSame(naiveWindows(start: start, end: start + duration, rr: rr, stages: []),
                       SleepStager.sessionHrvWindows(start: start, end: start + duration, rr: rr, stages: []),
                       "duration \\(duration)")
        }
    }

    func testTheSweepProducesTheSameWindowsAsTheRescanAcrossEveryNightShape() {
        let start = 1_790_000_000
        var cases = 0
        for seed in [1, 2, 3, 5, 8, 13, 21, 34, 55, 89] as [UInt64] {
            var g = SplitMix(seed: seed)
            for durMin in [1, 4, 5, 6, 59, 60, 300, 480] {
                let end = start + durMin * 60
                var shapes: [(String, [RRInterval])] = []

                var dense: [RRInterval] = []
                var ts = start
                while ts <= end { dense.append(RRInterval(ts: ts, rrMs: 700 + Int(g.next() % 400))); ts += 1 }
                shapes.append(("dense", dense))

                var sparse: [RRInterval] = []
                ts = start
                while ts <= end { sparse.append(RRInterval(ts: ts, rrMs: 800)); ts += Int(g.next() % 900) + 1 }
                shapes.append(("sparse", sparse))

                var dup: [RRInterval] = []
                ts = start
                while ts <= end { for _ in 0..<3 { dup.append(RRInterval(ts: ts, rrMs: 750)) }; ts += 7 }
                shapes.append(("duplicate timestamps", dup))

                shapes.append(("all in the final window",
                               (max(start, end - 120)...end).map { RRInterval(ts: $0, rrMs: 900) }))
                shapes.append(("one beat on a boundary", [RRInterval(ts: start + 300, rrMs: 800)]))
                shapes.append(("empty", []))

                for (label, rr) in shapes {
                    cases += 1
                    assertSame(naiveWindows(start: start, end: end, rr: rr, stages: [StageSegment(start: start, end: start + 600, stage: "deep")]),
                               SleepStager.sessionHrvWindows(start: start, end: end, rr: rr, stages: [StageSegment(start: start, end: start + 600, stage: "deep")]),
                               "\(label), \(durMin)min, seed \(seed)")
                }
            }
        }
        XCTAssertEqual(cases, 480, "the spread must actually have run")
    }
}
