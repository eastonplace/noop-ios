import Foundation
import Testing
import NOOPLogic
import NOOPMetrics
import NOOPStorage
@testable import NOOPCoach

@Test func eveningWidgetUsesForwardPlanAndExpiresBeforeStaleAdvice() throws {
    let clock = DayClock(.gmt)
    let key = "2026-12-27"
    let day = try #require(clock.start(key))
    let now = day.addingTimeInterval(18 * 3600)
    var row = DaySummary(day: key, model: MetricsEngine.modelID, timeZoneID: clock.calendar.timeZone.identifier,
                         strain: 0, sleepScore: 84, strainVersion: 2,
                         metrics: ["asOf": now.timeIntervalSince1970, "wake": day.timeIntervalSince1970 + 25200,
                                   "sleepPlanGoal": 480, "sleepDebt": 80, "napMinutes": 60, "sleepNeed": 600])
    row.totalSleepMin = 420
    let current = try #require(CoachBrief.make(row, now: now, clock: clock))
    #expect(current.text.contains(Language.duration(minutes: 452)))
    #expect(!current.text.contains(Language.duration(minutes: 600)))
    #expect(current.expiresAt == now.addingTimeInterval(7200))
    let expired = try #require(CoachBrief.make(row, now: current.expiresAt, clock: clock))
    #expect(!expired.text.contains("Estimated sleep need"))
    row.metrics["sleepPlanGoal"] = nil
    let unavailable = try #require(CoachBrief.make(row, now: now, clock: clock))
    #expect(!unavailable.text.contains("Estimated sleep need"))
    #expect(!unavailable.text.contains(Language.duration(minutes: 600)))
}
