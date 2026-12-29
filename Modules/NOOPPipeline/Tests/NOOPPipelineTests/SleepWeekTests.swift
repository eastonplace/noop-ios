import Foundation
import NOOPLogic
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct SleepWeekTests {
    @Test func localTimesSurviveClockChangesAndGaps() throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let date = try #require(clock.start("2026-03-08"))
        var rows: [DaySummary] = []
        var nights: [StoredSleep] = []
        for offset in -6...0 where offset != -4 {
            let day = clock.shifted(date, by: offset)
            let bed = try #require(clock.occurrence(1410, on: clock.shifted(day, by: -1)))
            let wake = try #require(clock.occurrence(450, on: day))
            nights.append(StoredSleep(start: bed, end: wake))
            var row = DaySummary(day: clock.key(day), model: "test",
                                 metrics: ["bedtime": bed.timeIntervalSince1970, "wake": wake.timeIntervalSince1970, "sleepDebt": 0])
            row.totalSleepMin = wake.timeIntervalSince(bed) / 60 - 22
            rows.append(row)
        }
        let page = DayPage(key: clock.key(date), days: rows, nights: [try #require(nights.last)])
        let week = SleepWeek(page: page, ending: date, clock: clock, records: nights, hidden: ["2026-03-06"])
        #expect(week.nights.count == 7)
        #expect(week.nights[2].bed == nil && week.nights[4].wake == nil && week.nights[4].debt == nil)
        #expect(week.nights.last?.inBed == 420 && week.nights.last?.asleep == 398)
        #expect(week.nights.last?.debt == 0)
        #expect(week.averageBed == -30 && week.averageWake == 450)
        #expect(week.averageAsleep == 446)
    }

    @Test func prefersEditsExcludesNapsAndDoesNotReuseStaleTotals() throws {
        let clock = DayClock(.gmt)
        let date = try #require(clock.start("2026-05-07"))
        let wake = clock.shifted(date, by: -1).addingTimeInterval(7 * 3600)
        let original = StoredSleep(start: wake.addingTimeInterval(-8 * 3600), end: wake)
        let corrected = StoredSleep(start: wake.addingTimeInterval(-6 * 3600), end: wake, userEdited: true)
        let nap = StoredSleep(start: date, end: date.addingTimeInterval(5400), origin: "nap")
        var row = DaySummary(day: "2026-05-06", model: "test",
                             metrics: ["bedtime": original.start.timeIntervalSince1970, "wake": wake.timeIntervalSince1970])
        row.totalSleepMin = 420
        let page = DayPage(key: clock.key(date), days: [row], nights: [nap])
        let week = SleepWeek(page: page, ending: date, clock: clock, records: [nap, original, corrected], hidden: [])
        #expect(week.nights[5].bed == 60 && week.nights[5].asleep == nil)
        #expect(week.nights[6].bed == nil && week.averageBed == nil && week.averageAsleep == nil)
    }
}
