import Foundation

public struct StepReading: Equatable, Sendable {
    public let at: Date
    public let counter: Int
    public let activityClass: Int?
    public init(at: Date, counter: Int, activityClass: Int? = nil) {
        self.at = at
        self.counter = counter
        self.activityClass = activityClass
    }
}

public enum StepCounter {
    /// Interpret 16-bit counters from a single device. An unexplained reset,
    /// contradictory second or impossible cadence breaks continuity.
    public static func steps(_ samples: [StepReading], ticksPerStep: Double = 1) -> Int? {
        guard (0.5...100).contains(ticksPerStep) else { return nil }
        var rows = samples.filter { $0.at.isTimelineDate }
        if zip(rows, rows.dropFirst()).contains(where: { $0.at > $1.at }) {
            rows.sort { $0.at < $1.at }
        }
        let hasClass = rows.contains { $0.activityClass != nil }
        var prior: StepReading?, total = 0, index = 0
        while index < rows.count {
            let observation = rows[index]
            var consistent = (0...65535).contains(observation.counter)
            var walking = !hasClass
            var excluded = false
            repeat {
                let row = rows[index]
                if row.counter != observation.counter { consistent = false }
                if let category = row.activityClass {
                    if category == 1 || category == 2 { walking = true } else { excluded = true }
                }
                index += 1
            } while index < rows.count && rows[index].at == observation.at
            guard consistent else { prior = nil; continue }
            defer { prior = observation }
            guard walking, !excluded, let previous = prior else { continue }
            let ticks = (observation.counter - previous.counter) & 0xffff
            let elapsed = observation.at.timeIntervalSince(previous.at)
            if ticks < 512, Double(ticks) <= elapsed * 4 { total += ticks }
        }
        guard total > 0 else { return nil }
        return Int((Double(total) / ticksPerStep).rounded())
    }
}

extension StrengthSet {
    /// Map a logged set to effective resistance and relative muscle recruitment.
    /// Motionless holds and cardio are deliberately left to the HR meter.
    public init(exercise: String, muscleGroup: String, equipment: String, secondaryMuscles: [String],
                weightKg: Double, reps: Int, rpe: Double?, isWarmup: Bool, bodyweightKg: Double?) {
        func key(_ name: String) -> String {
            name.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        let name = key(exercise), muscle = key(muscleGroup), gear = key(equipment)
        func matches(_ names: String...) -> Bool { names.contains { name.contains($0) } }
        let body = bodyweightKg.valid(30...250) ?? 75
        let ballast = weightKg.validResistance
        let hanging = matches("pullup", "chinup", "muscleup", "dip")
            && !matches("bench", "floor", "scapula", "legcurl")
        let push = matches("pushup")
        let seated = matches("seated", "sitting", "lying", "supine", "prone", "kneeling", "onknees", "legpress", "calfpress")
        let lower = !seated && matches("squat", "lunge", "deadlift", "stepup", "goodmorning", "clean", "snatch",
                                        "thruster", "jump", "burpee", "swing")
        let angled = gear.contains("sled") || matches("sled", "45") || (gear == "machine" && matches("hacksquat", "legpress"))
        let bodyExercise = gear.contains("bodyweight") || ["weighted", "bar", "assisted"].contains(gear)
        let single = !lower && !push && !hanging && !matches("press", "row", "dip")
            && matches("extension", "curl", "raise", "fly", "kickback", "pushdown", "abduction",
                       "adduction", "shrug", "crossover", "pecdeck")
        let upper = Self.muscleFraction(muscle) ?? 0.6
        let secondary = Set(secondaryMuscles.map(key)).subtracting([muscle]).sorted()
            .compactMap(Self.muscleFraction).reduce(0, +)
        let factor = upper * (1 + min(0.4, secondary / 10)) * (single ? 0.6 : 1)
        let kg: Double
        if matches("stretch") || ["cardio", "cardiovascularsystem"].contains(muscle)
            || (bodyExercise && matches("hold", "isometric", "plank", "deadhang", "lsit", "wallsit", "planche", "lever", "maltese")) {
            kg = 0
        } else if hanging && matches("assisted") {
            kg = max(0, body * 0.93 - ballast)
        } else if bodyExercise && hanging {
            kg = body * 0.93 + ballast
        } else if bodyExercise && push {
            let fraction: Double
            if matches("knee") { fraction = 0.49 }
            else if matches("wall") { fraction = 0.41 }
            else if matches("incline") { fraction = 0.55 }
            else if matches("decline") { fraction = 0.70 }
            else { fraction = 0.64 }
            kg = body * fraction + ballast
        } else if lower {
            kg = body * 0.77 * (angled ? 0.71 : 1) + ballast * (angled && !bodyExercise ? 0.71 : 1)
        } else if bodyExercise && gear != "weighted" {
            kg = body * 0.30 + ballast
        } else {
            kg = ballast * (angled ? 0.71 : 1)
        }
        self.init(repetitions: reps, effectiveWeightKg: weightKg.isFinite ? kg : 0,
                  massFactor: factor, rpe: rpe, warmup: isWarmup)
    }

    private static func muscleFraction(_ muscle: String) -> Double? {
        switch muscle {
        case "glutes", "quads", "quadriceps", "hamstrings", "legs", "posteriorchain": 1
        case "back", "upperback", "chest", "upperchest", "pectorals", "lats", "latissimusdorsi": 0.85
        case "calves", "soleus": 0.25
        case "biceps", "triceps", "brachialis", "forearms", "wrists", "wristflexors", "wristextensors",
             "hands", "grip", "gripmuscles", "gripposture", "shins", "ankles", "anklestabilizers", "feet",
             "core", "abs", "lowerabs", "abdominals", "obliques", "neck", "levatorscapulae",
             "sternocleidomastoid", "rotatorcuff": 0.35
        case "delts", "deltoids", "shoulders", "frontdeltoids", "sidedeltoids", "reardeltoids", "frontdelts",
             "sidedelts", "reardelts", "traps", "trapezius", "rhomboids", "lowerback", "spine",
             "adductors", "abductors", "innerthighs", "groin", "hipflexors", "serratusanterior": 0.6
        default: nil
        }
    }
}

private extension Double {
    var validResistance: Double { isFinite ? max(0, self) : 0 }
}

public struct WorkoutReport: Codable, Sendable, Equatable {
    public let strain: Double?
    public let muscularLoad: Double
    public let energyKcal: Double?
    public let zoneSeconds: [Double]
    public let recovery: PulseRecovery?
}

public struct PulseRecovery: Codable, Sendable, Equatable {
    public let endHR: Double
    /// Signed BPM drops. Negative is a rise. Never interpolate missing coverage.
    public let after1Minute, after2Minutes, after5Minutes: Double?
}

extension MetricsEngine {
    /// Input may include the recorded five minutes immediately following the
    /// workout. These samples can affect pulse recovery only.
    public static func workout(samples: [MetricSample], periods: [DateInterval],
                               profile: AthleteProfile, sets: [StrengthSet] = []) -> WorkoutReport {
        let rest = profile.restingHR.valid(30...120) ?? 60
        let maximum = profile.effectiveMaximumHR
        let energy = EnergyModel(profile: profile, maxHR: maximum, rest: rest, workout: true)
        var meter = ActivityMeter(maximumHR: maximum, restingHR: rest)
        var canonical: [DateInterval] = []
        for item in periods.sorted() where item.start.isTimelineDate && item.end.isTimelineDate && item.duration > 0 {
            if let last = canonical.last, item.start <= last.end {
                canonical[canonical.count - 1] = DateInterval(start: last.start, end: max(last.end, item.end))
            } else {
                canonical.append(item)
            }
        }
        var bySecond = [Int: Double]()
        for sample in samples {
            guard sample.at.isTimelineDate, let value = sample.heartRate.valid(30...240) else { continue }
            let t = Int(sample.at.timeIntervalSince1970)
            bySecond[t] = max(value, bySecond[t] ?? 0)
        }
        let ordered = bySecond.keys.sorted()
        var cursor = 0, calories = 0.0
        var ending: [Pulse] = []
        for period in canonical {
            meter.pause()
            let start = Int(period.start.timeIntervalSince1970.rounded(.up))
            let end = Int(period.end.timeIntervalSince1970.rounded(.up))
            while cursor < ordered.count && ordered[cursor] < start { cursor += 1 }
            var previous: Pulse?
            ending.removeAll(keepingCapacity: true)
            while cursor < ordered.count && ordered[cursor] < end {
                let key = ordered[cursor]
                cursor += 1
                guard let bpm = bySecond[key] else { continue }
                let p = Pulse(second: key, bpm: bpm)
                meter.add(p, workout: true)
                if let previous, let energy, key - previous.second <= 90 {
                    let increment = energy.basalPerSecond + energy.activeIncrement(bpm: previous.bpm)
                    calories += increment * Double(key - previous.second)
                }
                if key >= end - 300 { ending.append(p) }
                previous = p
            }
        }
        let muscular = StrengthLoad.muscular(sets: sets, bodyweightKg: profile.weightKg)
        let recovery = canonical.last.flatMap { interval -> PulseRecovery? in
            let end = Int(interval.end.timeIntervalSince1970.rounded(.up))
            return Self.recovery(ending: ending, end: end, rates: bySecond, maximum: maximum)
        }
        return WorkoutReport(strain: StrengthLoad.combined(strain: meter.strain, muscularLoad: muscular),
                             muscularLoad: muscular, energyKcal: calories > 0 ? calories : nil,
                             zoneSeconds: meter.zoneSeconds, recovery: recovery)
    }

    private static func recovery(ending: [Pulse], end: Int, rates: [Int: Double], maximum: Double) -> PulseRecovery? {
        var run = 0, eligible = false
        let threshold = maximum * 0.70
        for (a, b) in zip(ending, ending.dropFirst()) {
            let gap = b.second - a.second
            run = gap <= 10 && a.bpm >= threshold && b.bpm >= threshold ? run + gap : 0
            if run >= 120 { eligible = true; break }
        }
        let terminal = ending.filter { $0.second >= end - 30 }.map(\.bpm)
        guard eligible, terminal.count >= 3, let peak = terminal.max() else { return nil }
        func drop(after minutes: Int) -> Double? {
            let target = end + minutes * 60
            let available = ((target - 15)...(target + 15)).compactMap { rates[$0] }
            guard available.count >= 3, let middle = available.percentile(0.5) else { return nil }
            return peak - middle.rounded()
        }
        let one = drop(after: 1), two = drop(after: 2), five = drop(after: 5)
        guard one != nil || two != nil || five != nil else { return nil }
        return PulseRecovery(endHR: peak, after1Minute: one, after2Minutes: two, after5Minutes: five)
    }
}
