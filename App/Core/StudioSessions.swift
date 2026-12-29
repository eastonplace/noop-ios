#if targetEnvironment(simulator)
import Foundation
import NOOPTraining
import NOOPPipeline

extension SampleData {
    /// Completed days keep previews and interaction tests independent of wall time.
    /// Uses only the simulator preview store, the normal import API and the real catalogue.
    static func studioSessions(_ source: SourceSession, day: Date, offset: Int) async throws {
        if offset < 0, offset.isMultiple(of: 2) {
            let start = day.addingTimeInterval(10 * 3600 + 19 * 60)
            let slices = [(0, 2472), (770, 1430), (0, 1030), (420, 1980), (0, 1850), (1170, 1302)]
            let i = -offset / 2 - 1
            let (from, seconds) = slices[i % slices.count]
            var run = try ExampleRun.section(start: start, offset: from, seconds: seconds)
            if i.isMultiple(of: 5) && i > 0 { run.route = [] }
            run.strain = Double(seconds) / 238
            run.energyKcal = Double(seconds) * 0.18
            try await source.record(run)
            try await source.set(nil, in: "finished", for: run.id.uuidString)
            return
        }
        if [-1, -7, -11, -15, -21, -25, -29].contains(offset) {
            let start = day.addingTimeInterval(7 * 3600 + 12 * 60)
            let seconds = offset == -1 ? 2718.0 : 2772
            var lift = TrainingRecord(id: UUID(), title: "Full body", sport: "Strength", start: start,
                end: start.addingTimeInterval(seconds), averageBPM: 119, maxBPM: 151, isLift: true)
            let exercises: [(String, Double, Int, Int)] = [
                ("Barbell bench press", offset == -1 ? 155 : 145, 8, 4),
                ("Barbell bent over row", 135, 8, 4),
                ("Barbell good morning", 95, 10, 3),
                ("Dumbbell lateral raise", 20, 12, 3)
            ]
            for (name, pounds, reps, count) in exercises {
                for _ in 0..<count {
                    let time = start.addingTimeInterval(Double(lift.sets.count + 1) * 180)
                    if let work = TrainingSet.imported(exercise: name, kg: pounds * 0.45359237, reps: reps,
                                                      rpe: 8, warmup: false, at: time, note: "") {
                        lift.sets.append(work)
                    }
                }
            }
            lift.strain = offset == -1 ? 8.4 : 8.0
            lift.energyKcal = 271
            try await saveStudio(lift, to: source)
        }
        if [-1, -5, -13, -23].contains(offset) {
            let start = day.addingTimeInterval(17 * 3600 + 25 * 60)
            let duration = offset == -1 ? 1832.0 : 1970
            var sport = TrainingRecord(id: UUID(), title: "Pickleball", sport: "Pickleball", start: start,
                end: start.addingTimeInterval(duration))
            sport.strain = offset == -1 ? 3.8 : 4.2
            sport.energyKcal = 193
            try await saveStudio(sport, to: source)
        }
    }

    private static func saveStudio(_ workout: TrainingRecord, to source: SourceSession) async throws {
        var item = workout
        let step = 8
        var samples = [TrainingPulse]()
        var zones = [Double](repeating: 0, count: 6)
        for second in stride(from: 0, to: Int(item.seconds), by: step) {
            let t = Double(second)
            let rest = 97 + min(20, t / 14) + sin(t * 0.006) * 7
            let effort = max(0, sin(t / (workout.isLift ? 30 : 19))) * (workout.isLift ? 22 : 16)
            let bpm = Int(rest + effort + sin(t / 5) * 3 + cos(t / 9) * 4)
            let zone = max(0, min(5, bpm * 10 / 190 - 4))
            zones[zone] += min(Double(step), item.seconds - t)
            samples.append(TrainingPulse(date: item.start.addingTimeInterval(t), bpm: bpm, segment: 0))
        }
        item.heartRate = samples
        item.averageBPM = samples.map(\.bpm).reduce(0, +) / max(1, samples.count)
        item.maxBPM = samples.map(\.bpm).max()
        item.zoneTimes = zones
        item.zoneMaximumBPM = 190
        try await source.record(item)
        try await source.set(nil, in: "finished", for: item.id.uuidString)
    }
}
#endif
