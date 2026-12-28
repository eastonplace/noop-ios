import XCTest
import NOOPLogic

final class TargetTests: XCTestCase {
    let clock = DayClock(TimeZone(identifier: "America/New_York")!)
    let day = "2026-12-27"
    var now: Date { clock.occurrence(755, on: clock.start(day)!)! }

    func point(_ strain: Double, goal: Double = 12, source: String = "strap", offset: Double = 0) -> TargetProgress? {
        TargetProgress(source: source, day: day, strain: strain, target: goal, computed: now.timeIntervalSince1970 + offset,
                       measured: now.addingTimeInterval(offset), now: now, clock: clock)
    }

    func testCrossingRequiresFreshProgressOnTheSameGoal() throws {
        XCTAssertFalse(Notice.essentials.contains(.reachedTarget))
        let finish = try XCTUnwrap(point(12))
        let previous = try XCTUnwrap(point(11.9, offset: -120))
        let restored = try PropertyListDecoder().decode(TargetProgress.self, from: PropertyListEncoder().encode(previous))
        XCTAssertTrue(finish.advances(restored))
        XCTAssertFalse(restored.advances(finish))
        for first in [nil, point(13, offset: -1), point(10), point(10, goal: 14, offset: -2), point(10, source: "b", offset: -1)] {
            XCTAssertNil(finish.crossing(after: first, units: .init()))
        }
        let event = try XCTUnwrap(finish.crossing(after: restored, units: .init(strain100: true)))
        XCTAssertEqual(event.observed, now)
        XCTAssertFalse(event.summary.contains("57"))
        XCTAssertTrue(event.details?.contains("57/100") == true)
        func result(_ receipts: [AlertReceipt] = [], delta: TimeInterval = 0, workout: Bool = false) -> AttentionPolicy.Verdict {
            AttentionPolicy.evaluate(event, preferences: .init(enabled: [.reachedTarget]), history: receipts, source: "strap",
                                     permission: true, awake: true, active: workout, now: now.addingTimeInterval(delta), clock: clock)
        }
        XCTAssertEqual(result(), .submit)
        XCTAssertEqual(result([.init(key: event.occurrence, sent: now, coaching: false)]), .alreadySent)
        XCTAssertEqual(result(delta: 900), .expired)
        XCTAssertEqual(result(workout: true), .training)
        let late = clock.occurrence(1320, on: now)!
        let night = AlertFact(.reachedTarget, occurrence: "check", observed: late, expires: late.addingTimeInterval(100),
                              source: "strap", destination: "noop://today", summary: "Reached")
        XCTAssertEqual(AttentionPolicy.evaluate(night, preferences: .init(enabled: [.reachedTarget]), history: [], source: "strap",
                                               permission: true, awake: true, active: false, now: late, clock: clock), .quiet)
    }

    func testDailyAndReachedTargetUseTheSameScaleOnlyInDetails() throws {
        let morning = MorningEvidence(source: "strap", day: day, wake: now, recovery: 82, sleep: 84,
                                      strainTarget: 12, scoreIsCurrent: true)
        let finish = try XCTUnwrap(point(12))
        let previous = try XCTUnwrap(point(11.9, offset: -120))
        for units in [DisplayUnits(), DisplayUnits(strain100: true)] {
            let goal = units.value(12, .strain, units: true)
            let reached = try XCTUnwrap(finish.crossing(after: previous, units: units))
            XCTAssertTrue(reached.details?.contains(goal) == true)
            for choices: Set<Notice> in [[.target], [.morning, .target]] {
                let fact = try XCTUnwrap(morning.facts(now: now, clock: clock, choices: choices, units: units).first)
                XCTAssertTrue(fact.details?.contains("Target strain " + goal) == true)
                XCTAssertFalse(fact.summary.contains(goal))
            }
            let summary = try XCTUnwrap(morning.facts(now: now, clock: clock, choices: [.morning], units: units).first)
            XCTAssertFalse(summary.details?.contains("Target strain") == true)
        }
    }

    func testInvalidOrOldSamplesCannotMarkProgress() {
        XCTAssertNil(point(12, source: ""))
        XCTAssertNil(point(.nan))
        XCTAssertNil(point(22))
        XCTAssertNil(point(12, goal: 0))
        XCTAssertNil(point(12, offset: -901))
        XCTAssertNil(point(12, offset: 3))
        for sample in [nil, now.addingTimeInterval(5), now.addingTimeInterval(-905)] {
            XCTAssertNil(TargetProgress(source: "x", day: day, strain: 10, target: 12,
                                        computed: now.timeIntervalSince1970, measured: sample, now: now, clock: clock))
        }
        XCTAssertNil(TargetProgress(source: "x", day: "2026-12-26", strain: 10, target: 12,
                                    computed: now.timeIntervalSince1970, measured: now, now: now, clock: clock))
    }
}
