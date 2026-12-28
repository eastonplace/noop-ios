import Foundation
import XCTest
@testable import NOOPMetrics

final class CivilLoadTests: XCTestCase {
    private let day = Date(timeIntervalSince1970: 1_735_689_600)
    private func date(_ offset: Int) -> Date { day.addingTimeInterval(Double(offset)) }
    private func pulse(_ span: Range<Int>, bpm: Double = 165) -> [MetricSample] {
        stride(from: span.lowerBound, to: span.upperBound, by: 10).map { MetricSample(at: date($0), heartRate: bpm) }
    }
    private func request(_ samples: [MetricSample]) -> DayInput {
        DayInput(day: day, timeZone: .gmt, asOf: date(86400), profile: .init(maximumHR: 190, restingHR: 60),
                 samples: samples, detectSleep: false)
    }

    func testEveningLoadIsNotReusedWhenSleepCrossesMidnight() throws {
        let base = pulse(0..<1800, bpm: 60)
        let previous = pulse(-3600..<0)
        var input = request(base + previous)
        input.sleep = [.init(start: date(-3600), end: date(6*3600), corrected: true)]
        let complete = MetricsEngine.evaluate(input)
        XCTAssertEqual(complete.modelID, "noop3.1-training.1")
        XCTAssertEqual(complete.sleep?.start, date(-3600))
        XCTAssertEqual(complete.coverageSeconds, 1790)
        XCTAssertEqual(complete.strain, MetricsEngine.evaluate(request(base)).strain)
        input.day = date(-86400)
        input.sleep = []
        XCTAssertEqual(MetricsEngine.evaluate(input).coverageSeconds, 3590)
    }

    func testLateOnsetRetainsTheEarlyWorkoutAndDoesNotBorrowPriorStrength() throws {
        var input = request(pulse(0..<1200, bpm: 110))
        input.asOf = date(1200)
        let before = try XCTUnwrap(MetricsEngine.evaluate(input).strain)
        input.workouts = [.init(start: date(20), end: date(1190), muscularLoad: 10)]
        let early = try XCTUnwrap(MetricsEngine.evaluate(input).strain)
        XCTAssertGreaterThan(early, before)
        input.asOf = date(36000)
        input.sleep = [.init(start: date(3600), end: date(8*3600), corrected: true)]
        input.sleepOnlyWorkouts = [.init(start: date(-500), end: date(5), muscularLoad: 32)]
        let after = MetricsEngine.evaluate(input)
        XCTAssertEqual(after.coverageSeconds, 1190)
        XCTAssertEqual(after.strain, early)
        XCTAssertEqual(after.sleep?.start, date(3600))
    }

    func testCrossingMidnightStrengthBelongsToOneDayEvenWithAnOpeningPause() throws {
        var input = request(pulse(85000..<86400, bpm: 100) + pulse(86400..<87800, bpm: 100))
        let base = try XCTUnwrap(MetricsEngine.evaluate(input).strain)
        input.workouts = [.init(start: date(85800), end: date(87000), muscularLoad: 10)]
        XCTAssertEqual(MetricsEngine.evaluate(input).strain, base)
        input.asOf = date(88000)
        let finished = try XCTUnwrap(MetricsEngine.evaluate(input).strain)
        XCTAssertGreaterThan(finished, base)
        input.workouts = [.init(start: date(86500), end: date(87000), muscularLoad: 10,
                                completedWorkoutStart: date(85800))]
        XCTAssertEqual(MetricsEngine.evaluate(input).strain, finished)
        input.day = date(86400)
        let wakeDay = MetricsEngine.evaluate(input)
        input.workouts = []
        XCTAssertEqual(wakeDay.strain, MetricsEngine.evaluate(input).strain)
    }

    func testSamePulseStreamUsesTheSelectedZoneAtEvaluation() throws {
        let instant = date(6 * 3600)
        for (zone, localDay) in [("America/New_York", 1), ("America/Los_Angeles", 31)] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
            var input = request(pulse(21600..<22800))
            input.day = instant
            input.timeZone = calendar.timeZone
            input.asOf = date(2 * 86400)
            let report = MetricsEngine.evaluate(input)
            XCTAssertEqual(calendar.component(.day, from: report.day), localDay)
            XCTAssertEqual(report.coverageSeconds, 1190)
            input.day = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: report.day))
            XCTAssertEqual(MetricsEngine.evaluate(input).coverageSeconds, 0)
        }
    }

    func testLocalMidnightAcrossDSTAndTravel() throws {
        for (name,month,d,hours) in [("America/New_York",3,8,23),("America/New_York",11,1,25),
                                    ("Asia/Kathmandu",3,8,24),("America/Los_Angeles",11,2,24)] {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = try XCTUnwrap(TimeZone(identifier: name))
            let start = try XCTUnwrap(cal.date(from: .init(year: 2026, month: month, day: d)))
            let end = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: start))
            XCTAssertEqual(end.timeIntervalSince(start), Double(hours * 3600))
            let samples = stride(from: -60, through: hours * 3600, by: 60).map { offset in
                MetricSample(at: start.addingTimeInterval(Double(offset)), heartRate: offset < 0 ? 180 : 75)
            }
            var input = request(samples)
            input.timeZone = cal.timeZone
            input.day = start
            input.asOf = end.addingTimeInterval(300)
            let result = MetricsEngine.evaluate(input)
            XCTAssertEqual(result.day, start)
            XCTAssertEqual(result.coverageSeconds, Double(hours * 3600 - 60))
            XCTAssertEqual(result.strain, 0)
        }
    }
}

extension CivilLoadTests {
    func testRecordedModerateSessionIsCountedOnceAndMatchesLive() throws {
        let rows = pulse(0..<1801, bpm: 121)
        var input = request(rows)
        let passive = try XCTUnwrap(MetricsEngine.evaluate(input).strain)
        var live = ActivityMeter(maximumHR: 190, restingHR: 60)
        for row in rows { live.append(at: row.at, bpm: 121, workout: true) }
        let period = DateInterval(start: date(0), end: date(1801))
        let activity = MetricsEngine.workout(samples: rows, periods: [period], profile: input.profile)
        input.workouts = Array(repeating: .init(start: period.start, end: period.end), count: 2)
        let day = try XCTUnwrap(MetricsEngine.evaluate(input).strain)
        XCTAssertEqual(day, try XCTUnwrap(activity.strain), accuracy: 1e-9)
        XCTAssertEqual(day, try XCTUnwrap(live.strain), accuracy: 1e-9)
        XCTAssertEqual(passive, 1.91, accuracy: 0.03)
        XCTAssertEqual(day, 3.08, accuracy: 0.03)
        for reserve in [0.2, 0.3, 0.8, 0.9, 1.0] {
            XCTAssertEqual(ActivityMeter.trainingDose(reserve), ActivityMeter.dose(reserve))
        }
    }
}
