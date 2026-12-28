import Foundation
import Testing
@testable import NOOPTraining

@MainActor @Test func interruptedReviewNeedsPhoneConfirmationBeforeExternalResume() async throws {
    struct Draft: Codable { let current: TrainingSession }
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    model.reset()
    let then = Date.now.addingTimeInterval(-90_000)
    var session = TrainingSession(sport: "Run", now: then, maximum: 190)
    let paused = session.apply(.pause, at: then.addingTimeInterval(100))
    #expect(paused)
    let saved = try PropertyListEncoder().encode(Draft(current: session))
    try await disk.put(TrainingPersistence.activeKey, saved)
    disk.connect(model)
    await model.prepareForLaunch()
    model.foreground()
    let review = try #require(model.live)
    #expect(model.isActive && review.paused && model.controllableLive == nil)
    await #expect(throws: TrainingProblem.stale) {
        try await model.perform(.resume, sessionID: review.id, expected: review.controlToken)
    }
    #expect(await disk.read(TrainingPersistence.activeKey) == saved)
    model.returnToLive()
    let allowed = try #require(model.controllableLive)
    try await model.perform(.resume, sessionID: allowed.id, expected: allowed.controlToken)
    #expect(model.controllableLive?.paused == false)
    model.reset()
}

@MainActor @Test func suspendedRestShowsCurrentTokenBeforeCueTaskRuns() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    let move = try #require(Movement.lookup(25))
    let routine = Routine(name: "Upper", items: [Prescription(move: move)])
    let start = Date.now.addingTimeInterval(-60)
    await model.start(TrainingLaunch(sport: "Strength", gps: false, routine: routine), at: start)
    let setDate = start.addingTimeInterval(57)
    model.changeSession {
        _ = $0.add(TrainingSet(movement: move, kg: 10, reps: 8, rpe: nil, warmup: false, at: setDate), at: setDate)
    }
    let resting = try #require(model.controllableLive)
    let deadline = try #require(resting.restUntil)
    let expired = try #require(model.controllableLive(at: deadline))
    #expect(expired.id == resting.id && expired.controlToken != resting.controlToken)
    #expect(expired.restUntil == nil && !expired.paused)
    #expect(model.live?.restUntil == deadline)
    await model.flush()
    model.reset()
}

@MainActor @Test func restoredReviewHasNoRadioOwnerButPausedWorkoutRetainsIt() async throws {
    struct Draft: Codable { let current: TrainingSession }
    for ending in [false, true] {
        let disk = Fixture(), model = TrainingModel()
        disk.connect(model)
        await model.restore()
        model.reset()
        let start = Date.now.addingTimeInterval(-120)
        var session = TrainingSession(sport: "Run", now: start, maximum: 190)
        _ = session.apply(.pause, at: start.addingTimeInterval(90))
        session.ending = ending
        let encoded = try PropertyListEncoder().encode(Draft(current: session))
        try await disk.put(TrainingPersistence.activeKey, encoded)
        disk.connect(model)
        await model.prepareForLaunch()
        model.background()
        model.foreground()
        #expect(model.isReady && model.isActive && model.isPresented)
        if ending {
            #expect(model.controllableLive == nil)
        } else {
            #expect(model.controllableLive?.paused == true && model.controllableLive?.id == session.id)
        }
        await model.flush()
        model.reset()
    }
}
