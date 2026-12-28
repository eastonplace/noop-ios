import Foundation
import Testing
@testable import NOOPMetrics

struct TrainingLoadSeriesTests {
    private let anchor = Date(timeIntervalSince1970: 1_774_000_000)
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .gmt
        return calendar
    }
    private func day(_ offset: Int) -> Date {
        calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: anchor) ?? anchor)
    }
    private func values(_ count: Int, excluding gaps: Set<Int> = []) -> [Date: Double] {
        var result: [Date: Double] = [:]
        for index in 0..<count where !gaps.contains(index) { result[day(-index)] = 9 }
        return result
    }

    @Test func civilDatesSurviveDSTAndCurrentPointMatchesDailyScoring() throws {
        var scores = values(84, excluding: [4, 5])
        scores[day(1)] = 21
        scores[day(0)] = 0
        let series = TrainingLoadSeries(through: anchor, calendar: calendar, strains: scores)
        #expect(series.days.map(\.date) == (-41...0).map(day))
        #expect(series.days.first?.load?.measuredDays == 43)
        #expect(series.current.strain == 0)
        #expect(series.measuredDays == 41)
        #expect(series.state == .building)
        #expect(series.days[36].strain == nil && series.days[36].load == nil)
        let input = DayInput(day: anchor, timeZone: calendar.timeZone, asOf: anchor, profile: .init(), samples: [],
                             history: (-42 ... -1).map { DayHistory(day: day($0), strain: scores[day($0)]) })
        let model = History(input, bounds: DayBounds(input)).load(through: 0)
        #expect(series.current.load == model)
        let load = try #require(model)
        #expect(abs(load.acute - 9 * exp(-1.0 / 7) * (1 - exp(-3.0 / 7) + exp(-5.0 / 7))) < 1e-10)
        #expect(try #require(series.acuteChange) < 0)
        #expect(try #require(series.chronicChange) < 0)
        let projection = try #require(series.projection(strain: 17))
        #expect(abs(projection.acute - (17 + (load.acute - 17) * exp(-1.0 / 7))) < 1e-10)
        #expect(abs(projection.chronic - (17 + (load.chronic - 17) * exp(-1.0 / 42))) < 1e-10)
        #expect(series.projection(strain: .nan) == nil)
        #expect(series.projection(strain: 22) == nil)
    }

    @Test func gapsDoNotShiftWeeksOrImputeLatestReading() {
        func series(_ days: Int, missing: Set<Int> = []) -> TrainingLoadSeries {
            TrainingLoadSeries(through: anchor, calendar: calendar, strains: values(days, excluding: missing))
        }
        #expect(series(0).state == .noData)
        #expect(series(13).state == .insufficient)
        #expect(series(14).state == .building)
        #expect(series(42).state == .established)
        let interrupted = series(42, missing: [4, 5, 6])
        #expect(interrupted.state == .gap && interrupted.measuredDays == 4)
        #expect(interrupted.current.load == nil)
        #expect(interrupted.projection(strain: 0) == nil)
        let missing = series(42, missing: [0])
        #expect(missing.state == .missingDay && missing.current.load == nil)
        #expect(missing.days[40].load != nil)
        let week = series(42, missing: [7])
        #expect(week.current.load != nil && week.acuteChange == nil && week.chronicChange == nil)
    }

    @Test func storedValuesAreAuthoritativeOnlyWhenObservedAndValid() throws {
        let stored = TrainingLoad(acute: 12.96, chronic: 10, measuredDays: 42)
        let bad = TrainingLoad(acute: 99, chronic: 3, measuredDays: 1)
        var scores = values(30)
        scores[day(-2)] = -.infinity
        let result = TrainingLoadSeries(through: anchor, calendar: calendar, strains: scores,
                                        saved: [day(0): stored, day(-1): bad, day(-2): stored])
        #expect(result.current.load == stored && result.current.isSaved)
        #expect(result.days[40].load != bad && !result.days[40].isSaved)
        #expect(result.days[39].load == nil && result.days[39].strain == nil)
        #expect(stored.tendency == .spiking)
        #expect(TrainingLoad(acute: 0, chronic: 0, measuredDays: 15).ratio == nil)
        #expect(TrainingLoad(acute: 7, chronic: 10, measuredDays: 15).tendency == .easing)
        #expect(TrainingLoad(acute: 8, chronic: 10, measuredDays: 15).tendency == .holding)
        #expect(TrainingLoad(acute: 10, chronic: 10, measuredDays: 15).tendency == .building)
    }
}
