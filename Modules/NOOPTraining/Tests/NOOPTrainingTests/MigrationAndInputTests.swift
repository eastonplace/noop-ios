import Foundation
import Testing

@testable import NOOPTraining

@Test func liftKeyboardRequiresLoadAndAllowsExplicitBodyweight() {
    let us = Locale(identifier: "en_US")
    var draft = LiftInput()
    #expect(draft.weight.isEmpty && draft.load(locale: us) == nil)
    draft.fillLoad(0, locale: us)
    #expect(draft.weight == "0" && draft.load(locale: us) == 0)
    draft.weight = "95"
    draft.repetitions = "8"
    #expect(draft.weight == "95" && draft.load(locale: us) == 95 && draft.reps == 8)
    for invalid in ["", "-", " ", "-1", "7..5", "10001", "nil", "NaN", "9e2"] {
        draft.weight = invalid
        #expect(draft.load(locale: us) == nil)
    }
    let de = Locale(identifier: "de_DE")
    draft.fillLoad(72.5, locale: de)
    #expect(draft.weight == "72,5" && draft.load(locale: de) == 72.5)
    draft.repetitions = ""
    #expect(draft.reps == nil)
    draft.repetitions = "0"
    #expect(draft.reps == nil)
}

@MainActor @Test func legacyProposalDoesNotResumeOrWriteBeforeExplicitReview() async throws {
    let suite = "training.tests.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let id = UUID()
    let timestamp = Int(Date.now.timeIntervalSince1970) - 1500
    let metadata = Data(
        """
        {"version":5,"sessionID":"\(id)","startSec":\(timestamp),"sport":"Cycling","tailSample":{"ts":\(timestamp+1100),"bpm":100}}
        """.utf8)
    let pauses = Data(
        """
        {"sessionID":"\(id)","ledger":{"intervals":[{"start":\(timestamp+60),"end":\(timestamp+120)}],"openSince":\(timestamp+1200)}}
        """.utf8)
    defaults.set(metadata, forKey: "noop.activeWorkout.v2.metadata")
    defaults.set(pauses, forKey: "noop.activeWorkout.pause")
    let store = Fixture()
    let model = TrainingModel(legacyDefaults: defaults)
    func configure(_ allowed: Bool) {
        model.configure(
            load: { await store.read($0) }, save: { try await store.put($0, $1) }, publish: { _ in },
            complete: { try await store.complete($0) }, allowLegacyWorkoutReview: allowed)
    }
    configure(false)
    await model.restore()
    #expect(model.interrupted == nil)
    configure(true)
    await model.restore()
    let proposal = try #require(model.interrupted)
    #expect(proposal.end.timeIntervalSince(proposal.start) == 1200)
    #expect(model.live == nil && !model.isActive && !model.isPresented)
    model.reviewInterrupted()
    #expect(model.isPresented && !model.isActive)
    model.minimize()
    #expect(await store.completions == 0 && model.interrupted == proposal)
    model.reviewInterrupted()
    await model.saveManual(
        sport: proposal.sport, start: proposal.start, end: proposal.end, meters: 500, note: "", legacy: proposal)
    let saved = try #require(await store.delivered.values.first)
    #expect(saved.id != proposal.id && saved.reviewedLegacyWorkout == true)
    #expect(saved.route.isEmpty && saved.heartRate.isEmpty)
    #expect(saved.seconds == 1140 && saved.workingPeriods.count == 2)
    #expect(defaults.data(forKey: "noop.activeWorkout.v2.metadata") == metadata)
    #expect(defaults.data(forKey: "noop.activeWorkout.pause") == pauses)
    configure(true)
    await model.restore()
    #expect(model.interrupted == nil && model.live == nil)
    #expect(
        InterruptedWorkout.proposal(in: defaults, now: Date().addingTimeInterval(86_400), index: TrainingIndex()) == nil
    )
    #expect(
        InterruptedWorkout.proposal(
            in: defaults, now: Date(), index: TrainingIndex(summaries: [TrainingSummary(saved)])) == nil)
}

@Test func activeLiftMigrationKeepsRangesRestAnchorAndLog() throws {
    let move = try #require(Movement.lookup(25))
    let active = UUID()
    let plan = UUID()
    let logged = UUID()
    let data = Data(
        """
        {"schemaVersion":2,"userExercises":[],"routines":[
          {"id":"\(plan)","name":"Press","notes":"","trainingMode":"strength",
           "exerciseIDs":["\(move.id)"],"exercisePlans":[{"exerciseID":"\(move.id)","sets":"3–5",
           "reps":"6-8","rest":"1.5–2 min","targetEffort":"RPE 8","notes":"pause"}]}],
          "sessions":[],"activeSession":{"id":"\(active)","routineID":"\(plan)","title":"Running Lift","startedAt":"2026-07-12T14:00:00Z",
          "sets":[{"id":"\(logged)","exerciseID":"\(move.id)","weight":135,"reps":8,"rpe":8,"effortRated":true,"isWarmup":false,
            "completedAt":"2026-07-12T14:05:00Z","notes":""}]},
          "restTimerEndDate":"2026-07-12T14:07:00Z"}
        """.utf8)
    let (_, session, _) = try LiftUpgrade.convert(data, maxHR: 191)
    let run = try #require(session)
    #expect(run.id == active)
    #expect(run.currentItem?.sets == 5 && run.currentItem?.restSeconds == 120)
    #expect(run.sets.first?.id == logged && run.sets.first?.rpe == 8)
    #expect(run.live(at: run.start.addingTimeInterval(301)).restUntil == run.start.addingTimeInterval(420))
    #expect(run.live(at: run.start.addingTimeInterval(421)).restUntil == nil)
}

@Test func staleLiftEndsAtLastEvidenceAndPreservesUserPause() throws {
    let move = try #require(Movement.lookup(25))
    let routine = Routine(name: "Press", items: [Prescription(move: move)])
    var running = TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: routine)
    _ = running.add(TrainingSet(movement: move, kg: 40, reps: 8, rpe: 8, warmup: false, at: plus(120)), at: plus(120))
    var paused = running
    #expect(paused.apply(.pause, at: plus(138)) == true)
    var recent = running
    recent.savedAt = plus(90_000)
    recent.recoverAfterInterruption(now: plus(90_060))
    #expect(!recent.paused && recent.interruptedReview == nil)

    running.recoverAfterInterruption(now: plus(90_000))
    paused.recoverAfterInterruption(now: plus(90_000))
    #expect(running.interruptedReview == true && paused.interruptedReview == true)
    #expect(running.stoppedAt == plus(120) && running.frozenRest == nil)
    #expect(paused.stoppedAt == plus(138))
    #expect(try running.record(route: []).seconds == 120)
    #expect(try paused.record(route: []).seconds == 138)
    #expect(running.apply(.resume, at: plus(90_060)) == true)
    #expect(running.elapsed(at: plus(90_120)) == 180 && running.interruptedReview == nil)
}

@Test func warmupsDoNotConsumeWorkingSetNumbers() {
    let move = Movement(name: "Squat", muscle: "Legs", equipment: "Barbell")
    let entries = [true, true, false, true, false].map {
        TrainingSet(movement: move, kg: 20, reps: 8, rpe: nil, warmup: $0, at: Date())
    }
    let rows = LiftEntry.numbered(entries)
    #expect(rows.map(\.set.id) == entries.map(\.id))
    #expect(rows.map(\.label) == ["Warmup", "Warmup", "Set 1", "Warmup", "Set 2"])
}
