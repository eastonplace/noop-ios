import Foundation
import Testing

@testable import NOOPTraining

let noon = Date(timeIntervalSince1970: 1_785_200_000)
func plus(_ seconds: Double) -> Date { noon.addingTimeInterval(seconds) }
func fix(_ seconds: Double, _ lon: Double, accuracy: Double = 4, altitude: Double? = 65) -> TrainingPoint {
    TrainingPoint(
        date: plus(seconds), latitude: 0, longitude: lon, altitude: altitude, accuracy: accuracy, verticalAccuracy: 5)
}

@Test func pauseIsIdempotentAndGapsNeverCount() throws {
    var session = TrainingSession(sport: "Running", now: noon, maximum: 190, gps: true)
    #expect(session.apply(.resume, at: plus(3)) == false)
    #expect(session.apply(.pause, at: plus(-1)) == false)
    #expect(session.apply(.pause, at: plus(30)) == true)
    #expect(session.apply(.pause, at: plus(60)) == false)
    #expect(session.elapsed(at: plus(120)) == 30)
    #expect(session.apply(.resume, at: plus(29)) == false)
    #expect(session.apply(.resume, at: plus(120)) == true)
    #expect(session.elapsed(at: plus(135)) == 45)
    #expect(session.apply(.pause, at: plus(150)) == true)
    let finished = try session.record(route: [])
    #expect(finished.start == noon)
    #expect(finished.end == plus(150))
    #expect(finished.seconds == 60)
    #expect(finished.workingPeriods == [.init(start: noon, end: plus(30)), .init(start: plus(120), end: plus(150))])
    #expect(finished.averageBPM == nil && finished.maxBPM == nil)
    #expect(finished.energyKcal == nil && finished.strain == nil)
}

@Test func liveReadingsRejectTimeTravelAndDoNotInterpolate() {
    var heart = TrainingHeart()
    #expect(heart.add(bpm: 0, at: noon, maxHR: 200) == false)
    #expect(heart.add(bpm: 100, at: noon, maxHR: 200) == true)
    #expect(heart.add(bpm: 130, at: noon, maxHR: 200) == false)
    #expect(heart.add(bpm: 130, at: plus(-2), maxHR: 200) == false)
    #expect(heart.add(bpm: 140, at: plus(8), maxHR: 200) == true)
    #expect(heart.fresh(at: plus(16))?.bpm == 140)
    #expect(heart.fresh(at: plus(16.1)) == nil)
    #expect(heart.add(bpm: 180, at: plus(17), maxHR: 200) == true)
    #expect(heart.graph.last?.segment == 1)
    #expect(heart.average == 140)
    #expect(heart.zoneTimes == [0, 8, 0, 0, 0, 0])
    #expect([99, 100, 120, 140, 160, 180, 200].map { TrainingHeart.zone($0, maxHR: 200) } == [0, 1, 2, 3, 4, 5, 5])
    heart.cut()
    #expect(heart.fresh(at: plus(17)) == nil)
}

@Test func intervalsExcludeFinalRecovery() {
    let plan = TrainingInterval(work: 40, recovery: 20, rounds: 3)
    #expect(plan.phase(at: 39.8)?.remaining == 1)
    #expect(plan.phase(at: 40)?.title == "Recover")
    #expect(plan.phase(at: 60)?.round == 2)
    #expect(plan.phase(at: 159)?.remaining == 1)
    #expect(plan.phase(at: 160) == nil)
    #expect(plan.phase(at: .nan) == nil)
    #expect(TrainingInterval(work: 10, recovery: 0, rounds: 2).phase(at: 10)?.round == 2)
}

@Test func gpsRejectsSpikesAndPreservesSegments() throws {
    var track = TrainingTrack()
    #expect(track.accept(fix(0, 0, accuracy: 51), sport: "Running") == false)
    #expect(track.accept(fix(0, .infinity), sport: "Running") == false)
    #expect(track.accept(fix(0, 0), sport: "Running") == true)
    #expect(track.accept(fix(0, 0.00001), sport: "Running") == false)
    #expect(track.accept(fix(1, 0.000001), sport: "Running") == false)
    #expect(track.accept(fix(2, 0.0003), sport: "Running") == false)
    #expect(track.accept(fix(3, 0.00009), sport: "Running") == true)
    #expect(abs(track.meters - 10) < 0.1)
    track.cut()
    #expect(track.accept(fix(6, 4), sport: "Running") == true)
    #expect(abs(track.meters - 10) < 0.1)
    #expect(track.accept(fix(200, 8), sport: "Running") == true)
    #expect(track.tail.map(\.segment) == [0, 0, 1, 2])
    #expect(track.accept(fix(202, 8.00032), sport: "Cycling") == true)
    #expect(track.meters < 46)
    #expect(track.accept(fix(204, 8.00065, altitude: .nan), sport: "Cycling") == true)
    #expect(try #require(track.tail.last).altitude == nil)
}

@Test func catalogAndStarterBankAreUsable() throws {
    #expect(Movement.catalog.count == 1324)
    #expect(Movement.byID.count == Movement.catalog.count)
    #expect(Movement.lookup(25)?.name.lowercased() == "barbell bench press")
    #expect(Set(Movement.catalog.compactMap(\.image)).count == 1324)
    #expect(Routine.starter.allSatisfy { $0.items.count >= 3 })
}

@Test func supersetsWarmupsAndRestTimer() throws {
    let a = try #require(Movement.lookup(25))
    let b = try #require(Movement.lookup(27))
    let routine = Routine(
        name: "Upper",
        items: [Prescription(move: a, sets: 1, superset: 1), Prescription(move: b, sets: 1, superset: 1)])
    var run = TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: routine)
    let warm = TrainingSet(movement: a, kg: 10, reps: 6, rpe: nil, warmup: true, at: plus(1))
    #expect(run.add(warm, at: plus(1)) == true)
    #expect(run.add(warm, at: plus(2)) == false)
    #expect(run.completedMoves.isEmpty)
    #expect(run.restUntil == plus(61))
    #expect(run.apply(.skipRest, at: plus(3)) == true)
    #expect(run.apply(.skipRest, at: plus(4)) == false)
    var one = TrainingSet(movement: a, kg: 40, reps: 0, rpe: 8, warmup: false, at: plus(10))
    #expect(run.add(one, at: plus(10)) == false)
    one.reps = 10
    #expect(run.add(one, at: plus(10)) == true)
    #expect(run.selected == b.id && run.restUntil == nil)
    let two = TrainingSet(movement: b, kg: 32, reps: 10, rpe: nil, warmup: false, at: plus(20))
    #expect(run.add(two, at: plus(20)) == true)
    #expect(run.apply(.addRest, at: plus(25)) == true)
    #expect(run.restUntil == plus(125))
    #expect(run.apply(.pause, at: plus(30)) == true)
    #expect(run.restUntil == nil && run.frozenRest == 95)
    #expect(run.apply(.addRest, at: plus(32)) == false)
    #expect(run.apply(.resume, at: plus(80)) == true)
    #expect(run.restUntil == plus(175))
    #expect(run.apply(.pause, at: plus(120)) == true)
    let record = try run.record(route: [])
    #expect(record.volumeKg == 780)
    #expect(record.seconds == 70)
    #expect(record.routineID == routine.id)
    #expect(TrainingSummary(record).performance.count == 2)
    run.edit(two.id, replacing: nil)
    #expect(run.selected == b.id && run.completedMoves == [a.id])
    #expect(run.frozenRest == nil)
}

@Test func plateMathFindsAnExactLoadWhereGreedyFails() {
    let pounds = PlateLoad(target: 185, bar: 45, metric: false, available: [45, 35, 20])
    #expect(pounds?.plates == [35, 35])
    #expect(pounds?.total == 185)
    #expect(PlateLoad(target: 100, bar: 20, metric: true)?.remainder == 0)
    #expect(PlateLoad(target: 101, bar: 20, metric: true)?.remainder == 1)
    #expect(PlateLoad(target: 30, bar: 45, metric: false) == nil)
    #expect(PlateLoad(target: .nan, bar: 45, metric: false) == nil)
    #expect(PlateLoad(target: 225, bar: 45, metric: false, available: [])?.plates.isEmpty == true)
    let metric = Units(metric: true)
    let us = Units(metric: false)
    #expect(abs(us.kilograms(100) - 45.359237) < 1e-7)
    #expect(us.pace(meters: 1609.344, seconds: 480) == "8:00")
    #expect(metric.pace(meters: 1000, seconds: 300) == "5:00")
}

@Test func progressNeverRecommendsWeightFromUnratedOrIncompleteSets() throws {
    let move = try #require(Movement.lookup(25))
    let prescription = Prescription(move: move, sets: 3, reps: "8-10")
    var record = TrainingRecord(
        id: UUID(), title: "Press", sport: "Strength", start: noon, end: plus(900), isLift: true)
    for n in 1...3 {
        let date = plus(Double(n) * 120)
        record.sets.append(TrainingSet(movement: move, kg: 45, reps: 10, rpe: 8, warmup: false, at: date))
        let load = TrainingSummary(record).performance.first?.proposedLoad(for: prescription, metric: true)
        #expect(load == (n == 3 ? 47.5 : nil))
    }
    record.sets[1].rpe = nil
    #expect(TrainingSummary(record).performance.first?.proposedLoad(for: prescription, metric: true) == nil)
}

@Test func displayScaleDoesNotChangeRecordedStrain() {
    let native = Units(metric: false)
    let percent = Units(metric: true, strain100: true)
    #expect(native.strain(10.5) == 10.5.formatted(.number.precision(.fractionLength(1))))
    #expect(percent.strain(10.5) == "50")
    #expect(percent.strain(21) == "100")
}
