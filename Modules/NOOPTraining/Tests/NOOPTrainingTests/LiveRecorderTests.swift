import Foundation
import Testing

@testable import NOOPTraining

@Test func interruptedRunKeepsLastLapWithoutGPSOrHeartRate() throws {
    var run = TrainingSession(sport: "Running", now: noon, maximum: 190)
    run.laps = [60, 180]
    run.recoverAfterInterruption(now: plus(100_000))
    #expect(run.paused && run.interruptedReview == true)
    #expect(run.activeSeconds == 180)
    let record = try run.record(route: [])
    #expect(record.laps == [60, 180])
    #expect(record.end == plus(180))
}

@MainActor @Test(arguments: [false, true])
func repeatedRestoreKeepsEvidenceWithoutResurrectingSensors(gps: Bool) async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    await model.start(TrainingLaunch(gps: gps), at: noon)
    if gps {
        for index in 0..<TrainingTrack.blockSize {
            let t = Double(index)
            model.ingest(point: fix(t, t * 0.00002), now: plus(t))
        }
    } else {
        // The final pulse isn't in the ten-second graph.
        model.ingest(bpm: 120, at: plus(250))
        model.ingest(bpm: 125, at: plus(255))
    }
    await model.flush()
    model.reset()
    disk.connect(model)
    await model.restore()
    let active = try #require(model.session)
    #expect(!active.paused && active.track.last == nil && active.heart.previous == nil)
    if gps { #expect(active.track.blocks == 1 && active.track.tail.isEmpty) }
    model.minimize()
    await model.flush()
    model.reset()
    struct Draft: Decodable { var current: TrainingSession }
    let data = try #require(await disk.read(TrainingPersistence.activeKey))
    var restored = try PropertyListDecoder().decode(Draft.self, from: data).current
    restored.recoverAfterInterruption(now: Date.now.addingTimeInterval(90_000))
    #expect(restored.interruptedReview == true && restored.paused)
    #expect(restored.activeSeconds == 255 && restored.stoppedAt == plus(255))
    #expect(restored.track.last == nil && restored.heart.fresh(at: plus(256)) == nil)
}

@Test func interruptedRunConvertsOnlyActiveLapTimeToWallTime() throws {
    var run = TrainingSession(sport: "Running", now: noon, maximum: 190)
    run.laps = [60]
    #expect(run.apply(.pause, at: plus(80)) == true)
    #expect(run.apply(.resume, at: plus(200)) == true)
    var noNewLap = run
    noNewLap.recoverAfterInterruption(now: plus(100_000))
    #expect(noNewLap.activeSeconds == 80)
    run.laps.append(130)
    run.recoverAfterInterruption(now: plus(100_000))
    #expect(run.stoppedAt == plus(250))
    #expect(run.activeSeconds == 130)
    let record = try run.record(route: [])
    #expect(record.workingPeriods == [DateInterval(start: noon, end: plus(80)),
                                      DateInterval(start: plus(200), end: plus(250))])
}

@Test func liveRunKeepsDistanceAndDropsPaceWhenGPSGoesSilent() {
    var run = TrainingSession(sport: "Running", now: noon, maximum: 190, gps: true)
    let units = Units(metric: true)
    func readings(_ seconds: Double, message: String? = nil) -> LiveRouteReadings {
        LiveRouteReadings(session: run, units: units, message: message, now: plus(seconds))
    }
    let waiting = readings(0)
    #expect(waiting.status == "Waiting for a GPS fix…")
    #expect(waiting.distance == "—" && waiting.pace == "—")
    let denied = "Route unavailable. Allow location in Settings to record GPS."
    #expect(readings(5, message: denied).status == denied)
    run.track.last = fix(270, 0)
    #expect(readings(270).distance == units.distance(0))
    #expect(readings(270).pace == "—")
    run.track.meters = 1000
    let current = readings(300)
    #expect(current.status == "GPS · ±4 m")
    #expect(current.pace == "5:00")
    #expect(readings(300, message: denied).pace == "—")
    let stale = readings(300.1)
    #expect(stale.status == "No recent GPS point")
    #expect(stale.distance == units.distance(1000))
    #expect(stale.pace == "—")
    run.gps = false
    let off = readings(300, message: denied)
    #expect(off.status == "GPS off")
    #expect(off.distance == "—" && off.pace == "—")
}

@Test func liveRunPauseFreezesTotalsAndResumeRequiresNewSignals() {
    var run = TrainingSession(sport: "Running", now: noon, maximum: 190, gps: true)
    let units = Units(metric: false)
    run.track.meters = units.unitMeters
    run.track.last = fix(539, 0)
    #expect(run.heart.add(bpm: 130, at: plus(539), maxHR: 190) == true)
    #expect(run.apply(.pause, at: plus(540)) == true)
    let paused = LiveRouteReadings(session: run, units: units, message: nil, now: plus(600))
    #expect(paused.status == "GPS paused")
    #expect(paused.pace == "9:00")
    #expect(run.apply(.resume, at: plus(542)) == true)
    #expect(run.heart.fresh(at: plus(542)) == nil)
    let waiting = LiveRouteReadings(session: run, units: units, message: nil, now: plus(542))
    #expect(waiting.distance == paused.distance)
    #expect(waiting.status == "Waiting for a GPS fix…")
    #expect(waiting.pace == "—")
    run.track.last = fix(545, 0)
    let active = LiveRouteReadings(session: run, units: units, message: nil, now: plus(545))
    #expect(active.status == "GPS · ±13 ft")
    #expect(active.pace == "9:03")
}

@MainActor @Test func liveRunIgnoresDuplicateActionsAndSavesOneRecord() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    await model.start(TrainingLaunch(sport: "Running", gps: false), at: noon)
    let id = try #require(model.session?.id)
    #expect(model.showsRecorder(id))
    #expect(!model.showsRecorder(UUID()))
    model.markLap(at: plus(15))
    model.markLap(at: plus(15.2))
    model.minimize()
    #expect(!model.showsRecorder(id))
    model.minimize()
    #expect(!model.isPresented)
    model.openSession()
    #expect(model.showsRecorder(id))
    model.apply(.pause, id: id, at: plus(20))
    model.apply(.pause, id: id, at: plus(30))
    model.review()
    #expect(!model.showsRecorder(id))
    model.review()
    model.returnToLive()
    model.apply(.resume, id: id, at: plus(120))
    model.apply(.resume, id: id, at: plus(125))
    model.apply(.pause, id: id, at: plus(150))
    model.review()
    await model.finish(title: "Run", note: "", effort: nil)
    await model.finish(title: "Run", note: "", effort: nil)
    #expect(await disk.completions == 1)
    let record = try #require(await disk.delivered[id])
    #expect(record.seconds == 50)
    #expect(record.laps == [15])
}

@MainActor @Test func rapidRunPauseAndResumeRejectEarlierControlVersions() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    await model.start(TrainingLaunch(gps: false), at: Date().addingTimeInterval(-90))
    let first = try #require(model.controllableLive)
    try await model.perform(.pause, sessionID: first.id, expected: first.controlToken)
    let paused = try #require(model.controllableLive)
    try await model.perform(.resume, sessionID: first.id, expected: paused.controlToken)
    let resumed = try #require(model.controllableLive)
    await #expect(throws: TrainingProblem.stale) {
        try await model.perform(.pause, sessionID: first.id, expected: first.controlToken)
    }
    try await model.perform(.pause, sessionID: first.id, expected: resumed.controlToken)
    await #expect(throws: TrainingProblem.stale) {
        try await model.perform(.resume, sessionID: first.id, expected: paused.controlToken)
    }
    #expect(model.controllableLive?.paused == true)
    #expect(model.session?.periods.count == 2)
}
