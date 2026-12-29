import Foundation

/// A workout belongs to the local day it started. A double counts as two
/// sessions and one active day. The plot has an entry even for days off.
struct TrainingMonth: Sendable {
    struct Sport: Identifiable, Sendable {
        let id: String
        let name: String
        var count = 0
        var seconds = 0.0
    }

    struct Day: Identifiable, Sendable {
        let id: Date
        var count = 0
        var seconds = 0.0
    }

    let start: Date
    let days: [Day]
    let sports: [Sport]
    let sessions: ArraySlice<TrainingSummary>
    let runs: [TrainingSummary]
    let activeDays: Int
    let seconds, runMeters, volumeKg: Double

    init(_ index: TrainingIndex, month: Date, calendar: Calendar) {
        let interval = calendar.dateInterval(of: .month, for: month) ?? DateInterval(start: month, duration: 0)
        start = interval.start
        let count = calendar.range(of: .day, in: .month, for: month)?.count ?? 0
        var days = (0..<count).compactMap { number in
            calendar.date(byAdding: .day, value: number, to: interval.start).map { Day(id: $0) }
        }
        let entries = index.workouts(from: interval.start, before: interval.end)
        var bySport = [String: Sport]()
        var time = 0.0, distance = 0.0, load = 0.0
        var runs: [TrainingSummary] = []
        for row in entries {
            let key = row.discipline
            let label = row.isLift ? "Strength" : key == "run" ? "Running" : row.sport
            var sport = bySport[key] ?? Sport(id: key, name: label.isEmpty ? "Other" : label)
            let seconds = row.seconds.isFinite && row.seconds > 0 ? row.seconds : 0
            let i = calendar.component(.day, from: row.start) - 1
            if days.indices.contains(i) {
                days[i].count += 1
                days[i].seconds += seconds
            }
            time += seconds
            sport.count += 1
            sport.seconds += seconds
            bySport[key] = sport
            if key == "run" {
                runs.append(row)
                if row.meters.isFinite, row.meters > 0 { distance += row.meters }
            }
            if row.isLift, row.volumeKg.isFinite, row.volumeKg > 0 { load += row.volumeKg }
        }
        self.days = days
        self.runs = runs
        self.sports = bySport.values.sorted {
            $0.seconds == $1.seconds ? $0.name < $1.name : $0.seconds > $1.seconds
        }
        activeDays = days.lazy.filter { $0.count > 0 }.count
        sessions = entries
        seconds = time
        runMeters = distance
        volumeKg = load
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if minutes == 0 && seconds > 0 { return "<1m" }
        if minutes < 60 { return "\(minutes)m" }
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }

    func workouts(on day: Date, calendar: Calendar) -> [TrainingSummary] {
        sessions.filter { calendar.isDate($0.start, inSameDayAs: day) }
    }
}

/// Only recorded working sets from this library can qualify.
/// Ties resolve to the first receipt to achieve the result.
struct TrainingBests: Sendable {
    struct Mark: Identifiable, Sendable {
        let workout: UUID
        let date: Date
        let performance: Performance
        var id: UUID { performance.exerciseID }
    }

    let longest, fastest: TrainingSummary?
    let weights: [Mark]

    static func load(_ index: TrainingIndex, units: Units) async throws -> Self {
        var longest: TrainingSummary?, fastest: TrainingSummary?
        var records: [UUID: Mark] = [:]
        for (n, row) in index.summaries.reversed().enumerated() {
            if n.isMultiple(of: 128) { try Task.checkCancellation() }
            if row.isLift {
                for movement in row.performance where movement.weightKg > 0 && movement.weightKg.isFinite {
                    let key = movement.exerciseID
                    guard movement.weightKg > (records[key]?.performance.weightKg ?? 0) + 0.001 else { continue }
                    records[key] = Mark(workout: row.id, date: row.start, performance: movement)
                }
            } else if row.discipline == "run", row.meters >= 10, row.meters.isFinite, row.seconds > 0 {
                if row.meters > (longest?.meters ?? 0) { longest = row }
                if row.meters >= units.unitMeters,
                   row.seconds / row.meters < (fastest.map { $0.seconds / $0.meters } ?? .infinity) {
                    fastest = row
                }
            }
        }
        return Self(longest: longest, fastest: fastest,
                    weights: records.values.sorted { a, b in
                        a.date == b.date ? a.performance.name < b.performance.name : a.date > b.date
                    })
    }
}
