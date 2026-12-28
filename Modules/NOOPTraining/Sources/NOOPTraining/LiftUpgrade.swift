import Foundation

/// Read-only compatibility reader for the source-bound receipt blob in NOOP 2.0.4.
/// Catalog identifiers, not English names or row positions, are the durable join keys.
/// Old weights are pounds even when the destination display is metric.
struct LiftUpgrade: Decodable {
    struct OldMove: Decodable {
        let id: UUID
        let name, muscleGroup, equipment, instructions: String
    }
    struct Plan: Decodable {
        let exerciseID: UUID
        let sets, reps, rest, targetEffort, notes: String
        let targetWeightPounds: Double?
    }
    struct Template: Decodable {
        let id: UUID
        let name, notes, trainingMode: String
        let exerciseIDs: [UUID]
        let exercisePlans: [Plan]?
    }
    struct SetRow: Decodable {
        let id, exerciseID: UUID
        let weight, rpe: Double
        let reps: Int
        let isWarmup: Bool
        let completedAt: Date
        let notes: String
        let effortRated: Bool?
    }
    struct Session: Decodable {
        let id: UUID
        let title: String
        let routineID: UUID?
        let startedAt: Date
        let endedAt: Date?
        let sets: [SetRow]
    }
    struct Booking: Decodable {
        let id, routineID: UUID
        let plannedAt: Date
        let note: String
        let completedSessionID: UUID?
        let notificationTimeExplicit: Bool?
    }
    struct Settings: Decodable {
        let defaultRestSeconds: Double?
        let hapticsEnabled: Bool?
    }

    let schemaVersion: Int
    let userExercises: [OldMove]
    let routines: [Template]
    let scheduledWorkouts: [Booking]?
    let sessions: [Session]
    let activeSession: Session?
    let restTimerEndDate: Date?
    let workoutRestOverrideSeconds: Double?
    let completedExerciseIDs: Set<UUID>?
    let activeExerciseIDsOverride: [UUID]?
    let activePlanOverrides: [UUID: Plan]?
    let activeSupersetGroups: [UUID: Int]?
    let settings: Settings?
    let defaultRestSeconds: Double?

    static func convert(_ data: Data, maxHR: Int) throws -> (TrainingIndex, TrainingSession?, [TrainingRecord]) {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let old = try decoder.decode(Self.self, from: data)
        guard old.schemaVersion == 2 else { throw TrainingProblem.unsupported }
        return try old.convert(maxHR: maxHR)
    }

    private func convert(maxHR: Int) throws -> (TrainingIndex, TrainingSession?, [TrainingRecord]) {
        var index = TrainingIndex()
        index.restSeconds = Int(min(1200, max(0, settings?.defaultRestSeconds ?? defaultRestSeconds ?? 90)))
        index.haptics = settings?.hapticsEnabled ?? true
        index.exercises = userExercises.map {
            Movement(
                id: $0.id, name: $0.name, muscle: $0.muscleGroup, equipment: $0.equipment, instructions: $0.instructions
            )
        }
        let moves = Dictionary(index.exercises.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func resolve(_ id: UUID) -> Movement {
            moves[id] ?? Movement.byID[id] ?? Movement(id: id, name: "Archived exercise", muscle: "", equipment: "")
        }
        func prescribed(_ id: UUID, _ plan: Plan?) -> Prescription {
            var item = Prescription(move: resolve(id))
            // v2 takes the upper prescription for ranges such as "3–5" and "1.5–2 min".
            let count = plan?.sets.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.max()
            item.sets = min(100, max(1, count ?? 3))
            item.reps = plan?.reps ?? "8–12"
            let raw = plan?.rest.lowercased() ?? ""
            let durations = raw.split { !$0.isNumber && $0 != "." }.compactMap { Double($0) }
            if let value = durations.max(), value.isFinite, value >= 0 {
                item.restSeconds = Int(min(1200, value * (raw.contains("min") ? 60 : 1)))
            } else {
                item.restSeconds = index.restSeconds
            }
            if let pounds = plan?.targetWeightPounds, (0...20_000).contains(pounds) {
                item.targetKg = pounds * Units.kgPerPound
            }
            item.note = plan?.notes ?? ""
            item.targetEffort = plan?.targetEffort ?? ""
            return item
        }
        index.routines = routines.map { template in
            var seen = Set<UUID>()
            let items = template.exerciseIDs.filter { seen.insert($0).inserted }.map { id in
                prescribed(id, template.exercisePlans?.first { $0.exerciseID == id })
            }
            return Routine(
                id: template.id, name: template.name, items: items, note: template.notes,
                mode: template.trainingMode.capitalized)
        }
        index.plans = (scheduledWorkouts ?? []).map { plan in
            let routine = index.routines.first { $0.id == plan.routineID }
            return TrainingPlan(
                id: plan.id, date: plan.plannedAt, title: routine?.name ?? "Archived routine",
                remind: routine != nil && plan.notificationTimeExplicit == true, routineID: plan.routineID,
                completedID: plan.completedSessionID, note: plan.note, calendar: nil)
        }
        func sets(_ rows: [SetRow]) throws -> [TrainingSet] {
            var seen = Set<UUID>()
            return try rows.map { row in
                let set = TrainingSet(
                    id: row.id, movement: resolve(row.exerciseID), kg: row.weight * Units.kgPerPound,
                    reps: row.reps, rpe: row.effortRated == true ? row.rpe : nil, warmup: row.isWarmup,
                    at: row.completedAt, note: row.notes)
                guard set.valid, seen.insert(set.id).inserted else { throw TrainingProblem.invalid }
                return set
            }
        }
        let records = try sessions.map { session in
            guard let end = session.endedAt, end >= session.startedAt else { throw TrainingProblem.invalid }
            var result = TrainingRecord(
                id: session.id, title: session.title, sport: "Strength",
                start: session.startedAt, end: end, isLift: true)
            result.sets = try sets(session.sets)
            result.routineID = session.routineID
            result.workingPeriods = [DateInterval(start: session.startedAt, end: end)]
            return result
        }
        guard Set(records.map(\.id)).count == records.count else { throw TrainingProblem.invalid }
        var restored: TrainingSession?
        if let active = activeSession {
            guard active.endedAt == nil, !records.contains(where: { $0.id == active.id }) else {
                throw TrainingProblem.invalid
            }
            var routine =
                index.routines.first { $0.id == active.routineID }
                ?? Routine(id: active.routineID ?? active.id, name: active.title, items: [])
            routine.name = active.title
            let ids = activeExerciseIDsOverride ?? routine.items.map(\.id)
            var seen = Set<UUID>()
            routine.items = (ids + active.sets.map(\.exerciseID)).filter { seen.insert($0).inserted }.map { id in
                let existing = routine.items.first { $0.id == id }
                var entry = activePlanOverrides?[id].map { prescribed(id, $0) } ?? existing ?? prescribed(id, nil)
                entry.superset = activeSupersetGroups?[id]
                if let seconds = workoutRestOverrideSeconds {
                    entry.restSeconds = Int(min(1200, max(0, seconds)))
                }
                return entry
            }
            // v2 linked by the routine and the local day the workout started.
            // It stored no booking ID. Leave ambiguous schedules for the user.
            let calendar = Calendar.current
            let candidates = index.plans.filter {
                $0.matches(sport: "Strength", routineID: active.routineID)
                    && calendar.isDate($0.date, inSameDayAs: active.startedAt)
            }
            let booking = candidates.count == 1 && index.routines.contains { $0.id == active.routineID }
                ? candidates.first?.id : nil
            var live = TrainingSession(
                id: active.id, sport: "Strength", now: active.startedAt, maximum: maxHR,
                routine: routine, planID: booking)
            live.sets = try sets(active.sets)
            live.restUntil = restTimerEndDate
            live.completedMoves = completedExerciseIDs ?? []
            live.selected = routine.items.first { !live.completedMoves.contains($0.id) }?.id ?? routine.items.last?.id
            live.restDuration = live.currentItem?.restSeconds ?? index.restSeconds
            restored = live
        }
        return (try index.validated(), restored, records)
    }
}
