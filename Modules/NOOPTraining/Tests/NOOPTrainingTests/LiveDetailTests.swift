import Foundation
import Testing

@testable import NOOPTraining

private func exercise(_ name: String) -> Movement {
    Movement(name: name, muscle: "Legs", equipment: "Barbell")
}

private func entry(_ move: Movement, _ second: Double, warmup: Bool = false) -> TrainingSet {
    TrainingSet(movement: move, kg: 45, reps: 8, rpe: nil, warmup: warmup, at: plus(second))
}

@Test func liveLiftUsesWorkingSetsForTheSelectedMovement() {
    let squat = exercise("Barbell full squat")
    let routine = Routine(name: "Lower", items: [Prescription(move: squat, sets: 1)])
    var run = TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: routine)
    #expect(run.live(at: noon).detail == "Barbell full squat · Set 1 of 1")
    #expect(run.add(entry(squat, 1, warmup: true), at: plus(1)) == true)
    #expect(run.live(at: plus(1)).detail == "Barbell full squat · Set 1 of 1")
    #expect(run.add(entry(squat, 2), at: plus(2)) == true)
    #expect(run.live(at: plus(2)).detail == "Barbell full squat · 1 set done")
    var extra = entry(squat, 3)
    #expect(run.add(extra, at: plus(3)) == true)
    #expect(run.live(at: plus(3)).detail == "Barbell full squat · 2 sets done")
    extra.isWarmup = true
    run.edit(extra.id, replacing: extra)
    run.routine?.items[0].sets = 3
    #expect(run.live(at: plus(4)).detail == "Barbell full squat · Set 2 of 3")
    run.edit(extra.id, replacing: nil)
    #expect(run.live(at: plus(5)).detail == "Barbell full squat · Set 2 of 3")
}

@Test func liveLiftFinishesAllThreeSupersetMovementsBeforeRest() {
    let moves = [exercise("Squat"), exercise("Split squat"), exercise("Deadlift")]
    let routine = Routine(name: "Circuit", items: moves.map { Prescription(move: $0, sets: 2, superset: 1) })
    var run = TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: routine)
    let expected = ["Split squat · Set 1 of 2", "Deadlift · Set 1 of 2", "Squat · Set 2 of 2",
                    "Split squat · Set 2 of 2", "Deadlift · Set 2 of 2", "Deadlift · 2 sets done"]
    for i in expected.indices {
        let second = Double(i * 120)
        let date = plus(second)
        #expect(run.add(entry(moves[i % 3], second), at: date) == true)
        let live = run.live(at: date)
        #expect(live.detail == expected[i])
        #expect((live.restUntil != nil) == (i % 3 == 2))
    }
    run.selected = moves[0].id
    #expect(run.live(at: plus(650)).detail == "Squat · 2 sets done")
}

@Test func liveRestExpiryAndDetailSurviveOldDraftRestore() throws {
    let move = exercise("Lunge")
    let routine = Routine(name: "Lower", items: [Prescription(move: move, restSeconds: 60)])
    var run = TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: routine)
    #expect(run.add(entry(move, 2), at: plus(2)) == true)
    let encoded = try JSONEncoder().encode(run)
    var raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    raw.removeValue(forKey: "liftDetail")
    var restored = try JSONDecoder().decode(TrainingSession.self, from: JSONSerialization.data(withJSONObject: raw))
    restored.recoverAfterInterruption(now: plus(62))
    #expect(restored.restUntil == nil && restored.restDuration == 0)
    #expect(restored.live(at: plus(62)).detail == "Lunge · Set 2 of 3")
    #expect(restored.controlToken(at: plus(62)) != run.controlToken(at: plus(61)))
    #expect(restored.apply(.addRest, at: plus(62)) == false)
}

@Test func liveIntervalShowsPausedPhaseAndCompletionWithoutFinalRecovery() {
    var run = TrainingSession(
        sport: "Running", now: noon, maximum: 190, interval: TrainingInterval(work: 10, recovery: 5, rounds: 2))
    #expect(run.live(at: plus(9.99)).detail == "Work · 1/2")
    #expect(run.live(at: plus(10)).detail == "Recover · 1/2")
    #expect(run.apply(.pause, at: plus(13)) == true)
    #expect(run.live(at: plus(600)).detail == "Recover · 1/2")
    #expect(run.apply(.resume, at: plus(600)) == true)
    #expect(run.live(at: plus(602)).detail == "Work · 2/2")
    #expect(run.live(at: plus(612)).detail == "Intervals complete")
}

@MainActor @Test func directLiftUsesTheSameCancellableCountdownAndPreservesReviewByDefault() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    disk.connect(host)
    await host.restore()
    let routine = Routine(name: "Lower", items: [Prescription(move: exercise("Squat"))])
    let plan = TrainingPlan(date: noon, title: routine.name, remind: false, routineID: routine.id)
    let launch = TrainingLaunch(sport: "Strength", gps: false, routine: routine, plan: plan)
    host.setup(launch)
    guard case .setup(let review) = host.screen else {
        Issue.record("Normal setup bypassed review")
        return
    }
    #expect(review == launch)
    host.minimize()
    let earliest = Date().addingTimeInterval(3)
    host.setup(launch, startImmediately: true)
    guard case .countdown(let planned, let deadline) = host.screen else {
        Issue.record("Direct launch did not open countdown")
        return
    }
    #expect(planned == launch && host.isPresented && !host.isActive)
    #expect(deadline >= earliest && deadline <= Date().addingTimeInterval(3))
    host.minimize()
    await host.beginCountdownIfCurrent(deadline)
    #expect(!host.isActive && host.session == nil && !host.isPresented)
}
