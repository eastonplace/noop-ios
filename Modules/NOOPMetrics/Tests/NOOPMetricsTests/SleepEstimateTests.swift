import Foundation
import Testing
@testable import NOOPMetrics

@Test func tomorrowEstimateMatchesScoredWakeNeedWithoutChangingLastNight() throws {
    let day = Date(timeIntervalSince1970: 1_735_689_600)
    let profile = AthleteProfile(sleepGoalMinutes: 480)
    for (strain, nap, debt) in [(0.0, 0.0, 0.0), (16.59, 0.0, 151.1), (16.59, 67.5, 151.1), (21, 0, 300)] {
        let prior = DayHistory(day: day, strain: strain, napMinutes: nap, sleepDebtMinutes: debt)
        let tomorrow = day.addingTimeInterval(86_400)
        let input = DayInput(day: tomorrow, timeZone: .gmt, asOf: tomorrow.addingTimeInterval(300),
                             profile: profile, samples: [], history: [prior])
        let report = MetricsEngine.evaluate(input)
        #expect(MetricsEngine.estimatedSleepMinutes(goal: 480, strain: strain, napMinutes: nap, debt: debt)
            == Int(report.sleepNeedMinutes.rounded()))
    }
    #expect(MetricsEngine.estimatedSleepMinutes(goal: 480, strain: 0, napMinutes: 60, debt: 80) == 452)
    #expect(MetricsEngine.estimatedSleepMinutes(goal: 720, strain: 1, napMinutes: 0, debt: 0) == nil)
    #expect(MetricsEngine.estimatedSleepMinutes(goal: 480, strain: .nan, napMinutes: 0, debt: 0) == nil)
}
