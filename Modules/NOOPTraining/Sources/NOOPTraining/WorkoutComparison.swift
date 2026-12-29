import Foundation

/// Read-only summaries. A later session never changes the personal record
/// reported for the selected date. No history, route or sensor files are loaded.
struct WorkoutComparison: Sendable {
    let current: TrainingSummary
    let earlier: [TrainingSummary]
    let suggested: UUID?
    let records: [Performance]

    static func load(_ record: TrainingRecord, index: TrainingIndex) async throws -> Self {
        let current = TrainingSummary(record)
        let moves = Set(current.performance.map(\.exerciseID))
        var previous: [UUID: Double] = [:]
        var earlier: [TrainingSummary] = []
        var nearest: UUID?
        let sport = current.discipline
        for (i, row) in index.summaries.enumerated() {
            if i.isMultiple(of: 128) { try Task.checkCancellation() }
            guard row.id != current.id, row.end <= current.start, row.start < current.start,
                  row.seconds > 0, row.isLift == current.isLift, row.discipline == sport else { continue }
            earlier.append(row)
            if current.isLift {
                var matches = false
                for movement in row.performance where moves.contains(movement.exerciseID) {
                    previous[movement.exerciseID] = max(previous[movement.exerciseID] ?? 0, movement.weightKg)
                    matches = true
                }
                if nearest == nil && matches { nearest = row.id }
            } else if nearest == nil {
                if current.meters > 0 {
                    if abs(row.meters - current.meters) <= current.meters * 0.15 { nearest = row.id }
                } else if abs(row.seconds - current.seconds) <= current.seconds * 0.2 {
                    nearest = row.id
                }
            }
        }
        let records = current.performance.filter { move in
            guard let prior = previous[move.exerciseID] else { return false }
            return prior > 0 && move.weightKg > prior + 0.001
        }.sorted { $0.name < $1.name }
        return Self(current: current, earlier: earlier, suggested: nearest ?? earlier.first?.id, records: records)
    }
}

extension TrainingSummary {
    /// Running outdoors, treadmill sessions and other sports remain distinct.
    var discipline: String {
        if isLift { return "lift" }
        let value = sport.lowercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "_" }
        if ["run", "running", "outdoorrun", "outdoorrunning", "trailrun", "trailrunning"].contains(value) {
            return "run"
        }
        return value
    }
}

struct LiftBreakdown: Sendable {
    enum Group: String, CaseIterable, Sendable {
        case chest = "Chest", back = "Back", shoulders = "Shoulders", biceps = "Biceps", triceps = "Triceps"
        case forearms = "Forearms", core = "Core", quads = "Quads", hamstrings = "Hamstrings"
        case glutes = "Glutes", calves = "Calves", other = "Other"

        init(_ muscle: String, exercise: String) {
            switch muscle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "pectorals", "pecs", "chest": self = .chest
            case "upper back", "lower back", "back", "lats", "traps", "spine", "levator scapulae": self = .back
            case "shoulders", "delts", "deltoids": self = .shoulders
            case "biceps": self = .biceps
            case "triceps": self = .triceps
            case "forearms": self = .forearms
            case "core", "abs", "abdominals", "obliques", "serratus anterior": self = .core
            case "quads", "quadriceps": self = .quads
            case "hamstrings": self = .hamstrings
            case "glutes": self = .glutes
            case "calves": self = .calves
            case "other", "":
                // Old imports sometimes stored only a basic exercise name.
                switch exercise.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                case "bench press", "barbell bench press", "push up", "push-up": self = .chest
                case "squat", "back squat", "front squat": self = .quads
                case "pull-up", "pull up", "lat pulldown": self = .back
                case "shoulder press", "overhead press": self = .shoulders
                case "bicep curl", "biceps curl": self = .biceps
                default: self = .other
                }
            default: self = .other
            }
        }
    }

    let groups: [Group]
    let sets: [Group: Int]
    let total: Int
    let exercises: [Group: [String]]

    init(_ entries: [TrainingSet]) {
        var sets: [Group: Int] = [:], exercises: [Group: [String]] = [:]
        var seen: Set<UUID> = []
        for set in entries where !set.isWarmup {
            let group = Group(set.muscleGroup, exercise: set.exercise)
            sets[group, default: 0] += 1
            if seen.insert(set.exerciseID).inserted { exercises[group, default: []].append(set.exercise) }
        }
        self.exercises = exercises
        self.sets = sets
        total = sets.values.reduce(0, +)
        groups = Group.allCases.filter { sets[$0] != nil }.sorted { (sets[$0] ?? 0) > (sets[$1] ?? 0) }
    }
}

extension TrainingSummary {
    func caption(units: Units) -> String {
        let elapsed = Units.clock(seconds)
        if isLift {
            let volume = units.weight(volumeKg).formatted(.number.precision(.fractionLength(0)))
            return "\(sets) \(sets == 1 ? "set" : "sets") · \(volume) \(units.weightUnit) · \(elapsed)"
        }
        if meters >= 10 { return "\(units.distance(meters)) \(units.distanceUnit) · \(elapsed)" }
        return elapsed
    }
}

extension WorkoutComparison {
    struct Line {
        let name, first, second, difference: String
        let firstWidth, secondWidth: Double

        init(_ name: String, _ a: Double, _ b: Double, _ format: (Double) -> String) {
            self.name = name
            first = format(a)
            second = format(b)
            difference = first == second ? "Same" : (a > b ? "+" : "−") + format(abs(a - b))
            let scale = max(1e-6, a, b)
            firstWidth = a / scale
            secondWidth = b / scale
        }
    }

    static func lines(_ a: TrainingSummary, _ b: TrainingSummary, units: Units) -> [Line] {
        var result: [Line] = []
        let integer = { (n: Double) in n.formatted(.number.precision(.fractionLength(0))) }
        if a.isLift {
            result.append(Line("Volume · \(units.weightUnit)", units.weight(a.volumeKg).rounded(),
                               units.weight(b.volumeKg).rounded(), integer))
            result.append(Line("Sets", Double(a.sets), Double(b.sets), integer))
        } else if min(a.meters, b.meters) >= 10 {
            result.append(Line("Distance · \(units.distanceUnit)", (a.meters / units.unitMeters * 100).rounded(),
                               (b.meters / units.unitMeters * 100).rounded()) {
                ($0 / 100).formatted(.number.precision(.fractionLength(2)))
            })
            result.append(Line("Avg pace /\(units.distanceUnit)", (a.seconds * units.unitMeters / a.meters).rounded(),
                               (b.seconds * units.unitMeters / b.meters).rounded(), Units.clock))
        }
        result.append(Line("Active time", a.seconds.rounded(.down), b.seconds.rounded(.down), Units.clock))
        if let first = a.averageBPM, let second = b.averageBPM {
            result.append(Line("Average BPM", Double(first), Double(second), integer))
        }
        if let first = a.strain, let second = b.strain {
            let factor = units.strain100 ? 100.0 / 21 : 10
            result.append(Line("Strain", (first * factor).rounded(), (second * factor).rounded()) {
                units.strain($0 / factor)
            })
        }
        return result
    }
}
