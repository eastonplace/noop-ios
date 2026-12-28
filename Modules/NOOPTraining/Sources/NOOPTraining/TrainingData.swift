import Foundation
import NOOPLogic

/// All commands require a matching session ID. A stale Lock Screen control must never start a session.
public enum TrainingCommand: String, Codable, Sendable { case pause, resume, skipRest, addRest }

public struct TrainingLive: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let title: String
    public let isLift: Bool
    public let startedAt: Date
    public let elapsed: TimeInterval
    public let paused: Bool
    public let bpm: Int?
    public let restUntil: Date?
    public let detail: String
    public let meters: Double
    public let asOf: Date
    public let heartRateAt: Date?
    public let controlToken: String
}

public struct TrainingPlan: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    /// Original timestamp for storage and notifications. Use scheduledDate(in:) for the agenda.
    public let date: Date
    private let localDay: String?
    public internal(set) var title: String
    public let remind: Bool
    public let routineID: UUID?
    public let sport: String?
    public var completedID: UUID?
    var blockID: UUID?
    public internal(set) var minutes: Int?
    public var note: String

    // Legacy plans only specified a time when a reminder was requested.
    private let timeWithoutReminder: Bool?
    public var symbol: String { sport.map(Sports.symbol) ?? "dumbbell.fill" }
    public var hasTime: Bool { remind || timeWithoutReminder == true }

    public init(
        id: UUID = UUID(), date: Date, title: String, remind: Bool, routineID: UUID? = nil,
        completedID: UUID? = nil, note: String = "", hasTime: Bool = false, sport: String? = nil,
        calendar: Calendar? = .current
    ) {
        self.id = id
        self.date = date
        localDay = hasTime || remind || !date.timeIntervalSince1970.isFinite
            ? nil : calendar.map { DayClock($0.timeZone).key(date) }
        if let sport, title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            self.title = sport
        } else {
            self.title = title
        }
        self.remind = remind
        self.routineID = routineID
        self.completedID = completedID
        self.note = note
        self.sport = sport
        timeWithoutReminder = hasTime && !remind ? true : nil
    }

    /// Older rows and timed bookings denote instants. New Anytime bookings
    /// follow their civil day, even when the phone changes time zones.
    public func scheduledDate(in calendar: Calendar) -> Date {
        guard !hasTime, let localDay else { return date }
        return DayClock(calendar.timeZone).start(localDay) ?? date
    }

    func timeLabel(calendar: Calendar, locale: Locale) -> String {
        guard hasTime else { return "Anytime" }
        var style = Date.FormatStyle.dateTime.hour().minute().showingTime(in: locale)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return date.formatted(style)
    }

    func matches(day: DateInterval, key: String) -> Bool {
        if !hasTime, let localDay { return localDay == key }
        return date >= day.start && date < day.end
    }

    /// A notes-only edit must not reinterpret an imported timestamp.
    func keepsOriginalInstant(on day: Date, calendar: Calendar) -> Bool {
        !hasTime && localDay == nil && calendar.isDate(date, inSameDayAs: day)
    }

    var validTarget: Bool {
        if let sport { return routineID == nil && Sports.all.contains(sport) }
        return routineID != nil
    }

    func matches(sport: String, routineID: UUID?) -> Bool {
        guard completedID == nil, validTarget, self.routineID == routineID else { return false }
        return (self.sport ?? "Strength") == sport
    }
}

public struct TrainingPoint: Codable, Sendable, Equatable {
    public let date: Date
    public let latitude, longitude: Double
    public let altitude: Double?
    public let segment: Int
    public let accuracy: Double
    public let verticalAccuracy: Double?

    public init(
        date: Date, latitude: Double, longitude: Double, altitude: Double? = nil,
        segment: Int = 0, accuracy: Double, verticalAccuracy: Double? = nil
    ) {
        self.date = date
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.segment = segment
        self.accuracy = accuracy
        self.verticalAccuracy = verticalAccuracy
    }
}

public struct TrainingSet: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let exerciseID: UUID
    public let exercise, muscleGroup, equipment: String
    public let secondaryMuscles: [String]
    public var weightKg: Double
    public var reps: Int
    public var rpe: Double?
    public var isWarmup: Bool
    public let completedAt: Date
    public var note: String

    init(
        id: UUID = UUID(), movement: Movement, kg: Double, reps: Int, rpe: Double?, warmup: Bool,
        at date: Date, note: String = ""
    ) {
        self.id = id
        exerciseID = movement.id
        exercise = movement.name
        muscleGroup = movement.muscle
        secondaryMuscles = movement.secondary
        equipment = movement.equipment
        weightKg = kg
        self.reps = reps
        self.rpe = rpe
        isWarmup = warmup
        completedAt = date
        self.note = note
    }

    var valid: Bool {
        (0...10_000).contains(weightKg) && (1...10_000).contains(reps) && (rpe.map { (0...10).contains($0) } ?? true)
    }
    public var volumeKg: Double { weightKg * Double(reps) }
    var estimatedMax: Double? {
        guard !isWarmup, weightKg > 0, (1...12).contains(reps) else { return nil }
        return reps == 1 ? weightKg : weightKg * (1 + Double(reps) / 30)
    }
}

public struct TrainingPulse: Sendable, Equatable, Codable {
    public let date: Date
    public let bpm: Int
    public let segment: Int

    public init(date: Date, bpm: Int, segment: Int) {
        self.date = date
        self.bpm = bpm
        self.segment = segment
    }
}

/// Percentages from the original WHOOP export, independent of observed zoneTimes.
public struct ImportedZoneSplit: Codable, Equatable, Sendable {
    public let percentages: [Double?]
    public let duration: Double?

    public init?(percentages: [Double?], duration: Double?) {
        let known = percentages.compactMap { $0 }
        guard percentages.count == 5, !known.isEmpty, known.allSatisfy({ (0...100).contains($0) }) else { return nil }
        self.percentages = percentages
        self.duration = duration.flatMap { $0 > 0 && $0 <= 604800 ? $0 : nil }
    }

    func estimate(zone: Int) -> Double? {
        guard (1...5).contains(zone), percentages.indices.contains(zone - 1),
              let share = percentages[zone - 1], (0...100).contains(share),
              let duration, duration > 0, duration <= 604800 else { return nil }
        return duration * share / 100
    }
}

public struct TrainingRecord: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public var title, sport: String
    public var start, end: Date
    public var seconds, meters: Double
    public var averageBPM, maxBPM: Int?
    public var note: String
    public var isLift: Bool
    public var reviewedLegacyWorkout: Bool?
    /// Only set when a local timer produces this receipt. Absent on manual, imported and older receipts.
    public internal(set) var recordedByNOOP: Bool?
    public var route: [TrainingPoint] = []
    public var sets: [TrainingSet] = []
    /// Decimated for chart display. The source sample stream remains authoritative for scoring.
    public var heartRate: [TrainingPulse] = []
    /// Seconds observed in Rest and zones 1...5. No time is assigned to gaps.
    public var zoneTimes = Array(repeating: 0.0, count: 6)
    /// Zone denominator frozen by the recorder. Older receipts lack this field.
    /// The peak BPM of an individual workout is never a substitute.
    public var zoneMaximumBPM: Int?
    public var importedZones: ImportedZoneSplit?
    public var workingPeriods: [DateInterval] = []
    public var routineID: UUID?
    public var effort: Int?
    public var laps: [TimeInterval] = []
    public var interval: TrainingInterval?
    public var strain: Double?
    public var energyKcal: Double?
    public init(
        id: UUID, title: String, sport: String, start: Date, end: Date,
        seconds: Double? = nil, meters: Double = 0, averageBPM: Int? = nil,
        maxBPM: Int? = nil, note: String = "", isLift: Bool = false
    ) {
        self.id = id
        self.title = title
        self.sport = sport
        self.start = start
        self.end = end
        self.seconds = seconds ?? max(0, end.timeIntervalSince(start))
        self.meters = meters
        self.averageBPM = averageBPM
        self.maxBPM = maxBPM
        self.note = note
        self.isLift = isLift
    }

    public var volumeKg: Double { sets.reduce(0) { $0 + $1.volumeKg } }
}

public struct TrainingInterval: Equatable, Sendable, Codable {
    public var work: Int, recovery: Int, rounds: Int
    public init(work: Int = 60, recovery: Int = 30, rounds: Int = 8) {
        self.work = min(3600, max(5, work))
        self.recovery = min(1800, max(0, recovery))
        self.rounds = min(100, max(1, rounds))
    }

    struct Phase: Equatable {
        let title: String
        let round: Int
        let remaining: Int
        let duration: Int
    }

    /// Position is computed from active time, independent of foreground timer delivery.
    func phase(at seconds: Double) -> Phase? {
        guard seconds.isFinite, seconds >= 0, seconds < Double(rounds * (work + recovery) - recovery) else {
            return nil
        }
        let elapsed = Int(seconds)
        let round = elapsed / (work + recovery) + 1
        let offset = elapsed % (work + recovery)
        if offset < work {
            return Phase(title: "Work", round: round, remaining: work - offset, duration: work)
        }
        return Phase(title: "Recover", round: round, remaining: work + recovery - offset, duration: recovery)
    }
}

struct Movement: Identifiable, Codable, Sendable, Equatable {
    var id = UUID()
    var name, muscle, equipment: String
    var instructions = ""
    var image: String?
    var secondary: [String] = []
    static let catalog: [Movement] = {
        guard let url = Bundle.module.url(forResource: "library", withExtension: "json"),
            let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            let moves = try? JSONDecoder().decode([Movement].self, from: data)
        else { return [] }
        return moves.sorted { $0.name < $1.name }
    }()
    static let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
    static func lookup(_ catalogNumber: Int) -> Self? {
        guard let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012x", catalogNumber)) else {
            return nil
        }
        return byID[id]
    }
}

struct Prescription: Identifiable, Codable, Sendable, Equatable {
    var move: Movement
    var id: UUID { move.id }
    var sets = 3
    var reps = "8–12"
    var restSeconds = 90
    var targetKg: Double?
    var note = ""
    var targetEffort = ""
    var superset: Int?
    var repBounds: ClosedRange<Int>? {
        let counts = reps.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter {
            (1...1000).contains($0)
        }
        guard let low = counts.min(), let high = counts.max() else { return nil }
        return low...high
    }
}

struct Routine: Identifiable, Codable, Sendable, Equatable {
    var id = UUID()
    var name: String
    var items: [Prescription]
    var note = ""
    var mode = "Hypertrophy"
    var summary: String { summary(working: false) }
    func summary(working: Bool) -> String {
        let sets = items.reduce(0) { $0 + $1.sets }
        let exercises = items.count == 1 ? "1 exercise" : "\(items.count) exercises"
        let label = working ? "working set" : "set"
        return "\(exercises) · \(sets) \(label)" + (sets == 1 ? "" : "s")
    }

    static var starter: [Routine] {
        [("Full body", [43, 25, 27, 334]), ("Upper body", [289, 652, 334, 294]), ("Lower body", [43, 85, 32])]
            .map { name, ids in
                Routine(name: name, items: ids.compactMap { Movement.lookup($0).map { Prescription(move: $0) } })
            }
    }
}

enum TrainingProblem: LocalizedError {
    case stale, missing, invalid, catalog, unsupported, offline, collision
    var errorDescription: String? {
        switch self {
        case .stale: "Your training source changed. Open Train again."
        case .missing: "This workout isn’t available in the current history."
        case .invalid: "Check the times, sets and weights before saving."
        case .catalog: "The exercise library is unavailable."
        case .unsupported: "This training file cannot be read safely. Your original data is unchanged."
        case .offline: "Training storage isn’t connected yet."
        case .collision: "Finish or discard the current workout first."
        }
    }
}
