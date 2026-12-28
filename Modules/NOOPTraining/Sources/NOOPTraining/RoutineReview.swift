import Foundation

public struct ExerciseSummary: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name, muscle, equipment: String

    init(_ move: Movement) {
        id = move.id
        name = move.name
        muscle = move.muscle
        equipment = move.equipment
    }
}

public struct RoutineSummary: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let items: [ExerciseSummary]
}

/// Share matching semantics between the Lift picker and Coach. Custom
/// movements take precedence when an imported ID matches a catalog entry.
struct ExerciseFilter: Equatable, Sendable {
    var text: String
    var muscle = ""
    var equipment = ""
    var custom: [Movement]

    private static let muscles = Set(Movement.catalog.map(\.muscle))
    private static let equipmentNames = Set(Movement.catalog.map(\.equipment))

    var muscles: [String] { Self.muscles.union(custom.map(\.muscle)).subtracting([""]).sorted() }
    var equipmentNames: [String] { Self.equipmentNames.union(custom.map(\.equipment)).subtracting([""]).sorted() }

    func find(limit: Int = .max) async -> [Movement] {
        let tokens = text.prefix(128).split(whereSeparator: \.isWhitespace).map(String.init)
        let ids = Set(custom.map(\.id))
        let all = custom.isEmpty ? Movement.catalog : custom + Movement.catalog.filter { !ids.contains($0.id) }
        if tokens.isEmpty && muscle.isEmpty && equipment.isEmpty && limit >= all.count { return all }
        var matches: [Movement] = []
        for move in all {
            if Task.isCancelled || matches.count >= limit { break }
            guard (muscle.isEmpty || move.muscle == muscle),
                  (equipment.isEmpty || move.equipment == equipment) else { continue }
            if tokens.allSatisfy({ token in
                move.name.localizedCaseInsensitiveContains(token) || move.muscle.localizedCaseInsensitiveContains(token)
                    || move.equipment.localizedCaseInsensitiveContains(token)
                    || move.secondary.contains(where: { $0.localizedCaseInsensitiveContains(token) })
            }) { matches.append(move) }
        }
        return matches
    }
}

@_spi(Coach) public struct ReviewedRoutine: Codable, Sendable, Equatable, Identifiable {
    public struct Exercise: Codable, Sendable, Equatable, Identifiable {
        public let id: UUID
        public let name: String
        public init(_ item: ExerciseSummary) { id = item.id; name = item.name }
    }
    public let id: UUID
    public var title: String
    public let movements: [Exercise]

    public init(id: UUID = UUID(), title: String, movements: [Exercise]) {
        self.id = id
        self.title = title
        self.movements = movements
    }

    /// Only the bundled, typed catalog can supply automatic suggestions.
    public static func catalog(named names: Set<String>) -> [String: ExerciseSummary] {
        var result = [String: ExerciseSummary]()
        for move in Movement.catalog where names.contains(move.name) && result[move.name] == nil {
            result[move.name] = ExerciseSummary(move)
        }
        return result
    }
}

extension TrainingModel {
    @_spi(Coach) public var reviewID: UUID { configurationID }

    public var savedRoutines: [RoutineSummary] {
        index.routines.map {
            RoutineSummary(id: $0.id, name: $0.name, items: $0.items.map { ExerciseSummary($0.move) })
        }
    }

    public func exercises(matching query: String) async -> [ExerciseSummary] {
        let snapshot = index.exercises
        let found = await ExerciseFilter(text: query, custom: snapshot).find(limit: 24).map(ExerciseSummary.init)
        return !Task.isCancelled && snapshot == index.exercises ? found : []
    }

    /// Call only after the user has reviewed the name, exercise list and prescriptions.
    public func saveRoutine(
        name: String, exerciseIDs: [UUID], sets: Int = 3, reps: String = "8–12",
        restSeconds: Int = 90
    ) async -> Bool {
        guard (1...50).contains(exerciseIDs.count) else { return false }
        let moves = exerciseIDs.compactMap { id in index.exercises.first { $0.id == id } ?? Movement.byID[id] }
        guard moves.count == exerciseIDs.count else { return false }
        let day = ReviewedRoutine(title: name, movements: moves.map { .init(ExerciseSummary($0)) })
        return await saveReviewed([day], dates: nil, sets: sets, reps: reps, restSeconds: restSeconds,
                                  mode: "Hypertrophy", source: reviewID)
    }

    /// Validate the entire reviewed batch before one timeline save. Dates are
    /// local civil days, never timed reminders. A replay cannot duplicate IDs.
    @_spi(Coach) public func saveReviewed(
        _ days: [ReviewedRoutine], dates: [Date]?, sets: Int, reps: String, restSeconds: Int,
        mode: String, source: UUID
    ) async -> Bool {
        guard !Task.isCancelled, source == reviewID, isReady, !busy, session == nil, !editingLift,
              (1...14).contains(days.count), dates == nil || dates?.count == days.count,
              (1...50).contains(sets), (0...1200).contains(restSeconds),
              ["Strength", "Hypertrophy", "Endurance"].contains(mode),
              reps.range(of: #"^[1-9][0-9]{0,2}([–-][1-9][0-9]{0,2})?$"#, options: .regularExpression) != nil
        else { return false }
        let bounds = reps.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        guard let first = bounds.first, let last = bounds.last, first <= last else { return false }
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        var additions = [Routine](), plans = [TrainingPlan]()
        for (i, day) in days.enumerated() {
            let title = day.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty, title.count <= 128, (1...50).contains(day.movements.count),
                  Set(day.movements.map(\.id)).count == day.movements.count,
                  ![index.routines, additions].joined().contains(where: {
                      $0.id == day.id || $0.name.localizedCaseInsensitiveCompare(title) == .orderedSame
                  }) else { return false }
            var items = [Prescription]()
            for entry in day.movements {
                guard let move = index.exercises.first(where: { $0.id == entry.id }) ?? Movement.byID[entry.id],
                      move.name == entry.name else { return false }
                items.append(Prescription(move: move, sets: sets, reps: reps, restSeconds: restSeconds))
            }
            additions.append(Routine(id: day.id, name: title, items: items, mode: mode))
            if let dates {
                let date = dates[i]
                guard date == calendar.startOfDay(for: date), date >= today,
                      plans.last.map({ $0.date < date }) ?? true,
                      !index.plans.contains(where: { calendar.isDate($0.scheduledDate(in: calendar), inSameDayAs: date) })
                else { return false }
                plans.append(TrainingPlan(id: UUID(), date: date, title: title, remind: false, routineID: day.id, calendar: calendar))
            }
        }
        guard !Task.isCancelled else { return false }
        return await editIndex {
            $0.routines += additions
            $0.plans += plans
        }
    }
}
