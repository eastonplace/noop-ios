#if targetEnvironment(simulator)
import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import NOOPPipeline
import NOOPTraining

/// Deterministic simulator-only fixtures. Exercise the identical read, chart, write and relaunch paths.
enum SampleData {
    static func prepare(_ source: SourceSession, clock: DayClock, state: String, now: Date = Date()) async throws {
        guard !["empty", "onboarding"].contains(state), state != "histories" || source.id != "past" else { return }
        let today = clock.start(of: now)
        let signals = state == "signals"
        let tag = (signals ? "signals-v1-" : state == "power" ? "power-v1-" : "v5-") + clock.key(today)
        let denseStart = Date(timeIntervalSince1970: floor(now.timeIntervalSince1970) - 90 * 60)
        // The interactive simulator can stay open for hours between builds.
        // Resume the fixture at its next minute, preserving edits and sessions
        // both on relaunch and when the preview crosses a civil day boundary.
        let withRun = state == "planned" || state == "run"
        let runDay = state == "run" && now.timeIntervalSince(today) < Double(ExampleRun.duration) ? -1 : 0
        let previous = withRun ? try await source.store.latestDay(source: source.id) : nil
        if let previous, let start = clock.start(previous.day), start <= today,
           let last = try await source.store.latestSamples(.heartRate, source: source.id).first,
           last.transport == "simulator", last.timestamp >= start {
            try await pulse(source, start: start, until: min(now, clock.shifted(start, by: 1)),
                            key: previous.day, after: last.timestamp)
        }
        if try await source.data(in: "preview", for: tag) != nil { return }
        if withRun, previous == nil { try await source.set(Data([1]), in: "preview", for: "prepare-plans") }
        if state == "power" || state == "charging" || state == "attached" {
            let cycle = (0...336).map { slot -> SensorSample in
                let minutes = (slot - 336) * 30
                let topUp = state == "charging" && slot >= 335
                let charging = (181...184).contains(slot) || topUp
                let level: Double
                if topUp { level = slot == 335 ? 57 : 68 }
                else if slot <= 180 { level = 87 - 0.37 * Double(slot) }
                else if charging { level = 20 + Double(slot - 180) * 20 }
                else if state == "attached" { level = 100 - 32 * Double(slot - 184) / 152 }
                else { level = 100 - 0.35 * Double(slot - 184) + 0.5 * sin(Double(slot) / 9) }
                return SensorSample(.battery, at: now.addingTimeInterval(Double(minutes) * 60),
                                    value: level.rounded(), tertiary: charging ? 1 : 0, transport: "event")
            }
            _ = try await source.store.ingest(SensorBatch(id: "level-" + tag, samples: cycle), for: source.token)
        }
        if state == "missed" {
            // A previous day keeps the full wake transition available regardless of test time.
            let day = clock.shifted(today, by: -1)
            let readings = (-240..<1000).map { halfMinute -> SensorSample in
                let quiet = (-120..<840).contains(halfMinute)
                let time = day.addingTimeInterval(Double(halfMinute * 30))
                return SensorSample(.heartRate, at: time, value: quiet ? 55 : 82, transport: "historical")
            }
            let batch = SensorBatch(id: tag, samples: readings)
            _ = try await source.store.ingest(batch, for: source.token)
            try await source.set(Data([1]), in: "preview", for: tag)
            return
        }
        let oldest = state == "calibrating" ? 2 : 183
        let todayKey = clock.key(today)
        let includeFitness = state == "run" || state == "studio"
        var history = [DayHistory]()
        var strains = [Date: Double]()
        let profile = AthleteProfile(age: 29, maximumHR: 191, restingHR: 52, weightKg: 73,
                                     heightCm: 178, sex: .male, waistCm: 85)
        if includeFitness, let previous, let last = clock.start(previous.day) {
            let recent = try await source.store.days(from: clock.key(clock.shifted(last, by: -83)),
                                                     through: previous.day, source: source.id)
            history = recent.compactMap { $0.history(clock: clock) }
            for day in history { strains[day.day] = day.strain }
        }
        for index in -oldest...0 {
            let date = clock.shifted(today, by: index)
            let n = Double(index)
            let key = clock.key(date)
            if let previous, key <= previous.day { continue }
            let current = index == 0
            var row = DaySummary(day: key, model: "simulator", timeZoneID: clock.calendar.timeZone.identifier,
                            recovery: current ? 84 : round(66 + 15 * cos(1.3 * n) + 13 * sin(n * 2.25)),
                            strain: (current ? 12.6 : 11.8 + 4 * cos(n * 1.97) + 1.9 * sin(n)) / 0.21,
                            sleepScore: current ? 92 : round(79 + 12 * sin(n * 1.66) + 8 * cos(n)), strainVersion: 2)
            // Two earlier low-HRV days exercise the full recovery calendar in the run demo.
            if state == "run", index == -8 { row.recovery = 32 }
            if state == "run", index == -23 { row.recovery = 29 }
            row.hrv = current ? 72 : round(64 + 7 * cos(n * 2) + 9 * sin(n * 0.87))
            row.restingHR = current ? 52 : Int(56 + 3 * sin(n * 0.74) + 3 * cos(n * 1.62))
            row.respiration = 14.3 + 0.35 * sin(n * 2.71) + 0.26 * sin(n * 1.33)
            row.steps = current ? 8462 : Int(9000 + 2400 * sin(n * 2.1) + 3500 * cos(n * 0.71))
            row.skinTemperatureDeviation = 0.27 * sin(n * 2.32) - 0.1
            row.spo2 = 97.8 + 0.8 * cos(n * 1.1)
            row.calories = current ? 1827 : round(2180 + 210 * cos(n * 2.1) + 148 * sin(n * 0.9))
            let wake = date.addingTimeInterval(7 * 3600 + 12 * 60 + 2800 * sin(n * 1.38))
            let night = sleep(ending: wake, index: index)
            if current && state == "motion" {
                let duration = Int(night.end.timeIntervalSince(night.start))
                var rows = [SensorSample]()
                let bursts = [1300, 1440, 4700, 6780, 8500, 12000, 16900, 19830, 22190, 25300, 26600]
                for second in stride(from: 0, to: duration, by: 2) where !(9500..<9980).contains(second) {
                    let t = Double(second)
                    let active = bursts.contains { second >= $0 && second - $0 < 15 + $0 % 43 }
                    let value = active ? 0.135 + 0.081 * sin(t / 54) : 0.007 + 0.004 * cos(t / 127)
                    rows.append(SensorSample(.motion, at: night.start.addingTimeInterval(t),
                                             value: value, transport: "standard"))
                }
                _ = try await source.store.ingest(SensorBatch(id: "motion-" + tag, samples: rows), for: source.token)
            }
            row.totalSleepMin = night.asleepMinutes
            row.deepMin = night.stages.filter { $0.stage == .deep }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 60 }
            row.remMin = night.stages.filter { $0.stage == .rem }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) / 60 }
            row.lightMin = (row.totalSleepMin ?? 0) - (row.deepMin ?? 0) - (row.remMin ?? 0)
            row.efficiency = (night.asleepMinutes ?? 0) * 60 / night.end.timeIntervalSince(night.start)
            row.metrics = ["target": 14.8, "stress": 1.2 + 0.29 * sin(n * 1.71) + 0.39 * sin(n * 0.86) + 0.19 * sin(n * 2.6),
                           "sleepDebt": 36 + 35 * sin(n * 0.72), "sleepNeed": 492 + 18 * sin(n),
                           "weight": 73 + 0.6 * sin(n * 0.5),
                           "bedtime": night.start.timeIntervalSince1970, "wake": wake.timeIntervalSince1970,
                           "asOf": (current ? now : wake).timeIntervalSince1970]
            if includeFitness, let day = row.history(clock: clock) {
                // Use the app's own estimators, including their real calibration periods.
                // Never substitute demo values for a missing metric in an actual library.
                let input = DayInput(day: date, timeZone: clock.calendar.timeZone, asOf: date.addingTimeInterval(1),
                                     profile: profile, samples: [], history: Array(history.suffix(7)))
                let fitness = MetricsEngine.evaluate(input).fitness
                history.append(day)
                strains[date] = day.strain
                let series = TrainingLoadSeries(through: date, calendar: clock.calendar, strains: strains)
                row.metrics["trainingLoad"] = series.current.load?.acute
                row.payload = try JSONEncoder().encode(ExampleReport(day: date, fitness: fitness, trainingLoad: series.current.load))
            }
            if current && state == "partial" {
                row = DaySummary(day: todayKey, model: "simulator", strain: 32, strainVersion: 2)
            } else {
                if state == "calibrating" { row.recovery = nil }
                try await source.store.save(try night.stored(), for: source.token)
            }
            try await source.store.save(row, for: source.token)
            if index == -1 && state == "nap" {
                // A completed prior afternoon is deterministic even on a morning test run.
                var readings = [SensorSample]()
                readings.reserveCapacity(3_600)
                for second in stride(from: 11 * 3_600, to: 16 * 3_600, by: 10) {
                    let quiet = (780..<880).contains(second / 60)
                    let time = date.addingTimeInterval(Double(second))
                    readings.append(.init(.heartRate, at: time, value: quiet ? 55 : 82, transport: "historical"))
                    readings.append(.init(.motion, at: time, value: quiet ? 0.01 : 0.2, transport: "historical"))
                }
                _ = try await source.store.ingest(SensorBatch(id: "nap-" + key, samples: readings), for: source.token)
            } else if index >= -14 {
                let through = state == "live-run" ? now.addingTimeInterval(-Double(ExampleRun.inProgress)) : now
                let cutoff = min(signals ? denseStart : through, clock.shifted(date, by: 1))
                if index == runDay, withRun {
                    // Before 00:41:12 only the dedicated run fixture uses yesterday.
                    let available = cutoff.timeIntervalSince(date) - Double(ExampleRun.duration)
                    if available >= 0 {
                        let begin = date.addingTimeInterval(min(619 * 60, max(0, floor(available / 60) - 6) * 60))
                        let samples = ExampleRun.pulses(start: begin, seconds: ExampleRun.duration)
                        try await pulse(source, start: date, until: cutoff, key: key, run: samples)
                        let record = try ExampleRun.completed(start: begin, pulses: samples)
                        let scored = try await source.enrich(record, profile: profile)
                        try await source.record(scored)
                        try await source.set(nil, in: "finished", for: record.id.uuidString)
                        if previous != nil { try await source.set(Data([1]), in: "preview", for: "refresh-run") }
                        continue
                    }
                }
                try await pulse(source, start: date, until: cutoff, key: key)
            }
            if state == "studio", index >= -30 {
                try await studioSessions(source, day: date, offset: index)
                continue
            }
            if current, state == "hybrid" {
                let finish = min(now, date.addingTimeInterval(12 * 3600))
                let start = finish.addingTimeInterval(-45 * 60)
                if start >= date {
                    var lift = TrainingRecord(id: UUID(), title: "Full body", sport: "Strength", start: start,
                        end: finish, averageBPM: 116, maxBPM: 149, isLift: true)
                    lift.sets = (0..<8).compactMap { i in
                        TrainingSet.imported(exercise: i < 4 ? "Bench press" : "Squat", kg: 55, reps: 8,
                            rpe: 8, warmup: false, at: start.addingTimeInterval(Double(i * 300)), note: "")
                    }
                    lift.strain = 8.4
                    try await source.record(lift)
                    try await source.set(nil, in: "finished", for: lift.id.uuidString)
                }
                continue
            }
            if index >= -30 && (index.isMultiple(of: 2) || (index == -1 && state == "hybrid")) &&
                !(current && (signals || withRun || state == "live-run")) {
                let begin = date.addingTimeInterval(10 * 3600 + 19 * 60)
                let stop = begin.addingTimeInterval(2472)
                if stop <= now {
                    let run = TrainingRecord(id: UUID(), title: "Morning run", sport: "Running",
                                        start: begin, end: stop, meters: 6894, averageBPM: 149, maxBPM: 174)
                    var completed = run
                    completed.strain = 10.8
                    completed.energyKcal = 442
                    completed.zoneTimes = [0, 108, 252, 1112, 831, 169]
                    try await source.record(completed)
                    try await source.set(nil, in: "finished", for: completed.id.uuidString)
                }
            }
        }
        if signals { try await linkedSignals(source, start: denseStart, tag: tag) }
        try await source.set(Data([1]), in: "preview", for: tag)
    }

    private struct ExampleReport: Encodable {
        var day: Date
        var modelID = "simulator"
        var fitness: FitnessEstimate?
        var trainingLoad: TrainingLoad?
    }

    @MainActor static func prepareTraining(_ model: TrainingModel, source: SourceSession, state: String,
                                           day: Date, clock: DayClock) async throws {
        await model.restore()
        guard model.isReady else { return }
        if state == "hybrid" {
            await model.prepareHybridWeek(day, calendar: clock.calendar)
        } else if state == "live-run" {
            let id: UUID
            if let data = try await source.data(in: "preview", for: "active-run") {
                // Respect a paused draft, a completed save or an explicit discard.
                id = try JSONDecoder().decode(UUID.self, from: data)
                guard model.live?.id == id else { return }
            } else {
                guard model.canRefreshHistory else { return }
                let start = Date(timeIntervalSince1970: floor(Date().timeIntervalSince1970) - Double(ExampleRun.inProgress))
                let samples = ExampleRun.pulses(start: start, seconds: ExampleRun.inProgress)
                try await savePulse(samples, in: source)
                id = try await ExampleRun.start(on: model, at: start, pulses: samples)
                try await source.set(JSONEncoder().encode(id), in: "preview", for: "active-run")
            }
            ExampleRun.play(on: model, id: id) { point in try await savePulse([point], in: source) }
        } else if model.canRefreshHistory {
            if try await source.data(in: "preview", for: "prepare-plans") != nil {
                await model.prepareExampleDay(day, calendar: clock.calendar)
                try await source.set(nil, in: "preview", for: "prepare-plans")
            }
            if try await source.data(in: "preview", for: "refresh-run") != nil, await model.refreshHistory() {
                try await source.set(nil, in: "preview", for: "refresh-run")
            }
        }
    }

    private static func savePulse(_ pulses: [TrainingPulse], in source: SourceSession) async throws {
        guard let first = pulses.first else { return }
        let samples = pulses.map { SensorSample(.heartRate, at: $0.date, value: Double($0.bpm), transport: "simulator") }
        let batch = SensorBatch(id: "live-run-\(first.date.timeIntervalSince1970)", samples: samples)
        let receipt = try await source.store.ingest(batch, for: source.token)
        try await source.store.markAnalyzed([receipt], for: source.token)
    }

    /// One second of pulse and motion per timestamp. A separate millisecond
    /// clock places individual beats, including multiple beats in one second.
    private static func linkedSignals(_ source: SourceSession, start: Date, tag: String) async throws {
        let duration = 90 * 60
        let finish = duration - 100
        let run = (finish - 26 * 60)..<finish
        let gap = (duration - 240)..<(duration - 215)
        var pulse = 72.0
        var nextBeat = 0, beatIndex = 0, total = 0, count = 0, peak = 0
        var rows = [SensorSample]()
        rows.reserveCapacity(duration * 4)
        for i in 0..<duration {
            let t = Double(i)
            let walking = (710..<1340).contains(i) || (2530..<2830).contains(i)
            let active = run.contains(i)
            let fast = active && (i - run.lowerBound) % 240 < 120
            let target = active ? (fast ? 157.0 : 121.0) : (walking ? 102.0 : 73.0)
            pulse += (target - pulse) / (target > pulse ? 24 : 35)
            let variation = 3.2 * sin(t * 0.069) + 1.8 * cos(t * 0.161) + 1.2 * sin(t * 0.93)
            let bpm = Int((pulse + variation).rounded())
            let intensity = active ? (fast ? 0.48 : 0.25) : (walking ? 0.13 : 0.018)
            let motion = intensity * (1 + 0.28 * sin(t * 1.6) + 0.18 * cos(t * 0.4))
            let stamp = start.addingTimeInterval(t)
            let observed = !gap.contains(i)
            if observed {
                rows.append(.init(.heartRate, at: stamp, value: Double(bpm), transport: "simulator"))
                rows.append(.init(.motion, at: stamp, value: motion, transport: "simulator"))
                if active { total += bpm; count += 1; peak = max(peak, bpm) }
            }
            var ordinal = 0
            while nextBeat < (i + 1) * 1000 {
                let jitter = (active ? 7.0 : 27.0) * sin(Double(beatIndex) * 1.32)
                let interval = Int((60_000 / Double(bpm) + jitter).rounded())
                if observed {
                    rows.append(.init(.rr, at: stamp, value: Double(interval), ordinal: ordinal, transport: "simulator"))
                }
                nextBeat += interval
                beatIndex += 1
                ordinal += 1
            }
        }
        let batch = SensorBatch(id: tag + "-\(Int(start.timeIntervalSince1970))", samples: rows)
        let receipt = try await source.store.ingest(batch, for: source.token)
        try await source.store.markAnalyzed([receipt], for: source.token)
        let suffix = String(format: "%012lld", Int64(start.timeIntervalSince1970))
        guard let id = UUID(uuidString: "9BB70101-1953-457D-BEA4-" + suffix) else {
            throw StorageError.invalid("signal fixture date")
        }
        let exercise = TrainingRecord(id: id, title: "Running intervals", sport: "Running",
            start: start.addingTimeInterval(Double(run.lowerBound)), end: start.addingTimeInterval(Double(finish)),
            averageBPM: Int((Double(total) / Double(count)).rounded()), maxBPM: peak)
        try await source.record(exercise)
        try await source.set(nil, in: "finished", for: exercise.id.uuidString)
    }

    private static func sleep(ending: Date, index: Int) -> SleepWindow {
        typealias Phase = StageInterval.Stage
        let pattern: [(Phase, Int)] = [
            (.light, 24), (.deep, 42), (.light, 24), (.rem, 11), (.awake, 4),
            (.light, 19), (.deep, 32), (.light, 21), (.rem, 22), (.light, 17),
            (.deep, 22), (.light, 32), (.rem, 27), (.awake, 9), (.light, 21),
            (.deep, 8), (.light, 31), (.rem, 35), (.awake, 6), (.light, 26), (.rem, 17), (.light, 7)
        ]
        let scale = index == 0 ? 1.0 : 0.94 + 0.09 * sin(Double(index) * 1.66)
        var cursor = ending
        var intervals = [StageInterval]()
        var asleep = 0.0
        for (phase, number) in pattern.reversed() {
            let length = (Double(number) * scale).rounded()
            let start = cursor.addingTimeInterval(-length * 60)
            intervals.append(StageInterval(start: start, end: cursor, stage: phase))
            cursor = start
            if phase != .awake { asleep += length }
        }
        return SleepWindow(start: cursor, end: ending, stages: intervals.reversed(), asleepMinutes: asleep)
    }

    private static func pulse(_ source: SourceSession, start: Date, until end: Date, key: String, after last: Date? = nil,
                              run: [TrainingPulse] = []) async throws {
        var rows = [SensorSample]()
        let first = last.map { (Int($0.timeIntervalSince(start)) / 60 + 1) * 60 } ?? 0
        for stamp in stride(from: first, to: Int(end.timeIntervalSince(start)), by: 60) {
            let minute = Double(stamp / 60)
            let t = start.addingTimeInterval(Double(stamp))
            let h = minute / 60
            let noise = sin(minute * 11.78) + cos(minute * 9.17) + sin(minute * 0.38) * 0.68
            var value = (h < 7.16 || h > 23.2) ? 54 + 3 * noise : 77 + 5.5 * noise + 6 * sin(h * 3.8)
            if let begin = run.first?.date, let finish = run.last?.date {
                if (begin...finish).contains(t) { continue }
                if t > finish { value += 61 * exp(-t.timeIntervalSince(finish) / 145) }
            } else if (619...660).contains(minute) {
                value = 105 + min(53, 3.7 * (minute - 619)) + 6 * noise
            } else if (661...679).contains(minute) { value += 61 * exp(-(minute - 661) / 7) }
            for when in [453.0, 538, 757, 834, 938, 1110, 1292] {
                value += 30 * exp(-pow((minute - when) / 10, 2))
            }
            rows.append(SensorSample(.heartRate, at: t, value: value.rounded(), transport: "simulator"))
        }
        if !run.isEmpty {
            rows += run.map { SensorSample(.heartRate, at: $0.date, value: Double($0.bpm), transport: "simulator") }
            rows.sort { $0.timestamp < $1.timestamp }
        }
        guard !rows.isEmpty else { return }
        let batch = SensorBatch(id: "preview-\(key)-\(first)-\(rows.count)", samples: rows)
        let receipt = try await source.store.ingest(batch, for: source.token)
        try await source.store.markAnalyzed([receipt], for: source.token)
    }
}
#endif
