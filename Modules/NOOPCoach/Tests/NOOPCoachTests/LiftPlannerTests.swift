import Testing
@_spi(Coach) import NOOPTraining
@testable import NOOPCoach

@Test func everyPlannerAlternativeIsBundledAndBelongsToOneFamily() {
    let names = LiftPlanner.choices.values.flatMap { $0 }
    #expect(names.count == Set(names).count)
    let catalog = ReviewedRoutine.catalog(named: Set(names))
    #expect(Set(names).subtracting(catalog.keys).isEmpty)
}

@Test func demoUsesStandingPressAndSeparateMovementFamilies() async throws {
    let prompt = "Build a 3-day push pull legs plan, 35 minutes, dumbbells"
    let result = try await LiftPlanner.draft(prompt)
    let draft = try #require(result.routine)
    let names = draft.days.map { $0.movements.map(\.name) }
    #expect(names == [
        ["Dumbbell standing overhead press", "Push-up", "Dumbbell lateral raise", "Dumbbell kickback"],
        ["Dumbbell bent over row", "Dumbbell rear fly", "Dumbbell biceps curl"],
        ["Dumbbell goblet squat", "Dumbbell romanian deadlift", "Dumbbell lunge", "Dumbbell standing calf raise"]
    ])
    let repeated = try await LiftPlanner.draft(prompt)
    #expect(repeated.routine?.days.map { $0.movements.map(\.name) } == names)
    #expect(!result.text.contains("Nothing has been saved"))
}

@Test func repeatedSplitRotatesWithinEquipmentAndNeverPadsWithVariants() async throws {
    let result = try await LiftPlanner.draft("6 day ppl dumbbells only 90 minutes")
    let draft = try #require(result.routine)
    let days = draft.days.map { $0.movements.map(\.name) }
    #expect(days.count == 6)
    for day in days {
        #expect(day.allSatisfy { $0.hasPrefix("Dumbbell") && !$0.contains("bench") && $0 != "Dumbbell fly" })
        for family in LiftPlanner.choices.values {
            #expect(Set(day).intersection(family).count <= 1)
        }
    }
    for i in 0..<3 {
        #expect(days[i].first != days[i + 3].first)
    }
}

@Test func benchRequiresExplicitAvailabilityAndShortDaysRotateCompoundPairs() async throws {
    let bench = try await LiftPlanner.draft("Push dumbbells only with bench")
    #expect(bench.routine?.movements.first?.name == "Dumbbell bench press")
    #expect(!bench.text.contains("Nothing has been saved"))
    let gym = try await LiftPlanner.draft("full gym push pull legs")
    #expect(gym.routine?.days[1].movements.prefix(2).map(\.name) == ["Dumbbell bent over row", "Cable pulldown"])
    let short = try await LiftPlanner.draft("2 day full body strength dumbbells only 10 min")
    let draft = try #require(short.routine)
    #expect(draft.days.map { $0.movements.prefix(2).map(\.name) } == [
        ["Dumbbell goblet squat", "Dumbbell standing overhead press"],
        ["Dumbbell deadlift", "Dumbbell palm rotational bent over row"]
    ])
    #expect(draft.days.allSatisfy { $0.movements.count * (45 + 6 * 3) <= 5 * 60 })
}

@Test func explicitSplitAndEquipmentWinOverGymDefaults() async throws {
    let reply = try await LiftPlanner.draft("four days push pull at a full gym using dumbbells only")
    let draft = try #require(reply.routine)
    #expect(draft.days.map(\.title) == ["Push · 1", "Pull · 2", "Push · 3", "Pull · 4"])
    #expect(draft.days.flatMap(\.movements).allSatisfy { $0.name.hasPrefix("Dumbbell") })
    let floor = try await LiftPlanner.draft("3 days PPL no equipment")
    let floorPlan = try #require(floor.routine)
    let names = Set(floorPlan.days.flatMap(\.movements).map(\.name))
    #expect(ReviewedRoutine.catalog(named: names).values.allSatisfy { $0.equipment == "Body weight" })
}
