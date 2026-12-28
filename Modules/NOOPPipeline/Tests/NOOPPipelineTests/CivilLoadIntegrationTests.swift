import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOPPipeline

struct CivilLoadIntegrationTests {
    @Test func delayedPulsesKeepPriorModelAndManualSleepButUpdateEligibleDay() async throws {
        let c = try await Context()
        let s = c.client, day = c.clock.start(of: c.instant)
        let yesterday = c.clock.shifted(day, by: -1)
        let key = c.clock.key(yesterday)
        let prior = DaySummary(day: key, model: "noop3.0-candidate.3", timeZoneID: "GMT", recovery: 91,
                               strain: 67, sleepScore: 93, metrics: ["bedtime": yesterday.timeIntervalSince1970])
        // Leave .3 unsealed and include it in the work queue. Its model ID alone protects it.
        try await c.store.save(prior, for: s.token)
        let old = try await c.store.days(from: key, through: key, source: s.id)
        let settings = DailyOptions(profile: c.model, clock: c.clock, modelStart: key)
        let service = ScoringService()
        let now = day.addingTimeInterval(36000)
        let edited = StoredSleep(start: day.addingTimeInterval(4500), end: day.addingTimeInterval(28800),
                                 userEdited: true, origin: "manual")
        try await c.store.save(edited, for: s.token)
        func pulse(_ start: Date, _ bpm: Double) -> [SensorSample] {
            stride(from: 0, to: 1200, by: 10).map { n in
                SensorSample(.heartRate, at: start.addingTimeInterval(Double(n)), value: bpm, transport: "historical")
            }
        }
        try await c.put(pulse(day.addingTimeInterval(30000), 90))
        _ = try await service.refresh(s, options: settings, reason: .sync, now: now)
        let initial = try await s.page(day, clock: c.clock)
        try await c.put(pulse(day.addingTimeInterval(-1800), 175) + pulse(day, 165))
        _ = try await service.refresh(s, options: settings, reason: .sync, now: now)
        let updated = try await s.page(day, clock: c.clock)
        #expect(updated.summary?.model == "noop3.1-training.1")
        #expect(updated.report?.coverageSeconds == 2380)
        #expect((updated.report?.strain ?? 0) > (initial.report?.strain ?? 0))
        #expect(updated.nights == [edited])
        #expect(try await c.store.days(from: key, through: key, source: s.id) == old)
        try await c.finish()
    }

    @Test func oneLiftCrossingMidnightCountsOnlyOnItsStartDay() async throws {
        let c = try await Context()
        let s = c.client, day = c.clock.start(of: c.instant)
        let prior = c.clock.shifted(day, by: -1)
        let options = DailyOptions(profile: c.model, clock: c.clock, modelStart: c.clock.key(prior))
        let end = day.addingTimeInterval(900)
        var record = TrainingRecord(id: UUID(), title: "Late lift", sport: "Strength",
                                    start: day.addingTimeInterval(-300), end: end, averageBPM: 95, isLift: true)
        record.sets = [try #require(TrainingSet.imported(exercise: "Bench press", kg: 60, reps: 10,
                                      rpe: 8, warmup: false, at: day.addingTimeInterval(180), note: ""))]
        record.workingPeriods = [DateInterval(start: day.addingTimeInterval(60), end: end)]
        try await s.record(record)
        try await c.put(stride(from: -1800, to: 1800, by: 10).map { n in
            SensorSample(.heartRate, at: day.addingTimeInterval(Double(n)), value: 75, transport: "historical")
        })
        _ = try await ScoringService().refresh(s, options: options, reason: .sync, now: day.addingTimeInterval(3600))
        let a = try await s.page(prior, clock: c.clock)
        let b = try await s.page(day, clock: c.clock)
        #expect(a.sessions.map(\.id) == [record.id])
        #expect(b.sessions.isEmpty)
        #expect((a.report?.strain ?? 0) > 0)
        #expect(b.report?.strain == 0)
        try await c.finish()
    }
}

extension CivilLoadIntegrationTests {
    @Test func upgradeDayProjectsRecordedWorkWithoutReplacingProtectedHistory() async throws {
        let c = try await Context()
        let s = c.client, day = c.clock.start(of: c.instant)
        let key = c.clock.key(day), now = day.addingTimeInterval(12000)
        let options = DailyOptions(profile: c.model, clock: c.clock, modelStart: key)
        try await c.store.save(DaySummary(day: key, model: "noop3.0-candidate.5", strain: 10), for: s.token)
        let saved = try await c.store.days(from: key, through: key, source: s.id)
        try await c.put(stride(from: 0, to: 7200, by: 10).map {
            SensorSample(.heartRate, at: day.addingTimeInterval(Double($0)), value: $0 < 3600 ? 80 : 125, transport: "historical")
        })
        let record = TrainingRecord(id: UUID(), title: "Pickleball", sport: "Pickleball",
            start: day.addingTimeInterval(3600), end: day.addingTimeInterval(5400))
        try await s.record(record)
        let initial = try #require(await s.currentStrain(for: day, now: now, options: options))
        var lift = TrainingRecord(id: UUID(), title: "Upper", sport: "Strength",
            start: day.addingTimeInterval(5500), end: day.addingTimeInterval(7100), isLift: true)
        lift.sets = [try #require(TrainingSet.imported(exercise: "Bench press", kg: 60, reps: 10,
            rpe: 8, warmup: false, at: day.addingTimeInterval(6000), note: ""))]
        try await s.record(lift)
        let after = try #require(await s.currentStrain(for: day, now: now, options: options))
        #expect(after > initial)
        #expect(try await s.currentStrain(for: day, now: c.clock.shifted(now, by: 1), options: options) == nil)
        #expect(try await c.store.days(from: key, through: key, source: s.id) == saved)
        try await c.finish()
    }
}
