import Foundation
import XCTest
@testable import NOOPMetrics

final class SleepReviewTests: XCTestCase {
    let anchor = Date(timeIntervalSince1970: 1_735_689_600)
    func minute(_ i: Int) -> Date { anchor.addingTimeInterval(Double(i * 60)) }

    func request(_ band: Range<Int>, motion: Bool, every step: Int = 10) -> DayInput {
        let span = band.lowerBound - 90..<band.upperBound + 60
        let rows = span.flatMap { i in
            let quiet = band.contains(i)
            return stride(from: 0, to: 60, by: step).map { t in
                MetricSample(at: minute(i).addingTimeInterval(Double(t)),
                             heartRate: quiet ? 55 + Double(abs(i) % 3) : 82,
                             motion: motion ? (quiet ? 0.01 : 0.22) : nil)
            }
        }
        return DayInput(day: anchor, timeZone: .gmt, asOf: minute(1440), profile: .init(), samples: rows)
    }
    func review(_ value: DayInput) -> SleepReview { MetricsEngine.sleepReview(value, optedIn: true) }

    func testOptInNoScoringOrAutomaticPromotion() throws {
        let input = request(-60..<420, motion: false, every: 30)
        let before = MetricsEngine.evaluate(input)
        XCTAssertNil(before.sleep)
        XCTAssertNil(before.recovery)
        let hidden = MetricsEngine.sleepReview(input, optedIn: false)
        XCTAssertEqual(hidden.issues, [.optInRequired])
        XCTAssertFalse(hidden.eligible)
        let result = review(input)
        XCTAssertTrue(result.eligible)
        let item = try XCTUnwrap(result.candidates.first)
        XCTAssertEqual(item.kind, .overnight)
        XCTAssertFalse(item.usesMotion)
        XCTAssertEqual(item.start, minute(-60))
        XCTAssertEqual(item.end, minute(420))
        XCTAssertEqual(item.coverage, 1)
        XCTAssertEqual(item.averageHR, 56)
        XCTAssertFalse(item.reasons.isEmpty)
        XCTAssertEqual(MetricsEngine.evaluate(input), before)
    }

    func testNapRequiresMotionAndBothTransitions() throws {
        let band = 780..<814
        XCTAssertFalse(review(request(band, motion: false)).eligible)
        var input = request(band, motion: true)
        let item = try XCTUnwrap(review(input).candidates.first)
        XCTAssertEqual(item.kind, .nap)
        XCTAssertTrue(item.usesMotion)
        input.asOf = minute(818)
        XCTAssertFalse(review(input).eligible)
        input.asOf = minute(819)
        XCTAssertTrue(review(input).eligible)
        input.samples.removeAll { $0.at < minute(780) }
        XCTAssertFalse(review(input).eligible)
    }

    func testExclusionsAndDayOwnership() {
        var input = request(-60..<420, motion: false)
        input.workouts = [.init(start: minute(-4), end: minute(4))]
        XCTAssertEqual(review(input).issues, [.overlap])
        input.workouts = []
        input.sleep = [.init(start: minute(600), end: minute(660), corrected: true)]
        XCTAssertEqual(review(input).issues, [.alreadyRecorded])
        input.sleep = []
        input.detectSleep = false
        XCTAssertFalse(review(input).eligible)
        input.detectSleep = true
        input.day = minute(1440)
        input.asOf = minute(2880)
        XCTAssertFalse(review(input).eligible)
        input = request(720..<745, motion: true)
        input.sleep = [.init(start: minute(738), end: minute(751), isNap: true)]
        XCTAssertFalse(review(input).eligible)
    }

    func testNoInferredGapOrMovementOverride() {
        var input = request(-60..<420, motion: false, every: 30)
        input.samples.append(.init(at: minute(120), motion: 0.9))
        XCTAssertFalse(review(input).eligible)
        input.samples.removeAll { $0.at >= minute(120) && $0.at < minute(121) }
        XCTAssertFalse(review(input).eligible)
        input = request(-60..<420, motion: false, every: 60)
        input.samples += input.samples
        XCTAssertEqual(review(input).issues, [.insufficientCoverage])
        XCTAssertFalse(review(request(750..<765, motion: true)).eligible)
        XCTAssertFalse(review(request(600..<870, motion: false)).eligible)
    }

    func testShuffledInputAndNoContrast() {
        var input = request(720..<760, motion: true)
        let original = review(input)
        input.samples.reverse()
        XCTAssertEqual(review(input), original)
        input.samples = input.samples.map { MetricSample(at: $0.at, heartRate: 57, motion: 0.01) }
        XCTAssertEqual(review(input).issues, [.noRestingBaseline])
    }

    func testDSTUsesElapsedDuration() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        for (month, day, span) in [(3, 9, 420), (11, 2, 540)] {
            let midnight = try XCTUnwrap(calendar.date(from: .init(year: 2025, month: month, day: day)))
            var input = request(-60..<span - 60, motion: false, every: 30)
            let delta = midnight.timeIntervalSince(anchor)
            input.day = midnight
            input.timeZone = zone
            input.asOf = midnight.addingTimeInterval(12 * 3600)
            input.samples = input.samples.map { MetricSample(at: $0.at.addingTimeInterval(delta), heartRate: $0.heartRate) }
            let item = try XCTUnwrap(review(input).candidates.first)
            XCTAssertEqual(calendar.component(.hour, from: item.end), 7)
            XCTAssertEqual(item.end.timeIntervalSince(item.start), Double(span * 60))
        }
    }
}
