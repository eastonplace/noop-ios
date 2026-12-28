import Foundation
import Testing

@testable import NOOPTraining

@Test func silentTimerUsesActiveTimeAndNoTrailingRecovery() {
    var timer = SilentTimer()
    timer.plan = TrainingInterval(work: 30, recovery: 15, rounds: 2)
    let start = Date.now
    func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }
    #expect(timer.duration == 75)
    timer.toggle(at: start)
    timer.toggle(at: at(10))
    #expect(timer.elapsed(at: at(200)) == 10)
    timer.toggle(at: at(210))
    #expect(timer.advance(from: at(229), to: at(230)) == .recover)
    #expect(timer.advance(from: at(230), to: at(231)) == nil)
    #expect(timer.advance(from: at(244), to: at(245)) == .work)
    #expect(timer.advance(from: at(274), to: at(275)) == .intervalsComplete)
    #expect(!timer.running)
    #expect(timer.advance(from: at(274), to: at(275)) == nil)
    timer.toggle(at: at(300))
    #expect(timer.elapsed(at: at(315)) == 15)
    timer.reset()
    #expect(timer.elapsed(at: at(500)) == 0 && !timer.running)
}

@Test func silentTimerSkipsSuspendedCuesAndSupportsBackToBackWork() {
    var timer = SilentTimer()
    let now = Date.now
    timer.plan = TrainingInterval(work: 15, recovery: 0, rounds: 3)
    timer.toggle(at: now)
    #expect(timer.advance(from: now, to: now.addingTimeInterval(16)) == nil)
    #expect(timer.advance(from: now.addingTimeInterval(29), to: now.addingTimeInterval(30)) == .work)
    #expect(timer.advance(from: now.addingTimeInterval(30), to: now.addingTimeInterval(500)) == nil)
    #expect(!timer.running && timer.accumulated == 45)
}

@MainActor @Test func timerRequiresExplicitStartAndLeavesWorkoutAlone() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    #expect(!host.openIntervals())
    disk.connect(host)
    await host.restore()
    #expect(host.openIntervals())
    #expect(host.isPresented && !host.isActive && host.live == nil)
    #expect(!host.openSetup(lift: false))
    host.minimize()
    await host.start(TrainingLaunch(), at: .now)
    host.minimize()
    let active = try #require(host.live)
    #expect(!host.openIntervals())
    #expect(host.live?.id == active.id && !host.isPresented)
    host.reset()
}

@Test func liveMeterPersistsProfileAndCutsGaps() throws {
    var heart = TrainingHeart()
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    func at(_ seconds: Int) -> Date { date.addingTimeInterval(Double(seconds)) }
    for second in 0...600 { _ = heart.add(bpm: 165, at: at(second), maxHR: 195, restingHR: 55) }
    let strain = try #require(heart.meter?.strain)
    #expect(strain > 0)
    let data = try PropertyListEncoder().encode(heart)
    var restored = try PropertyListDecoder().decode(TrainingHeart.self, from: data)
    #expect(restored.meter?.strain == strain)
    #expect(restored.meter?.coverageSeconds == 600)
    _ = restored.add(bpm: 165, at: at(620), maxHR: 195, restingHR: 69)
    #expect(restored.meter?.coverageSeconds == 600)
    #expect(restored.meter?.restingHR == 55)
    restored.cut()
    _ = restored.add(bpm: 155, at: at(624), maxHR: 195)
    #expect(restored.meter?.coverageSeconds == 600)
    _ = restored.add(bpm: 155, at: at(625), maxHR: 195)
    #expect(restored.meter?.coverageSeconds == 601)
    heart.meter = nil
    var old = try PropertyListDecoder().decode(TrainingHeart.self, from: PropertyListEncoder().encode(heart))
    _ = old.add(bpm: 175, at: at(601), maxHR: 195)
    #expect(old.meter?.restingHR == 60 && old.meter?.strain == nil)
}

@Test func importedSetsUseOnlyUnambiguousMatches() throws {
    func imported(_ name: String, reps: Int = 8) -> TrainingSet? {
        TrainingSet.imported(exercise: name, kg: 12, reps: reps, rpe: nil, warmup: false, at: Date(), note: "")
    }
    let catalog = try #require(Movement.lookup(1))
    #expect(imported("  3/4 SIT-up ")?.exerciseID == catalog.id)
    let custom = try #require(imported("Weighted arch (left)"))
    #expect(imported("WEIGHTED   arch (left)")?.exerciseID == custom.exerciseID)
    #expect(imported("Weighted arch (right)")?.exerciseID != custom.exerciseID)
    #expect(imported("Weighted arch left")?.exerciseID != custom.exerciseID)
    #expect(imported("  ") == nil)
    #expect(imported("Weighted arch left", reps: 0) == nil)
}

@MainActor @Test func importedLiftUsesPayloadForProgressWhileLeavingScoresIntact() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    let summary = TrainingRecord(
        id: UUID(), title: "Strength", sport: "Strength", start: .now.addingTimeInterval(-30), end: .now, isLift: true)
    let set = try #require(
        TrainingSet.imported(exercise: "Cable carry", kg: 32, reps: 7, rpe: 8, warmup: false, at: summary.end, note: "")
    )
    model.configure(
        load: { await disk.read($0) }, save: { try await disk.put($0, $1) }, publish: { _ in }, complete: { _ in },
        legacyWorkouts: { [summary] in [summary] },
        loadRecorded: { [summary] id in
            guard id == summary.id else { return nil }
            var detail = summary
            detail.sets = [set]
            detail.strain = 7.8
            return detail
        })
    await model.restore()
    #expect(model.isReady)
    #expect(model.index.progress(set.exerciseID).first?.weightKg == 32)
    #expect(await model.refreshHistory())
    #expect(model.index.progress(set.exerciseID).count == 1)
    #expect(try await model.record(summary.id).strain == 7.8)
    #expect(await disk.scoreCount == 0)
}
