import XCTest
@testable import StrandAnalytics

final class UpstreamScoringCorrectionsTests: XCTestCase {
    func testDeepPriorChangesWithoutChangingOtherStagePriors() {
        XCTAssertEqual(SleepStagerV2.baseLogPrior,
                       ["light": log(0.50), "deep": log(0.15), "rem": log(0.22), "awake": log(0.10)])
    }

    func testRawRecoveryCannotScoreWithoutTheRequiredHRVBaseline() {
        let optional = RecoveryScorer.DriverBaseline(mean: 55, spread: 5)
        for usable in [true, false] {
            XCTAssertNil(RecoveryScorer.recovery(
                hrv: 60, rhr: 55, resp: 14,
                hrvBaseline: nil, rhrBaseline: optional, respBaseline: optional,
                sleepPerf: 0.9, skinTempDev: 0.2, hrvBaselineUsable: usable))
        }
    }
}
