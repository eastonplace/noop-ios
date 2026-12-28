import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

@MainActor
struct SleepClockTests {
    @Test func recordedNightKeepsItsWakeDayAndUsesTheChosenHourCycle() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let current = DayClock(try #require(TimeZone(identifier: "America/Los_Angeles")))
        let wake = try #require(ISO8601DateFormatter().date(from: "2026-12-27T05:05:00Z"))
        let bed = wake.addingTimeInterval(-7 * 3600)
        let night = StoredSleep(start: bed, end: wake)
        let selected = current.start(of: wake)
        #expect(current.key(selected) == "2026-12-26")
        for nap in [false, true] {
            let request = NightChange(original: night, nap: nap, zone: zone)
            let saved = request.wakeDay(current: current, selected: selected)
            #expect(saved.clock.key(saved.day) == "2026-12-27")
            #expect(saved.clock.key(wake) == saved.clock.key(saved.day))
            let new = NightChange(nap: nap).wakeDay(current: current, selected: selected)
            #expect(new.clock.key(new.day) == "2026-12-26")
        }

        let base = Locale(identifier: "en_US")
        let hours = StageTimes(start: bed, end: wake, zone: zone, locale: ClockDisplay.twentyFourHour.locale(base))
        #expect(hours.hourlyTicks == 4)
        #expect(hours.end == "00:05")
        #expect(hours.stamp(wake) == hours.end)
        #expect(hours.stamp(wake, withDate: true).contains("00:05"))
        #expect(hours.label.contains(hours.stamp(wake, withDate: true)))
        let twelve = StageTimes(start: bed, end: wake, zone: zone, locale: ClockDisplay.twelveHour.locale(base))
        #expect(twelve.end.hasPrefix("12:05"))
        #expect(twelve.end.contains("AM"))
        #expect(twelve.label != hours.label)
    }

    @Test func fallBackRepeatedTimesStayDistinctInChartAndSpokenLabels() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let first = try #require(ISO8601DateFormatter().date(from: "2026-11-01T05:30:00Z"))
        let second = first.addingTimeInterval(3600)
        let times = StageTimes(start: first, end: second, zone: zone, locale: Locale(identifier: "en_US"))
        #expect(times.hourlyTicks == 2)
        #expect(times.start != times.end)
        #expect(times.start == times.stamp(first))
        #expect(times.end == times.stamp(second))
        #expect(times.stamp(first, withDate: true) != times.stamp(second, withDate: true))
    }

    @Test func onlySupportedEditWindowsCanBeSaved() {
        let night = NightChange()
        #expect(!night.allows(duration: 59))
        #expect(night.allows(duration: 60))
        #expect(night.allows(duration: 18 * 3600))
        #expect(!night.allows(duration: 18 * 3600 + 1))
        let nap = NightChange(nap: true)
        #expect(nap.allows(duration: 6 * 3600))
        #expect(!nap.allows(duration: 6 * 3600 + 1))
    }

    @Test func reportWithoutAStoredNightPrefillsTheDisplayedIntervalOnly() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = DayClock(zone)
        let current = DayClock(try #require(TimeZone(identifier: "America/Los_Angeles")))
        let day = try #require(clock.start("2026-12-27"))
        let wake = day.addingTimeInterval(65 * 60)
        let bed = wake.addingTimeInterval(-7 * 3600)
        let input = DayInput(day: day, timeZone: zone, asOf: day.addingTimeInterval(12 * 3600),
                             profile: .init(sleepGoalMinutes: 480), samples: [],
                             sleep: [.init(start: bed, end: wake, asleepMinutes: 400)], detectSleep: false)
        let report = MetricsEngine.evaluate(input)
        let summary = DaySummary(day: clock.key(day), model: report.modelID, timeZoneID: zone.identifier, sleepScore: 79)
        let page = DayPage(key: summary.day, days: [summary], report: report)
        let night = try #require(page.mainNight)
        #expect(page.sleepSummaryWithoutTimes == nil)
        let change = NightChange.forNight(night, rows: page.nights, zone: zone, owner: nil)
        #expect(change.original == nil)
        #expect(change.initialStart == bed)
        #expect(change.initialEnd == wake)
        let context = change.wakeDay(current: current, selected: current.start(of: wake))
        #expect(context.clock.key(context.day) == summary.day)
        #expect(context.clock.calendar.timeZone == zone)

        var corrected = StoredSleep(start: bed.addingTimeInterval(-90), end: wake, userEdited: true)
        corrected.adjustedStart = bed
        let nap = StoredSleep(start: bed, end: wake, origin: "nap")
        let edit = NightChange.forNight(night, rows: [nap, corrected], zone: zone, owner: nil)
        #expect(edit.original == corrected)
        #expect(edit.report == nil)
        #expect(edit.initialStart == bed)
        let dismissed = DayPage(key: summary.day, days: [summary], report: report, sleepDismissed: true)
        #expect(dismissed.mainNight == nil)
        #expect(dismissed.sleepSummaryWithoutTimes == nil)
    }

    @Test func summaryOnlySleepShowsRealTotalsOrScoreWithoutReconstructingANight() throws {
        let key = "2026-12-27"
        var row = DaySummary(day: key, model: "2.0.4", sleepScore: 83)
        let scoreOnly = DayPage(key: key, days: [row])
        #expect(scoreOnly.sleepSummaryWithoutTimes?.sleepScore == 83)
        #expect(scoreOnly.mainNight == nil)
        row.sleepScore = nil
        row.totalSleepMin = 459
        let durationOnly = DayPage(key: key, days: [row])
        #expect(durationOnly.sleepSummaryWithoutTimes?.totalSleepMin == 459)
        #expect(durationOnly.mainNight == nil)
        #expect(DayPage(key: key, days: [row], sleepDismissed: true).sleepSummaryWithoutTimes == nil)
        row.totalSleepMin = nil
        row.metrics["sleepNeed"] = 480
        #expect(DayPage(key: key, days: [row]).sleepSummaryWithoutTimes == nil)

        let current = DayClock(.gmt)
        let selected = try #require(current.start(key))
        let zone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let context = NightChange(zone: zone).wakeDay(current: current, selected: selected)
        #expect(context.clock.calendar.timeZone == zone)
        #expect(context.clock.key(context.day) == key)
    }
}
