import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct SleepOwnershipTests {
    /// Generated WHOOP-shaped readings, including ten minutes of observed wake.
    private func trace(_ context: Context, from start: Date, minutes: Int) async throws {
        var rows = [SensorSample]()
        for second in stride(from: 0, to: minutes * 60 + 600, by: 5) {
            let at = start.addingTimeInterval(Double(second)), quiet = second < minutes * 60
            rows.append(.init(.heartRate, at: at, value: quiet ? 52 : 92, transport: "historical"))
            rows.append(.init(.motion, at: at, value: quiet ? 0.01 : 0.3, transport: "historical"))
            if rows.count == 3600 { try await context.put(rows); rows.removeAll(keepingCapacity: true) }
        }
        if !rows.isEmpty { try await context.put(rows) }
    }

    @Test func extendedNightCannotPublishPartialMinutesOrChangePriorScores() async throws {
        let c = try await Context()
        let s = c.client, clock = c.clock, day = clock.start(of: c.instant)
        let prior = clock.key(clock.shifted(day, by: -1))
        let settings = DailyOptions(profile: c.model, clock: clock, modelStart: prior)
        let service = ScoringService()
        var previous = DaySummary(day: prior, model: "noop3.0-candidate.4", timeZoneID: "GMT",
                                  recovery: 0, strain: 0, sleepScore: 0)
        previous.totalSleepMin = 0
        try await c.store.save(previous, for: s.token)
        let snapshot = try await c.store.days(from: prior, through: prior, source: s.id)
        try await trace(c, from: day.addingTimeInterval(-86400), minutes: 120)
        try await trace(c, from: day, minutes: 120)
        let now = day.addingTimeInterval(40000)
        try await service.refresh(s, options: settings, reason: .sync, now: now)
        let initial = try await s.page(day, clock: clock)
        let old = try #require(initial.nights.first)
        #expect(initial.summary?.totalSleepMin == 120)
        #expect(initial.summary?.metrics["sleepDebt"] == 300)
        var edit = old
        edit.userEdited = true
        edit.end = day.addingTimeInterval(28800)
        edit.efficiency = edit.window()?.asleepMinutes.map { $0 / 480 }
        try await s.saveSleep(edit, replacing: old, clock: clock)
        try await service.refresh(s, options: settings, reason: .correction, now: now)
        let page = try await s.page(day, clock: clock)
        let report = try #require(page.report)
        #expect(page.nights == [edit])
        #expect(page.mainNight?.asleepMinutes == nil)
        #expect(report.sleep?.asleepMinutes == nil)
        #expect(report.sleep?.stages.last?.stage == .unknown)
        #expect(report.sleepScore == nil)
        #expect(report.sleepDebtMinutes == 0)
        #expect(page.summary?.totalSleepMin == nil)
        #expect(try await c.store.days(from: prior, through: prior, source: s.id) == snapshot)
        try await c.finish()
    }

    @Test func crossingMidnightCannotRescoreAnEasternWakeInTheWesternDay() async throws {
        let c = try await Context()
        let s = c.client, service = ScoringService()
        let east = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let west = DayClock(try #require(TimeZone(identifier: "America/Los_Angeles")))
        let start = east.start(of: c.instant), key = east.key(start)
        let now = start.addingTimeInterval(50000), earlier = west.key(start)
        #expect(earlier < key)
        try await trace(c, from: start, minutes: 120)
        try await service.refresh(s, options: DailyOptions(profile: c.model, clock: east, modelStart: key),
                                  reason: .sync, now: now)
        let before = try await s.page(start, clock: east)
        let night = try #require(before.mainNight)
        #expect(west.key(night.end) == earlier)
        let previous = try await s.page(start, clock: west)
        #expect(previous.nights.isEmpty)
        #expect(previous.days.isEmpty)
        #expect(previous.mainNight == nil)
        // Force both days through actual scoring with a delayed receipt.
        try await c.put([.init(.heartRate, at: start.addingTimeInterval(8000), value: 90, transport: "historical")])
        try await service.refresh(s, options: DailyOptions(profile: c.model, clock: west, modelStart: earlier),
                                  reason: .correction, now: now)
        let earlierPage = try await s.page(start, clock: west)
        #expect(earlierPage.summary != nil)
        #expect(earlierPage.report?.sleep == nil)
        #expect(earlierPage.mainNight == nil)
        #expect(earlierPage.nights.isEmpty)
        #expect(earlierPage.days.map(\.day) == [earlier])
        let later = try await s.page(now, clock: west)
        #expect(later.summary?.timeZoneID == east.calendar.timeZone.identifier)
        #expect(later.mainNight == night)
        #expect(later.report?.sleep == night)
        #expect(later.nights == before.nights)
        try await c.finish()
    }

    @Test func priorExplicitTotalOnlyFollowsMatchingBounds() throws {
        let start = Date(timeIntervalSince1970: 1_735_689_600), end = start.addingTimeInterval(28800)
        var row = try SleepWindow(start: start, end: end, stages: [
            StageInterval(start: start, end: start.addingTimeInterval(7200), stage: .deep)
        ]).stored()
        var summary = DaySummary(day: "2025-01-01", model: "noop3.0-candidate.4", timeZoneID: "GMT",
                                 metrics: ["bedtime": start.timeIntervalSince1970, "wake": end.timeIntervalSince1970])
        func displayed() -> Double? {
            DayPage(key: summary.day, days: [summary], nights: [row]).mainNight?.asleepMinutes
        }
        summary.totalSleepMin = 0
        #expect(displayed() == 0)
        summary.totalSleepMin = 460
        #expect(displayed() == 460)
        #expect(row.window()?.asleepMinutes == nil)
        row.userEdited = true
        row.end = end.addingTimeInterval(-60)
        #expect(displayed() == nil)
    }

    @Test func savedNightRemainsEditableAcrossTwoDateLabels() async throws {
        let c = try await Context()
        let s = c.client, east = DayClock(try #require(TimeZone(secondsFromGMT: 14 * 3600)))
        let west = DayClock(try #require(TimeZone(secondsFromGMT: -12 * 3600)))
        let day = east.start(of: c.instant), key = east.key(day)
        let start = day.addingTimeInterval(-8 * 3600), end = day.addingTimeInterval(3600)
        #expect(west.key(end) == east.key(east.shifted(day, by: -2)))
        let summary = DaySummary(day: key, model: "noop3.0-candidate.4", timeZoneID: east.calendar.timeZone.identifier,
                                 recovery: 67, metrics: ["bedtime": start.timeIntervalSince1970, "wake": end.timeIntervalSince1970])
        try await c.store.save(summary, for: s.token)
        let original = StoredSleep(start: start, end: end, origin: "noop3")
        try await c.store.save(original, for: s.token)
        let label = try #require(west.start(key))
        let before = try await s.page(label, clock: west)
        #expect(before.nights == [original])
        var edited = original
        edited.userEdited = true
        edited.end = end.addingTimeInterval(600)
        edited.adjustedStart = start.addingTimeInterval(600)
        try await s.saveSleep(edited, replacing: original, clock: east)
        let page = try await s.page(label, clock: west)
        #expect(page.nights == [edited])
        #expect(page.mainNight?.end == edited.end)
        #expect(page.summary == before.summary)
        #expect(try await s.page(end, clock: west).mainNight == nil)
        try await c.finish()
    }
}
