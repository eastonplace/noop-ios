import Foundation
import NOOPLogic
import Testing
@testable import NOOP

struct TodayHighlightTests {
    @Test func excludesTodayFromBaselineAndRespectsGapsAndResets() throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let day = try #require(clock.start("2026-03-09"))
        func date(_ offset: Int) -> Date { clock.shifted(day, by: offset) }
        let points = [-8, -7, -5, -4, -1, 0, 1].map { SignalPoint(date($0), $0 == 0 ? 84 : 60) }
        let series = [Measure.recovery: SignalSeries(points)]
        let value = try #require(TodayHighlight.pick(from: series, day: day, clock: clock, reset: nil))
        #expect(value.difference == 24 && value.average == 60 && value.count == 4)
        #expect(value.values == [60, nil, 60, 60, nil, nil, 60, 84])
        #expect(TodayHighlight.pick(from: series, day: day, clock: clock, reset: date(-6)) == nil)
        #expect(TodayHighlight.pick(from: series, day: date(-2), clock: clock, reset: nil) == nil)
    }

    @Test func quietDaysStayQuietAndShortNightsUseTime() throws {
        let clock = DayClock()
        let day = clock.start(of: Date())
        let recovery = SignalSeries((-7...0).map { SignalPoint(clock.shifted(day, by: $0), $0 < 0 ? 83 : 87) })
        let night = SignalSeries((-7...0).map { SignalPoint(clock.shifted(day, by: $0), $0 < 0 ? 420 : 377) })
        #expect(TodayHighlight.pick(from: [.recovery: recovery], day: day, clock: clock, reset: nil) == nil)
        let pick = try #require(TodayHighlight.pick(from: [.recovery: recovery, .sleepMinutes: night],
                                                    day: day, clock: clock, reset: nil))
        #expect(pick.metric == .sleepMinutes && pick.difference == -43)
    }
}
