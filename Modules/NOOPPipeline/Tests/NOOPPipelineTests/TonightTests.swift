import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct TonightTests {
    let clock = DayClock(.gmt)
    let day = Date(timeIntervalSince1970: 1_735_689_600)
    var now: Date { day.addingTimeInterval(18 * 3600) }

    private func evaluate(bpm: Double = 65, nap: Int? = nil, overnight: Bool = true,
                          lag: TimeInterval = 0) throws -> DayPage {
        let samples = (1...180).map { minute in
            MetricSample(at: now.addingTimeInterval(-Double(minute * 60) - lag), heartRate: bpm)
        }.reversed()
        var sleep = [SleepWindow]()
        if overnight {
            sleep.append(.init(start: day, end: day.addingTimeInterval(7 * 3600),
                               corrected: true, asleepMinutes: 420))
        }
        if let nap {
            let end = day.addingTimeInterval(14 * 3600)
            sleep.append(.init(start: end.addingTimeInterval(-Double(nap * 60)), end: end,
                               isNap: true, corrected: true, asleepMinutes: Double(nap)))
        }
        let input = DayInput(day: day, timeZone: .gmt, asOf: now, profile: .init(sleepGoalMinutes: 480),
                             samples: Array(samples), sleep: sleep, detectSleep: false)
        let report = MetricsEngine.evaluate(input)
        let summary = try report.summary(input: input, clock: clock)
        return DayPage(key: summary.day, days: [summary], report: report)
    }

    @Test func onlyForwardPlanChangesWithTrainingAndCorrectedNap() throws {
        let rest = try evaluate()
        let hard = try evaluate(bpm: 185)
        let nap = try evaluate(bpm: 185, nap: 45)
        let corrected = try evaluate(bpm: 185, nap: 15)
        for page in [rest, hard, nap, corrected] {
            #expect(page.summary?.read(.sleepNeed) == 480)
            #expect(page.summary?.read(.sleepDebt) == 60)
            #expect(page.summary?.sleepScore == rest.summary?.sleepScore)
        }
        let quiet = try #require(rest.tonightMinutes(at: now, clock: clock, goal: 480))
        let loaded = try #require(hard.tonightMinutes(at: now, clock: clock, goal: 480))
        #expect(quiet == 495)
        #expect(loaded > quiet)
        #expect(nap.tonightMinutes(at: now, clock: clock, goal: 480) == loaded - 36)
        #expect(corrected.tonightMinutes(at: now, clock: clock, goal: 480) == loaded - 12)
    }

    @Test func unverifiedOrOutdatedPlansFallBackToGoal() throws {
        let page = try evaluate()
        #expect(page.tonightMinutes(at: now, clock: clock, goal: 450) == nil)
        #expect(page.tonightMinutes(at: now.addingTimeInterval(-10), clock: clock, goal: 480) == nil)
        #expect(page.tonightMinutes(at: now.addingTimeInterval(7200), clock: clock, goal: 480) == nil)
        #expect(page.tonightMinutes(at: now, clock: DayClock(TimeZone(secondsFromGMT: 3600)!), goal: 480) == nil)
        let hidden = DayPage(key: page.key, days: page.days, report: page.report, sleepDismissed: true)
        #expect(hidden.tonightMinutes(at: now, clock: clock, goal: 480) == nil)
        var night = try #require(page.report?.sleep).stored()
        let stored = DayPage(key: page.key, days: page.days, nights: [night])
        #expect(stored.tonightMinutes(at: now, clock: clock, goal: 480) == 495)
        night.adjustedStart = night.start.addingTimeInterval(60)
        let edited = DayPage(key: page.key, days: page.days, nights: [night], report: page.report)
        #expect(edited.tonightMinutes(at: now, clock: clock, goal: 480) == nil)
        for missing in [try evaluate(overnight: false, lag: 0), try evaluate(lag: 3600), DayPage(key: page.key)] {
            #expect(missing.tonightMinutes(at: now, clock: clock, goal: 480) == nil)
        }
        var row = try #require(page.summary)
        row.metrics["reviewedHistory"] = 1
        #expect(row.tonight(at: now, clock: clock) == nil)
        row.metrics["reviewedHistory"] = nil
        row.metrics["sleepPlanGoal"] = nil
        #expect(row.tonight(at: now, clock: clock) == nil)
    }
}
