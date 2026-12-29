import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

struct TrendReviewTests {
    @Test func changesMatchDisplayedAveragesInEveryUnit() {
        let hrv = TrendAmount(field: .hrv, units: DisplayUnits())
        #expect(hrv.change(from: 63.71, to: 64.34) == "+0.6 ms")
        #expect(hrv.change(from: 64.01, to: 64.04) == "Steady")
        #expect(TrendAmount(field: .sleepMinutes, units: DisplayUnits()).change(from: 301.49, to: 301.62) == "+1m")
        #expect(TrendAmount(field: .strain, units: DisplayUnits(strain100: true)).change(from: 8.4, to: 10.5) == "+10.0")
    }

    @Test func comparesEqualCivilPeriodsAcrossDSTAndKeepsGaps() throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = try #require(clock.start("2026-03-10"))
        let rows = (-15...1).filter { $0 != -2 && $0 != -14 }.map { i in
            DaySummary(day: clock.key(clock.shifted(end, by: i)), model: "test",
                       recovery: i > 0 || i < -13 ? 100 : i < -6 ? 55 : 65)
        }
        let primary = SourceSession.series(.recovery, days: rows, clock: clock)
        let review = TrendReview(field: .recovery, end: end, count: 7, clock: clock, primary: primary, rows: rows)
        let change = try #require(review.changes.first)
        #expect(clock.key(review.current.lowerBound) == "2026-03-04")
        #expect(clock.key(review.previous.lowerBound) == "2026-02-25")
        #expect(change.difference == 10 && change.now.points.count == 6 && change.before.points.count == 7)
        #expect(review.minimum == 4 && review.patterns.isEmpty)
        let reset = TrendReview(field: .recovery, end: end, count: 7, clock: clock, primary: primary,
                                rows: rows, reset: clock.shifted(end, by: -9))
        #expect(reset.previousCount == 3 && reset.changes.isEmpty)
    }

    @Test func onlyConsecutivePairsCountAndOneSidedSplitsStayHidden() throws {
        let clock = DayClock(.gmt)
        let end = try #require(clock.start("2026-12-28"))
        var rows: [DaySummary] = []
        for offset in -29...0 where offset != -15 {
            var row = DaySummary(day: clock.key(clock.shifted(end, by: offset)), model: "test",
                                 recovery: offset != 0 && offset.isMultiple(of: 2) ? 81 : 54,
                                 strain: offset == -1 ? 44 : (offset.isMultiple(of: 2) ? 62 : 22))
            row.totalSleepMin = offset == -11 ? 330 : 460
            rows.append(row)
        }
        let review = TrendReview(field: .recovery, end: end, count: 30, clock: clock,
                                 primary: SourceSession.series(.recovery, days: rows, clock: clock), rows: rows)
        #expect(review.changes.isEmpty)
        #expect(review.patterns.map(\.id) == [.strain])
        let group = try #require(review.patterns.first?.split)
        #expect(group.belowCount + group.upperCount == 27)
        #expect(group.belowMean == 81 && group.upperMean == 54)
    }

    @Test func calendarCoversEveryDayOnceEvenAcrossFallBack() throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = try #require(clock.start("2026-12-28"))
        for count in [7, 30, 90, 180, 365] {
            let first = clock.shifted(end, by: 1 - count)
            var seen: [String] = []
            for page in 0...12 {
                let slice = CalendarSlice(from: first, through: end, page: page, clock: clock)
                var day = slice.end
                while day >= slice.start {
                    seen.append(clock.key(day))
                    day = clock.shifted(day, by: -1)
                }
                if !slice.earlier { break }
            }
            #expect(seen == (0..<count).map { clock.key(clock.shifted(end, by: -$0)) })
        }
    }
}
