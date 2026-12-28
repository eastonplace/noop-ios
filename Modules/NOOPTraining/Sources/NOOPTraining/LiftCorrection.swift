import Foundation

/// Captures source and units when editing starts. Never round-trip untouched
/// weights through their display strings or rewrite the measured intervals.
struct LiftCorrection: Sendable {
    struct Row: Identifiable, Sendable, Equatable {
        let seed: TrainingSet
        var id: UUID { seed.id }
        let initialWeight: String
        var input: LiftInput
        var warmup: Bool
        var rpe: Double?
        var removed = false

        init(_ set: TrainingSet, units: Units, locale: Locale) {
            seed = set
            var fields = LiftInput(repetitions: String(set.reps))
            fields.fillLoad(units.weight(set.weightKg), locale: locale)
            initialWeight = fields.weight
            input = fields
            warmup = set.isWarmup
            rpe = set.rpe
        }

        func resolved(units: Units, locale: Locale) throws -> TrainingSet {
            guard let count = input.reps else { throw TrainingProblem.invalid }
            var result = seed
            if input.weight != initialWeight {
                guard let load = input.load(locale: locale) else { throw TrainingProblem.invalid }
                result.weightKg = units.kilograms(load)
            }
            result.reps = count
            result.isWarmup = warmup
            result.rpe = rpe
            guard result.valid else { throw TrainingProblem.invalid }
            return result
        }
    }

    let source: UUID
    let original: TrainingRecord
    let units: Units
    let locale: Locale
    let initialRows: [Row]
    var title, note: String
    var effort: Int?
    var rows: [Row]

    init(_ record: TrainingRecord, source: UUID, units: Units, locale: Locale = .current) {
        self.source = source
        original = record
        self.units = units
        self.locale = locale
        title = record.title
        note = record.note
        effort = record.effort
        initialRows = record.sets.map { Row($0, units: units, locale: locale) }
        rows = initialRows
    }

    var changed: Bool {
        title != original.title || note != original.note || effort != original.effort || rows != initialRows
    }

    /// Keep superset order while counting working sets independently per movement.
    var labels: [UUID: String] {
        var counts: [UUID: Int] = [:]
        var result: [UUID: String] = [:]
        for row in rows where !row.removed {
            let id = row.seed.exerciseID
            if !row.warmup { counts[id, default: 0] += 1 }
            result[row.id] = row.warmup ? "Warmup" : "Set \(counts[id, default: 0])"
        }
        return result
    }

    /// Add a missed set alongside its reference without inventing a new time window.
    mutating func add(after id: UUID) throws {
        guard let i = rows.firstIndex(where: { $0.id == id && !$0.removed }) else { throw TrainingProblem.missing }
        let set = try rows[i].resolved(units: units, locale: locale)
        let movement = Movement(
            id: set.exerciseID, name: set.exercise, muscle: set.muscleGroup, equipment: set.equipment,
            secondary: set.secondaryMuscles)
        let extra = TrainingSet(
            movement: movement, kg: set.weightKg, reps: set.reps, rpe: nil, warmup: set.isWarmup, at: set.completedAt)
        rows.insert(Row(extra, units: units, locale: locale), at: i + 1)
    }

    func applying() throws -> TrainingRecord {
        var result = original
        result.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        result.note = note
        result.effort = effort
        result.sets = try rows.filter { !$0.removed }.map { try $0.resolved(units: units, locale: locale) }
        guard original.isLift, original.reviewedLegacyWorkout != true, !original.sets.isEmpty,
            !result.title.isEmpty, result.title.count <= 120, note.count <= 4000,
            effort.map({ (1...10).contains($0) }) ?? true,
            !result.sets.isEmpty, Set(result.sets.map(\.id)).count == result.sets.count, result != original
        else { throw TrainingProblem.invalid }
        return result
    }
}
