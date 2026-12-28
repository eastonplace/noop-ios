import Foundation
import Testing

@testable import NOOPTraining

@MainActor @Test func actionReplayAndRestTransitionsSurviveProcessReplacement() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    let move = try #require(Movement.lookup(25))
    let routine = Routine(name: "Upper", items: [Prescription(move: move)])
    disk.connect(host)
    await host.restore()
    let start = Date.now.addingTimeInterval(-90)
    await host.start(TrainingLaunch(sport: "Strength", gps: false, routine: routine), at: start)
    let running = try #require(host.live)
    let id = running.id
    let setDate = start.addingTimeInterval(86)
    host.changeSession {
        _ = $0.add(TrainingSet(movement: move, kg: 10, reps: 8, rpe: nil, warmup: false, at: setDate), at: setDate)
    }
    let resting = try #require(host.live)
    let deadline = try #require(resting.restUntil)
    #expect(deadline == setDate.addingTimeInterval(90))
    #expect(resting.controlToken != running.controlToken)
    await #expect(throws: TrainingProblem.stale) {
        try await host.perform(.pause, sessionID: id, expected: running.controlToken)
    }
    await #expect(throws: TrainingProblem.stale) {
        try await host.perform(.addRest, sessionID: UUID(), expected: resting.controlToken)
    }
    try await host.perform(.addRest, sessionID: id, expected: resting.controlToken)
    let extended = try #require(host.live)
    #expect(extended.restUntil == deadline.addingTimeInterval(15))
    await #expect(throws: TrainingProblem.stale) {
        try await host.perform(.addRest, sessionID: id, expected: resting.controlToken)
    }
    host.ingest(bpm: 121, at: Date())
    #expect(host.live?.controlToken == extended.controlToken)
    host.reset()
    disk.connect(host)
    await host.restore()
    let restored = try #require(host.live)
    #expect(restored.restUntil == extended.restUntil && restored.controlToken == extended.controlToken)
    try await host.perform(.pause, sessionID: id, expected: restored.controlToken)
    let paused = try #require(host.live)
    #expect(paused.paused && paused.restUntil == nil)
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(host.live?.elapsed == paused.elapsed)
    #expect(host.live?.controlToken == paused.controlToken)
    await #expect(throws: TrainingProblem.stale) {
        try await host.perform(.skipRest, sessionID: id, expected: paused.controlToken)
    }
    try await host.perform(.resume, sessionID: id, expected: paused.controlToken)
    let resumed = try #require(host.live)
    #expect(resumed.controlToken != restored.controlToken)
    #expect(try #require(resumed.restUntil) >= deadline.addingTimeInterval(15))
    await #expect(throws: TrainingProblem.stale) {
        try await host.perform(.pause, sessionID: id, expected: restored.controlToken)
    }
    try await host.perform(.skipRest, sessionID: id, expected: resumed.controlToken)
    #expect(host.live?.restUntil == nil)
    host.reset()
    disk.connect(host)
    await host.restore()
    #expect(host.live?.restUntil == nil)
    #expect(host.live?.elapsed ?? 0 >= 90)
    #expect(host.session?.sets.count == 1)
    host.reset()
}

@MainActor @Test func unsuccessfulExternalCommandCanRetryFromSameScreen() async throws {
    let disk = Fixture()
    let host = TrainingModel()
    disk.connect(host)
    await host.restore()
    await host.start(TrainingLaunch(gps: false), at: .now.addingTimeInterval(-120))
    let live = try #require(host.live)
    await disk.fail(TrainingPersistence.activeKey)
    await #expect(throws: TrainingProblem.offline) {
        try await host.perform(.pause, sessionID: live.id, expected: live.controlToken)
    }
    #expect(host.live?.controlToken == live.controlToken && host.live?.paused == false)
    await disk.fail(nil)
    try await host.perform(.pause, sessionID: live.id, expected: live.controlToken)
    #expect(host.live?.paused == true)
}

@Test func restExpiryAndSuspensionUseWallTimeWithoutTicks() throws {
    let move = try #require(Movement.lookup(25))
    let routine = Routine(name: "Upper", items: [Prescription(move: move)])
    var session = TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: routine)
    let set = TrainingSet(movement: move, kg: 12, reps: 12, rpe: nil, warmup: false, at: plus(10))
    #expect(session.add(set, at: plus(10)) == true)
    let live = session.live(at: plus(15))
    #expect(session.apply(.pause, at: plus(30)) == true)
    #expect(session.live(at: plus(600)).elapsed == 30)
    #expect(session.apply(.resume, at: plus(600)) == true)
    #expect(session.live(at: plus(610)).restUntil == plus(670))
    #expect(session.live(at: plus(610)).controlToken != live.controlToken)
    let wake = session.live(at: plus(720))
    #expect(wake.elapsed == 150 && wake.restUntil == nil)
    #expect(wake.controlToken != session.live(at: plus(669)).controlToken)
    #expect(session.apply(.addRest, at: plus(720)) == false)
    #expect(session.apply(.skipRest, at: plus(720)) == false)
}
