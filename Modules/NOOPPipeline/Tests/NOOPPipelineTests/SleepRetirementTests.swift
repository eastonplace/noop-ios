import Foundation
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct SleepRetirementTests {
    enum Scenario { case workout, corrected, sealed, cutoff, overnight, evening }

    @Test(arguments: [Scenario.workout, .corrected, .sealed, .cutoff])
    func lateWorkoutOnlyRetiresAnEligibleDetectedNight(_ scenario: Scenario) async throws {
        try await run(scenario)
    }

    @Test(arguments: [Scenario.overnight, .evening])
    func priorEveningWorkoutVetoesNextDaySleepWithoutMovingLoad(_ scenario: Scenario) async throws {
        try await run(scenario)
    }

    private func run(_ scenario: Scenario) async throws {
        let context = try await Context()
        do { try await exercise(context, scenario) }
        catch { try? await context.finish(); throw error }
        try await context.finish()
    }

    private func exercise(_ context: Context, _ scenario: Scenario) async throws {
        let source = context.client, clock = context.clock
        let day = clock.start(of: context.instant)
        func at(_ seconds: Int) -> Date { day.addingTimeInterval(Double(seconds)) }
        let priorDay = clock.shifted(day, by: -1)
        let options = DailyOptions(profile: context.model, clock: clock, modelStart: clock.key(priorDay))
        let service = ScoringService()
        // Two still hours followed by ten minutes of active wake evidence.
        var signals = [SensorSample]()
        let previous = scenario == .overnight || scenario == .evening
        for second in stride(from: previous ? -3600 : 0, to: 7800, by: 5) {
            let quiet = second < 7200
            signals.append(.init(.heartRate, at: at(second), value: quiet ? 52 : 92, transport: "historical"))
            signals.append(.init(.motion, at: at(second), value: quiet ? 0.01 : 0.3, transport: "historical"))
        }
        try await context.put(signals)
        try await service.refresh(source, options: options, reason: .sync, now: at(8000))
        let first = try await source.page(day, clock: clock)
        let detected = try #require(first.mainNight)
        #expect(first.report?.sleep?.start == detected.start)
        #expect(!detected.corrected)
        if scenario == .corrected {
            let correction = SleepWindow(start: detected.start, end: detected.end, corrected: true,
                                         stages: detected.stages, asleepMinutes: detected.asleepMinutes)
            let old = try #require(first.nights.first { $0.start == detected.start })
            try await context.store.save(correction.stored(), for: source.token, replacing: old)
        } else if scenario == .sealed {
            try await context.store.sealDays(before: clock.key(clock.shifted(day, by: 1)), for: source.token)
        }
        let workout = StoredWorkout(id: UUID(), start: at(previous ? -1800 : 600),
                                    end: at(scenario == .evening ? -600 : 1200), sport: "Running", origin: "manual")
        try await context.store.save(workout, for: source.token)
        try await service.refresh(source, options: options, reason: previous ? .sync : .workout,
                                  now: at(scenario == .cutoff ? 1800 : 9000))
        let page = try await source.page(day, clock: clock)
        let rows = try await context.store.sleep(from: day, to: at(9000), source: source.id)
        if previous {
            let owner = try await source.page(priorDay, clock: clock)
            #expect(owner.summary?.exerciseCount == 1)
            #expect(owner.sessions.map(\.id) == [workout.id])
            #expect(page.summary?.exerciseCount == 0)
            #expect(page.sessions.isEmpty)
            let input = try #require(try await source.makeInput(date: day, now: at(9000), options: options, page: page))
            #expect(input.workouts.isEmpty)
            #expect(input.sleepOnlyWorkouts == [.init(start: workout.start, end: workout.end)])
        }
        if scenario == .workout || previous {
            let report = try #require(page.report)
            #expect(report.sleep == nil)
            #expect(page.summary?.totalSleepMin == nil)
            #expect(page.mainNight == nil)
            #expect(rows.isEmpty)
        } else {
            #expect(rows.count == 1)
            #expect(page.mainNight?.start == detected.start)
            #expect(page.mainNight?.corrected == (scenario == .corrected))
            if scenario == .sealed || scenario == .cutoff { #expect(page.summary == first.summary) }
        }
    }
}
