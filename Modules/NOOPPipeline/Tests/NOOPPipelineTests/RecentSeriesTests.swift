import Foundation
import NOOPLogic
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct RecentSeriesTests {
    @Test(arguments: ["2026-03-12", "2026-11-05"])
    func completeWindowsMatchStoredSeriesAcrossDST(end: String) throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let last = try #require(clock.start(end))
        let rows = (-42...0).filter { $0 != -2 && $0 != -12 }.map { offset in
            DaySummary(day: clock.key(clock.shifted(last, by: offset)), model: "sample",
                       recovery: Double(70 + offset), strain: Double(86 + offset), sleepScore: Double(90 + offset))
        }
        let page = DayPage(key: end, days: rows)
        for metric in [Measure.recovery, .sleep, .strain, .hrv] {
            for length in [1, 7, 30, 43] {
                let lower = clock.key(clock.shifted(last, by: 1 - length))
                let sample = rows.filter { $0.day >= lower }
                let values = try #require(page.recentSeries(metric, endingOn: last, length: length, clock: clock))
                #expect(values == SourceSession.series(metric, days: sample, clock: clock))
                if metric == .hrv { #expect(values.isEmpty) }
                else { #expect(values.points.count == sample.count) }
            }
        }
        #expect(page.recentSeries(.recovery, endingOn: clock.shifted(last, by: -1), length: 7, clock: clock) == nil)
        for size in [-1, 0, 44, 90, 365] {
            #expect(page.recentSeries(.recovery, endingOn: last, length: size, clock: clock) == nil)
        }
        for metric in [Measure.mood, .caffeine, .hydration, .heartRate] {
            #expect(page.recentSeries(metric, endingOn: last, length: 30, clock: clock) == nil)
        }
    }
}
