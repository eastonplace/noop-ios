import Foundation
import Testing
@testable import NOOPTraining

struct WorkoutComparisonTests {
    private let now = Date(timeIntervalSinceReferenceDate: 777_772_000)
    private let imperial = Units(metric: false)
    private func session(_ day: Double, sport: String = "Running", distance: Double = 5_000,
                         seconds: Double = 1_800, lift: Bool = false) -> TrainingRecord {
        let start = now.addingTimeInterval(day * 86400)
        return TrainingRecord(id: UUID(), title: sport, sport: sport, start: start,
                              end: start.addingTimeInterval(seconds), meters: distance, isLift: lift)
    }
    private func index(_ sessions: TrainingRecord...) -> TrainingIndex {
        var index = TrainingIndex()
        for entry in sessions { index.add(entry, planID: nil) }
        return index
    }
    private func movement(_ name: String, _ kg: Double, warmup: Bool = false) throws -> TrainingSet {
        try #require(TrainingSet.imported(exercise: name, kg: kg, reps: 8, rpe: nil, warmup: warmup, at: now, note: ""))
    }

    @Test func matchesRecentDistanceAndSpellingWithoutTreadmillOverlapOrFuture() async throws {
        let current = session(0)
        let long = session(-1, distance: 12000)
        let short = session(-2, sport: "Outdoor Run", distance: 4500)
        let list = index(current, session(3), session(-1.1, sport: "Treadmill"), session(-0.001), session(-6),
                         session(-3, seconds: 0), long, short)
        let comparison = try await WorkoutComparison.load(current, index: list)
        #expect(comparison.earlier.count == 3)
        #expect(comparison.earlier.first?.id == long.id)
        #expect(comparison.suggested == short.id)
    }

    @Test func sameSportDurationAndNextBestFallback() async throws {
        let current = session(0, sport: "Pickleball", distance: 0)
        let last = session(-1, sport: "Pickleball", distance: 0, seconds: 3500)
        let near = session(-4, sport: "Pickleball", distance: 0, seconds: 2000)
        let result = try await WorkoutComparison.load(current, index: index(last, near, session(-1.1, sport: "Tennis")))
        #expect(result.earlier.count == 2)
        #expect(result.suggested == near.id)
        let fallback = try await WorkoutComparison.load(current, index: index(last))
        #expect(fallback.suggested == last.id)
    }

    @Test func newWeightExcludesWarmupsFutureFirstTimeAndTies() async throws {
        var current = session(0, sport: "Strength", distance: 0, lift: true)
        current.sets = try [movement("Bench press", 70), movement("Squat", 90), movement("Barbell curl", 35)]
        var earlier = session(-4, sport: "Lifting", distance: 0, lift: true)
        earlier.sets = try [movement("Bench press", 105, warmup: true), movement("Bench press", 65), movement("Squat", 90)]
        var after = session(2, sport: "Strength", distance: 0, lift: true)
        after.sets = try [movement("Bench press", 80)]
        var other = session(-1, sport: "Lift", distance: 0, lift: true)
        other.sets = try [movement("Pull-up", 0)]
        let result = try await WorkoutComparison.load(current, index: index(earlier, after, current, other))
        #expect(result.suggested == earlier.id)
        #expect(result.records.map(\.name) == ["Bench press"])
        let lone = try await WorkoutComparison.load(current, index: index(current, after))
        #expect(lone.records.isEmpty && lone.earlier.isEmpty && lone.suggested == nil)
    }

    @Test func primaryGroupOnlyOnePerWorkingSet() throws {
        let sets = try [movement("Barbell bench press", 75), movement("Bench press", 60),
                        movement("Bench press", 80), movement("Barbell bent over row", 45),
                        movement("Squat", 50, warmup: true), movement("Unknown move", 0)]
        let data = LiftBreakdown(sets)
        #expect(data.total == 5)
        #expect(data.groups.first == .chest)
        #expect(data.sets[.chest] == 3)
        #expect(data.sets[.back] == 1)
        #expect(data.sets[.other] == 1)
        #expect(data.sets[.quads] == nil)
        #expect(data.exercises[.chest] == ["Barbell bench press", "Bench press"])
    }

    @Test func differencesUseDisplayedValuesAndCommonMeasurementsOnly() throws {
        var now = session(0, seconds: 1800)
        now.strain = 7.76
        var earlier = session(-3, seconds: 1840)
        earlier.strain = 7.72
        earlier.averageBPM = 144
        let rows = WorkoutComparison.lines(TrainingSummary(now), TrainingSummary(earlier), units: Units(metric: true))
        #expect(rows.map(\.name) == ["Distance · km", "Avg pace /km", "Active time", "Strain"])
        #expect(rows[0].difference == "Same")
        #expect(rows[1].difference == "−0:08")
        #expect(rows[2].difference == "−0:40")
        #expect(rows[3].difference == "+" + Units(metric: true).strain(0.1))
        #expect(rows.allSatisfy { (0...1).contains($0.firstWidth) && (0...1).contains($0.secondWidth) })
        let noGPS = session(-5, distance: 0)
        let missing = WorkoutComparison.lines(TrainingSummary(now), TrainingSummary(noGPS), units: imperial)
        #expect(missing.map(\.name) == ["Active time"])
    }
}
