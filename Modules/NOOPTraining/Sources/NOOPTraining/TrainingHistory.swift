import Foundation

struct TrainingIndex: Codable, Sendable, Equatable {
    var version = 1
    var routines: [Routine] = []
    var exercises: [Movement] = []
    var plans: [TrainingPlan] = []
    var summaries: [TrainingSummary] = []
    var imported: [UUID: Int]?
    var completeWorkoutScan: Bool?
    var reviewedLegacyID: UUID?
    var restSeconds = 90
    var haptics = true

    func validated() throws -> Self {
        guard version == 1, (0...1200).contains(restSeconds),
            Set(routines.map(\.id)).count == routines.count,
            Set(plans.map(\.id)).count == plans.count,
            Set(summaries.map(\.id)).count == summaries.count,
            zip(summaries, summaries.dropFirst()).allSatisfy({ $0.start >= $1.start }),
            Set(exercises.map(\.id)).count == exercises.count,
            routines.allSatisfy({ Set($0.items.map(\.id)).count == $0.items.count }),
            summaries.allSatisfy({
                (0...31_536_000).contains($0.seconds) && (0...1e9).contains($0.meters) && $0.start <= $0.end
            })
        else { throw TrainingProblem.unsupported }
        return self
    }

    /// Timeline order is descending and validated once when persisted or restored.
    /// A half-open local-day or week query needs just two binary searches.
    func workouts(from start: Date, before end: Date) -> ArraySlice<TrainingSummary> {
        func firstOlder(than date: Date) -> Int {
            var lower = 0
            var upper = summaries.count
            while lower < upper {
                let middle = lower + (upper - lower) / 2
                if summaries[middle].start >= date { lower = middle + 1 } else { upper = middle }
            }
            return lower
        }
        guard start < end else { return [] }
        return summaries[firstOlder(than: end)..<firstOlder(than: start)]
    }

    mutating func add(_ record: TrainingRecord, planID: UUID?) {
        if !summaries.contains(where: { $0.id == record.id }) {
            let summary = TrainingSummary(record)
            let insertion = summaries.firstIndex { $0.start < summary.start } ?? summaries.endIndex
            summaries.insert(summary, at: insertion)
        }
        guard !plans.contains(where: { $0.completedID == record.id }) else { return }
        if let planID, let index = plans.firstIndex(where: { $0.id == planID }),
            plans[index].matches(sport: record.sport, routineID: record.routineID) {
            plans[index].completedID = record.id
        } else if planID == nil, record.reviewedLegacyWorkout != true {
            match(TrainingSummary(record), routineID: record.routineID, calendar: .current)
        }
    }

    /// Editing a schedule must never revive a completed or removed workout.
    mutating func savePlan(_ plan: TrainingPlan, replacing previous: TrainingPlan?) -> Bool {
        guard plan.validTarget, plan.completedID == nil, plan.date.timeIntervalSince1970.isFinite,
            plan.routineID == nil || routines.contains(where: { $0.id == plan.routineID })
        else { return false }
        if let previous {
            guard previous.id == plan.id, let i = plans.firstIndex(of: previous) else { return false }
            guard previous.completedID == nil else { return false }
            plans[i] = plan
            plans[i].blockID = previous.blockID
            plans[i].minutes = previous.minutes
        } else {
            guard !plans.contains(where: { $0.id == plan.id }) else { return false }
            plans.append(plan)
        }
        return true
    }

    func progress(_ exerciseID: UUID) -> [Performance] {
        summaries.reversed().compactMap { $0.performance.first { $0.exerciseID == exerciseID } }
    }
}

struct Performance: Codable, Identifiable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let exerciseID: UUID
    let name: String
    let muscle: String
    let setCount: Int
    let reps: Int
    let weightKg: Double
    let volumeKg: Double
    let maxEstimate: Double?
    let minReps: Int
    let peakRPE: Double?

    init?(_ work: [TrainingSet], in record: TrainingRecord) {
        guard
            let best = work.max(by: { a, b in
                a.weightKg == b.weightKg ? a.reps < b.reps : a.weightKg < b.weightKg
            })
        else { return nil }
        id = best.id
        date = record.end
        exerciseID = best.exerciseID
        name = best.exercise
        muscle = best.muscleGroup
        setCount = work.count
        reps = best.reps
        weightKg = best.weightKg
        volumeKg = work.reduce(0) { $0 + $1.volumeKg }
        maxEstimate = work.compactMap(\.estimatedMax).max()
        minReps = work.map(\.reps).min() ?? reps
        peakRPE = work.compactMap(\.rpe).max()
        minimumWeightKg = work.map(\.weightKg).min()
        allRated = work.allSatisfy { $0.rpe != nil }
    }

    /// Suggest only after a full prescription at the chosen load with effort marked.
    func proposedLoad(for item: Prescription, metric: Bool) -> Double? {
        guard exerciseID == item.id, let upper = item.repBounds?.upperBound,
            minReps >= upper, setCount >= item.sets, weightKg > 0, let peakRPE, peakRPE <= 8,
            let minimumWeightKg, minimumWeightKg == weightKg, allRated
        else { return nil }
        return weightKg + (metric ? 2.5 : 5 * Units.kgPerPound)
    }

    private(set) var minimumWeightKg: Double?
    private(set) var allRated = false
}

struct TrainingSummary: Codable, Sendable, Identifiable, Equatable {
    let id: UUID
    let title, sport: String
    let start, end: Date
    let seconds, meters, volumeKg: Double
    let isLift: Bool
    let sets: Int
    let averageBPM: Int?
    let strain, energyKcal: Double?
    let zones: [Double]?
    let performance: [Performance]

    init(_ record: TrainingRecord) {
        id = record.id
        title = record.title
        sport = record.sport
        start = record.start
        end = record.end
        seconds = record.seconds
        meters = record.meters
        isLift = record.isLift
        sets = record.sets.count
        volumeKg = record.volumeKg
        averageBPM = record.averageBPM
        strain = record.strain.flatMap { (0...21).contains($0) ? $0 : nil }
        energyKcal = record.energyKcal.flatMap { (0...1e7).contains($0) ? $0 : nil }
        zones = record.measuredZoneTimes
        if record.sets.isEmpty {
            performance = []
        } else {
            performance = Dictionary(grouping: record.sets.lazy.filter { !$0.isWarmup }, by: \.exerciseID)
                .values.compactMap { Performance($0, in: record) }
        }
    }
}

struct Units: Sendable {
    static let kgPerPound = 0.45359237
    var metric: Bool
    var strain100 = false
    func strain(_ value: Double) -> String {
        (strain100 ? value * 100 / 21 : value).formatted(.number.precision(.fractionLength(strain100 ? 0 : 1)))
    }
    var distanceUnit: String { metric ? "km" : "mi" }
    var weightUnit: String { metric ? "kg" : "lb" }
    var unitMeters: Double { metric ? 1000 : 1609.344 }
    func distance(_ meters: Double) -> String { (meters / unitMeters).formatted(.number.precision(.fractionLength(2))) }
    func weight(_ kg: Double) -> Double { metric ? kg : kg / Units.kgPerPound }
    func kilograms(_ display: Double) -> Double { metric ? display : display * Units.kgPerPound }
    func load(_ kg: Double) -> String { weight(kg).formatted(.number.precision(.fractionLength(0...2))) }
    func pace(meters: Double, seconds: Double) -> String {
        guard meters >= 10, seconds > 0 else { return "—" }
        return Self.clock((seconds * unitMeters / meters).rounded())
    }
    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds < 1e10 else { return "—" }
        let value = Int(max(0, seconds))
        if value < 3600 { return String(format: "%d:%02d", value / 60, value % 60) }
        return String(format: "%d:%02d:%02d", value / 3600, value / 60 % 60, value % 60)
    }
}

/// Exact per-side plate math, including non-canonical combinations such as two 35 lb plates.
struct PlateLoad {
    var plates: [Double]
    var total: Double
    var remainder: Double

    init?(target: Double, bar: Double, metric: Bool, available: [Double]? = nil) {
        guard target.isFinite, bar.isFinite, bar >= 0, target >= bar, target <= 2500 else { return nil }
        let choices = (available ?? (metric ? [25, 20, 15, 10, 5, 2.5, 1.25] : [45, 35, 25, 10, 5, 2.5]))
            .filter { $0.isFinite && $0 >= 0.25 && $0 <= 100 && ($0 * 4).rounded() == $0 * 4 }
            .map { Int($0 * 4) }.sorted(by: >)
        let perSide = Int((target - bar) * 2)
        var best = Array(repeating: Int.max, count: perSide + 1)
        var chosen = Array(repeating: 0, count: perSide + 1)
        best[0] = 0
        for n in 0...perSide {
            for size in choices where n >= size && best[n - size] < Int.max && best[n - size] + 1 < best[n] {
                best[n] = best[n - size] + 1
                chosen[n] = size
            }
        }
        var amount = best.lastIndex(where: { $0 != .max }) ?? 0
        total = bar + Double(amount) / 2
        remainder = target - total
        plates = []
        while amount > 0 {
            plates.append(Double(chosen[amount]) / 4)
            amount -= chosen[amount]
        }
    }
}

/// A blank is unfinished. Bodyweight sets use a visible, explicit zero.
struct LiftInput: Equatable, Sendable {
    var weight = ""
    var repetitions = ""

    var reps: Int? {
        guard let value = Int(repetitions), (1...10_000).contains(value) else { return nil }
        return value
    }

    func load(locale: Locale) -> Double? {
        if weight.isEmpty { return nil }
        let decimal = locale.decimalSeparator ?? "."
        let raw = weight.replacingOccurrences(of: decimal, with: ".")
        guard raw.count <= 16, raw.allSatisfy({ $0.isNumber || $0 == "." }),
            let value = Double(raw), (0...10_000).contains(value)
        else { return nil }
        return value
    }

    mutating func fillLoad(_ amount: Double, locale: Locale) {
        weight = amount.formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...2)))
    }
}

/// Number only working sets. Warmups stay in the log in their original order.
struct LiftEntry {
    let set: TrainingSet
    let label: String
    static func numbered(_ entries: [TrainingSet]) -> [Self] {
        var position = 0
        return entries.map { set in
            if !set.isWarmup { position += 1 }
            return Self(set: set, label: set.isWarmup ? "Warmup" : "Set \(position)")
        }
    }
}
