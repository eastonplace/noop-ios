import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

/// Read-only counterpart of ActivityCostEngine (#439). One local start day can
/// contribute to only one group, even with imports or several sessions that day.
struct SportRecovery: Sendable {
    static let minimum = 4
    private static let limit = 2_000
    let start: Date?
    let end: Date
    let reference: [Double]
    let groups: [Sport]
    var referenceMean: Double? {
        reference.count >= Self.minimum ? reference.reduce(0, +) / Double(reference.count) : nil
    }

    struct Pair: Sendable, Identifiable {
        let id: Date
        let nextDay: Date
        let recovery: Double
        let strain: Double?
        let sources: String
    }

    struct Sport: Identifiable, Sendable {
        let id: String
        let name: String
        var days = 0
        var pairs: [Pair] = []
        var mean: Double? {
            guard pairs.count >= minimum else { return nil }
            return pairs.reduce(0) { $0 + $1.recovery } / Double(pairs.count)
        }

        func intensity(clock: DayClock) -> PairedTrend.Split? {
            guard let start = pairs.first?.id, let end = pairs.last?.nextDay else { return nil }
            let effort = pairs.compactMap { pair in pair.strain.map { SignalPoint(pair.id, $0) } }
            let outcomes = pairs.map { SignalPoint($0.nextDay, $0.recovery) }
            guard effort.count >= 2 * minimum,
                  let split = PairedTrend(SignalSeries(effort), SignalSeries(outcomes), timing: .nextDay,
                                          from: start, through: end, clock: clock).split,
                  split.belowCount >= minimum, split.upperCount >= minimum else { return nil }
            return split
        }
    }

    private struct TrainingDay {
        var names: [String: String] = [:]
        var sources: Set<String> = []
        var endsAfterMidnight = false

        mutating func add(_ row: StoredWorkout, midnight: Date) {
            let name = row.sport.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = name.lowercased()
            let unknown = key.isEmpty || key == "detected"
            names[unknown ? "activity" : key] = unknown ? "Activity" : name
            switch row.origin {
            case "noop": sources.insert("NOOP")
            case "lifting": sources.insert("Lift")
            default: sources.insert(row.origin.hasPrefix("import.") ? "Import" : "Prior history")
            }
            if row.end > midnight { endsAfterMidnight = true }
        }
    }

    static func load(session: SourceSession, data: InsightSnapshot) async throws -> Self {
        try await session.check()
        let days = data.qualified
        guard let first = days.first else { return Self(data: data, workouts: []) }
        // Include selected-date starts for the reference exclusion only. No
        // following morning beyond the selected date ever enters the analysis.
        let rows = try await session.store.workouts(
            from: first.date, to: data.clock.shifted(data.current.date, by: 1), source: session.id,
            includePayload: false, limit: limit + 1)
        try Task.checkCancellation()
        try await session.check()
        guard rows.count <= limit else { throw StorageError.invalid("Too many workouts for a complete comparison") }
        return Self(data: data, workouts: rows)
    }

    init(data: InsightSnapshot, workouts: [StoredWorkout]) {
        let days = data.qualified
        let clock = data.clock
        start = days.first?.date
        end = data.current.date
        var training: [Date: TrainingDay] = [:]
        for row in workouts where row.start < row.end {
            let day = clock.start(of: row.start)
            guard day >= (start ?? .distantFuture), day <= end else { continue }
            training[day, default: TrainingDay()].add(row, midnight: clock.shifted(day, by: 1))
        }
        let scores = Dictionary(days.compactMap { day in
            day.value(.recovery).map { (day.date, $0) }
        }, uniquingKeysWith: { _, last in last })
        var sports: [String: Sport] = [:]
        var baseline = [Double]()
        // Require a full seven-day lookback inside the qualified interval.
        var firstUntouched = clock.shifted(start ?? end, by: 7)
        for day in days {
            guard let activity = training[day.date] else {
                if day.date >= firstUntouched, let score = scores[day.date] { baseline.append(score) }
                continue
            }
            firstUntouched = clock.shifted(day.date, by: 8)
            guard day.date < end else { continue }
            let mixed = activity.names.count > 1
            let key = mixed ? "mixed:" : "sport:" + (activity.names.keys.first ?? "activity")
            let label = mixed ? "Mixed sports" : (activity.names.values.first ?? "Activity")
            sports[key, default: Sport(id: key, name: label)].days += 1
            let tomorrow = clock.start(of: clock.shifted(day.date, by: 1))
            guard !activity.endsAfterMidnight, tomorrow <= end, let score = scores[tomorrow] else { continue }
            sports[key]?.pairs.append(Pair(id: day.date, nextDay: tomorrow, recovery: score,
                                           strain: day.value(.strain), sources: activity.sources.sorted().joined(separator: " + ")))
        }
        reference = baseline
        groups = sports.values.sorted {
            $0.pairs.count == $1.pairs.count ? $0.name < $1.name : $0.pairs.count > $1.pairs.count
        }
    }
}
