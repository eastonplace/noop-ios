import XCTest
@testable import NOOPLogic

final class CoreTests: XCTestCase {
    private let clock = DayClock(TimeZone(identifier: "America/New_York")!)
    private func instant(_ key: String = "2026-12-27", _ minute: Int = 600) -> Date {
        clock.occurrence(minute, on: clock.start(key)!)!
    }

    func testClockAcrossDSTAndStrictDateParsing() throws {
        XCTAssertNil(clock.start("2026-02-29"))
        XCTAssertNil(clock.start("2026-2-1"))
        let spring = try XCTUnwrap(clock.start("2026-03-08"))
        let fall = try XCTUnwrap(clock.start("2026-11-01"))
        XCTAssertEqual(clock.shifted(spring, by: 1).timeIntervalSince(spring), 23 * 3600)
        XCTAssertEqual(clock.shifted(fall, by: 1).timeIntervalSince(fall), 25 * 3600)
        let lost = try XCTUnwrap(clock.next(150, weekdays: [], after: spring))
        XCTAssertEqual(clock.minute(lost), 180)
        let repeated = try XCTUnwrap(clock.next(90, weekdays: [], after: fall))
        let next = try XCTUnwrap(clock.next(90, weekdays: [], after: repeated))
        XCTAssertEqual(clock.key(next), "2026-11-02")
    }

    func testQuietHoursAreHalfOpen() {
        let q = QuietHours()
        for n in [0, 479, 1260, 1439] { XCTAssertTrue(q.contains(n)) }
        for n in [480, 1259] { XCTAssertFalse(q.contains(n)) }
        XCTAssertFalse(QuietHours(start: 90, end: 120).contains(89))
        XCTAssertFalse(QuietHours(start: 90, end: 90).contains(90))
    }

    func testWakeQueueFollowsMissedEventsAndRejectsStaleReadbacks() throws {
        let a = WakeSchedule(minutes: 420)
        let b = WakeSchedule(minutes: 435)
        let list = [b, a, WakeSchedule(enabled: false, minutes: 412), WakeSchedule(minutes: -20)]
        let early = instant("2026-12-27", 410)
        let first = try XCTUnwrap(AlarmOccurrence.next(list, after: early, clock: clock))
        let second = try XCTUnwrap(AlarmOccurrence.next(list, after: early, consumed: first.date, clock: clock))
        XCTAssertEqual(first.id, a.id)
        XCTAssertEqual(second.id, b.id)
        XCTAssertEqual(AlarmOccurrence.next(list, after: first.date, clock: clock), second)
        var tracker = AlarmTracker()
        XCTAssertEqual(tracker.plan(first.date, connected: false, now: early), .none)
        XCTAssertEqual(tracker.plan(first.date, connected: true, now: early), .arm(first.date))
        XCTAssertNil(tracker.confirmed)
        XCTAssertEqual(tracker.plan(first.date, connected: true, now: early), .none)
        XCTAssertTrue(tracker.receive(first.date))
        XCTAssertEqual(tracker.plan(second.date, connected: true, now: first.date), .arm(second.date))
        XCTAssertFalse(tracker.receive(first.date))
        XCTAssertNil(tracker.confirmed)
        XCTAssertEqual(tracker.plan(nil, connected: false, now: first.date), .none)
        XCTAssertEqual(tracker.plan(nil, connected: true, now: first.date), .clear)
        XCTAssertTrue(tracker.receive(nil))
        tracker.resetConnection()
        XCTAssertFalse(tracker.cleared)
        XCTAssertEqual(tracker.plan(nil, connected: true, now: first.date), .none)
    }

    func testAlarmClearRequiresThisConnectionsRequestAndReadback() {
        let now = instant()
        var tracker = AlarmTracker()
        tracker.requireClear()
        XCTAssertFalse(tracker.receive(nil))
        XCTAssertFalse(tracker.cleared)
        XCTAssertEqual(tracker.plan(nil, connected: false, now: now), .none)
        XCTAssertTrue(tracker.awaitingClear)
        for attempt in 0..<3 {
            let sent = now.addingTimeInterval(Double(attempt * 16))
            XCTAssertEqual(tracker.plan(nil, connected: true, now: sent), .clear)
            XCTAssertFalse(tracker.receive(now.addingTimeInterval(3600)))
            XCTAssertFalse(tracker.cleared)
        }
        XCTAssertEqual(tracker.plan(nil, connected: true, now: now.addingTimeInterval(60)), .none)
        XCTAssertTrue(tracker.awaitingClear)
        tracker.resetConnection()
        XCTAssertFalse(tracker.receive(nil))
        XCTAssertEqual(tracker.plan(nil, connected: true, now: now), .clear)
        XCTAssertTrue(tracker.receive(nil))
        XCTAssertEqual(tracker.plan(nil, connected: true, now: now.addingTimeInterval(16)), .none)
        XCTAssertTrue(tracker.cleared)
        XCTAssertFalse(tracker.awaitingClear)
        let next = now.addingTimeInterval(3600)
        XCTAssertEqual(tracker.plan(next, connected: true, now: now), .arm(next))
        XCTAssertFalse(tracker.cleared)
        XCTAssertFalse(tracker.receive(nil))
    }

    func testAlarmAdaptiveModeDoesNotUseStaleOrFutureObservations() throws {
        let now = instant()
        let wake = try XCTUnwrap(AlarmOccurrence.next([.init(minutes: 620, mode: .sleepGoal)], after: now, clock: clock))
        for t in [now.addingTimeInterval(1), now.addingTimeInterval(-901), nil] {
            XCTAssertFalse(wake.canWakeEarlier(at: now, observed: t, minutesAsleep: 510, need: 480, lowerRecoveryBound: nil))
        }
        XCTAssertTrue(wake.canWakeEarlier(at: now, observed: now, minutesAsleep: 510, need: 480, lowerRecoveryBound: nil))
    }

    func testAlertsRequireFreshSameDayEvidenceAndPermission() throws {
        let now = instant()
        func morning(_ wake: Date, _ score: Double?, current: Bool = true) -> [AlertFact] {
            MorningEvidence(source: "a", day: clock.key(now), wake: wake, recovery: score, sleep: 91, strainTarget: 12,
                            scoreIsCurrent: current).facts(now: now, clock: clock, choices: Notice.essentials)
        }
        XCTAssertTrue(morning(now, 75, current: false).isEmpty)
        XCTAssertTrue(morning(now, nil).isEmpty)
        XCTAssertTrue(morning(now, .nan).isEmpty)
        XCTAssertTrue(morning(now.addingTimeInterval(-24_000), 75).isEmpty)
        XCTAssertTrue(morning(now.addingTimeInterval(2), 75).isEmpty)
        let items = morning(now, 75)
        XCTAssertEqual(items.count, 1)
        let item = try XCTUnwrap(items.first)
        XCTAssertTrue(item.details?.contains("12.0") == true)
        XCTAssertFalse(item.summary.contains("75"))
        func verdict(source: String = "a", awake: Bool = true, permission: Bool = true,
                     history: [AlertReceipt] = [], active: Bool = false) -> AttentionPolicy.Verdict {
            AttentionPolicy.evaluate(item, preferences: .init(enabled: Notice.essentials), history: history,
                                     source: source, permission: permission, awake: awake, active: active,
                                     now: now, clock: clock)
        }
        XCTAssertEqual(verdict(), .submit)
        XCTAssertEqual(verdict(source: "b"), .wrongSource)
        XCTAssertEqual(verdict(awake: false), .waitForWake)
        XCTAssertEqual(verdict(permission: false), .permission)
        XCTAssertEqual(verdict(history: [.init(key: item.occurrence, sent: now, coaching: true)]), .alreadySent)
        XCTAssertEqual(verdict(history: [.init(key: "other", sent: now, coaching: true)]), .limit)
        XCTAssertEqual(verdict(active: true), .training)
    }

    func testRouteScope() {
        let id = UUID()
        func parse(_ text: String) -> ExternalRoute? { URL(string: text).flatMap(ExternalRoute.init) }
        XCTAssertEqual(parse("noop://workout/\(id)"), .workout(id))
        XCTAssertEqual(parse("noop://journal/2026-10-27"), .journal("2026-10-27"))
        for text in ["noop://workout/start", "noop://workout/\(id)?pause=true", "noop://active/pause",
                     "noop://today/2026-11-31", "https://device", "noop://device/extra"] {
            XCTAssertNil(parse(text))
        }
    }

    func testSelectionUsesFullResolutionTiesAndGaps() {
        let now = instant()
        func point(_ n: Int, _ y: Double) -> SignalPoint { SignalPoint(now.addingTimeInterval(Double(n)), y) }
        let sample = SignalSeries([point(10, 1), point(5, 3), point(0, 2), point(10, 4), point(20, 0), point(12, .nan)])
        XCTAssertEqual(sample.points.count, 5)
        XCTAssertEqual(sample.nearest(to: now.addingTimeInterval(15))?.value, 1)
        XCTAssertEqual(sample.nearest(to: now.addingTimeInterval(10))?.value, 1)
        XCTAssertEqual(sample.nearest(to: now.addingTimeInterval(99))?.value, 0)
        XCTAssertEqual(sample.segments(columns: 1, gap: 9).count, 2)
        let data = (0..<10_000).map { point($0, $0 == 321 ? 190 : Double(60 + ($0 % 29))) }
        let rendered = SignalSeries(data).segments(columns: 100, gap: 5).flatMap { $0 }
        XCTAssertEqual(rendered.first, data.first)
        XCTAssertEqual(rendered.last, data.last)
        XCTAssertEqual(rendered.map(\.value).max(), 190)
        XCTAssertLessThanOrEqual(rendered.count, 204)
        XCTAssertTrue(zip(rendered, rendered.dropFirst()).allSatisfy { $0.at <= $1.at })
    }
}
