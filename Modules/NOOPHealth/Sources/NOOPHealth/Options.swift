import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPTraining

enum HealthFeed: String, CaseIterable, Codable, Hashable, Sendable {
    case steps, weight, active, basal, fat, lean, bmi, vo2
    case water, caffeine, dailyPulse, dailyResting, dailySDNN, dailyOxygen, dailyRespiration
    case workout, route, distance, workoutEnergy
    case heartRate, resting, variability, oxygen, respiration, sleep
    static let legacy: Set<Self> = [.steps, .weight, .active, .basal]
    static let vitals: Set<Self> = [.dailyPulse, .dailyResting, .dailySDNN, .dailyOxygen, .dailyRespiration]
    // A read selection never implies permission to export the same underlying type.
    static let reads: Set<Self> = legacy.union([.fat, .lean, .bmi, .vo2, .water, .caffeine]).union(vitals)
    static let imports = reads.subtracting([.dailyPulse])
    static let additions: Set<Self> = [.route, .workoutEnergy, .distance]
    static let signals: Set<Self> = [.heartRate, .resting, .variability, .oxygen, .respiration, .sleep]
    static let exports = signals.union(additions).union([.workout])
    var title: String {
        switch self {
        case .steps: "Steps"
        case .weight: "Body weight"
        case .active: "Active energy"
        case .basal: "Resting energy"
        case .fat: "Body fat"
        case .lean: "Lean mass"
        case .bmi: "Body mass index"
        case .vo2: "Cardio fitness (VO₂ max)"
        case .water: "Water"
        case .caffeine: "Caffeine"
        case .dailyPulse: "Average and peak heart rate"
        case .dailyResting: "Resting heart rate"
        case .dailySDNN: "Heart rate variability (SDNN)"
        case .dailyOxygen: "Blood oxygen"
        case .dailyRespiration: "Respiratory rate"
        case .workout: "Completed workouts"
        case .route: "GPS routes"
        case .distance: "Walk, run, ride and swim distance"
        case .workoutEnergy: "Workout calories"
        case .heartRate: "Heart rate"
        case .resting: "Resting heart rate"
        case .variability: "Heart rate variability (SDNN)"
        case .oxygen: "Blood oxygen"
        case .respiration: "Respiratory rate"
        case .sleep: "Sleep stages"
        }
    }
}

struct HealthOptions: Sendable, Codable, Equatable {
    static let key = "appleHealth.v3"
    static let legacyRequest = "healthKit.permissionRequestCompleted.v1"
    private(set) var starts: [HealthFeed: Date] = [:]
    var history: Bool?
    var reviewsHistory: Bool { history == true && !reads.isEmpty }
    var enabled: Set<HealthFeed> { Set(starts.keys) }
    var reads: Set<HealthFeed> { enabled.intersection(HealthFeed.reads) }
    var imports: Set<HealthFeed> { enabled.intersection(HealthFeed.imports) }
    var writes: Set<HealthFeed> { enabled.intersection(HealthFeed.exports) }
    func permits(_ field: HealthFeed, at time: Date) -> Bool {
        guard let start = starts[field], start <= time else { return false }
        return !HealthFeed.additions.contains(field) || permits(.workout, at: time)
    }

    mutating func apply(_ selection: Set<HealthFeed>, at now: Date) {
        let fields = selection.contains(.workout) ? selection : selection.subtracting(HealthFeed.additions)
        starts = Dictionary(uniqueKeysWithValues: fields.map { ($0, starts[$0] ?? now) })
    }

    // Only an original library can resume pre-scope grants. Otherwise
    // retrying an old job under a different sync key could duplicate it.
    static func key(for session: SourceSession) -> String {
        session.store.restoredLibraryID == nil ? key : key + ".restored"
    }

    static func load(_ session: SourceSession) async throws -> Self {
        try await session.load(Self.self, in: "settings", for: key(for: session)) ?? Self()
    }
}

struct HealthRow: Sendable, Equatable, Codable {
    let field: HealthFeed
    let start, end: Date
    let value: Double
    var stage: String?
    func key(_ prefix: String) -> String {
        let stamp = field == .heartRate ? Int(start.timeIntervalSince1970 / 60) : Int(start.timeIntervalSince1970 * 1000)
        return "\(prefix).\(field.rawValue).\(stamp)"
    }
}

enum HealthFailure: Error { case unavailable, permissions, session, invalid, incomplete }

typealias Fence = @MainActor @Sendable () async throws -> Void
typealias ReadUpdate = @MainActor @Sendable () async -> Void

/// Only value types cross the platform boundary. Tests use an in-memory implementation.
@MainActor
protocol HealthPort: AnyObject {
    var available: Bool { get }
    func request(_ fields: Set<HealthFeed>) async throws
    func allows(_ field: HealthFeed) -> Bool
    func readings(_ fields: Set<HealthFeed>, from: Date, to: Date, current: Bool) async throws -> HealthReadings
    func delta(_ field: HealthFeed, since: Date, cursor: Data?) async throws -> HealthDelta
    func observe(_ fields: Set<HealthFeed>, update: @escaping ReadUpdate) async throws
    func unsubscribe(_ fields: Set<HealthFeed>) async
    func stop()
    func sharedWorkouts(from: Date, to: Date, scope: HealthScope) async throws -> [SharedWorkout]
    func save(_ rows: [HealthRow], prefix: String, revision: Int, check: @escaping Fence) async throws
    func workout(_ training: TrainingRecord, key: String, extras: Set<HealthFeed>, segments: [[TrainingPoint]],
                 check: @escaping Fence) async throws
}
