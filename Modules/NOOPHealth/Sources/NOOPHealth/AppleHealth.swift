#if os(iOS)
import Foundation
import HealthKit
import NOOPPipeline
import NOOPTraining

extension HealthFeed {
    var types: [HKSampleType] {
        switch self {
        case .steps: [HKQuantityType(.stepCount)]
        case .weight: [HKQuantityType(.bodyMass)]
        case .fat: [HKQuantityType(.bodyFatPercentage)]
        case .lean: [HKQuantityType(.leanBodyMass)]
        case .bmi: [HKQuantityType(.bodyMassIndex)]
        case .vo2: [HKQuantityType(.vo2Max)]
        case .water: [HKQuantityType(.dietaryWater)]
        case .caffeine: [HKQuantityType(.dietaryCaffeine)]
        case .active, .workoutEnergy: [HKQuantityType(.activeEnergyBurned)]
        case .basal: [HKQuantityType(.basalEnergyBurned)]
        case .workout: [HKObjectType.workoutType()]
        case .route: [HKSeriesType.workoutRoute()]
        case .distance: [HKQuantityType(.distanceWalkingRunning), HKQuantityType(.distanceCycling), HKQuantityType(.distanceSwimming)]
        case .heartRate, .dailyPulse: [HKQuantityType(.heartRate)]
        case .resting, .dailyResting: [HKQuantityType(.restingHeartRate)]
        case .variability, .dailySDNN: [HKQuantityType(.heartRateVariabilitySDNN)]
        case .oxygen, .dailyOxygen: [HKQuantityType(.oxygenSaturation)]
        case .respiration, .dailyRespiration: [HKQuantityType(.respiratoryRate)]
        case .sleep: [HKCategoryType(.sleepAnalysis)]
        }
    }

    var unit: HKUnit {
        switch self {
        case .steps: .count()
        case .weight, .lean: .gramUnit(with: .kilo)
        case .fat, .dailyOxygen: .percent()
        case .water: .literUnit(with: .milli)
        case .caffeine: .gramUnit(with: .milli)
        case .bmi: .count()
        case .vo2: HKUnit.literUnit(with: .milli).unitDivided(by: .gramUnit(with: .kilo)).unitDivided(by: .minute())
        case .active, .basal, .workoutEnergy: .kilocalorie()
        case .variability, .dailySDNN: .secondUnit(with: .milli)
        case .oxygen: .percent()
        case .distance: .meter()
        default: .count().unitDivided(by: .minute())
        }
    }
}

/// HealthKit gives each observer callback one completion block. Sole ownership
/// passes to one task, which finishes even after the source is retired.
private final class Completion: @unchecked Sendable {
    let finish: HKObserverQueryCompletionHandler
    init(_ completion: @escaping HKObserverQueryCompletionHandler) { finish = completion }
}

@MainActor
final class AppleHealth: HealthPort {
    lazy var store = HKHealthStore()
    var available: Bool { HKHealthStore.isHealthDataAvailable() }
    private var observers: [HKObserverQuery] = []
    private(set) var observation = UUID()

    func request(_ fields: Set<HealthFeed>) async throws {
        let reads = fields.intersection(HealthFeed.reads)
        let writes = fields.intersection(HealthFeed.exports)
        // Read back only own workouts/routes by sync ID for a crash-safe retry.
        let lookup = writes.intersection([.workout, .route])
        let readable: Set<HKObjectType> = Set(reads.union(lookup).flatMap(\.types))
        try await store.requestAuthorization(toShare: Set(writes.flatMap(\.types)), read: readable)
    }

    func allows(_ field: HealthFeed) -> Bool {
        field.types.allSatisfy { store.authorizationStatus(for: $0) == .sharingAuthorized }
    }

    var otherSources: NSPredicate {
        NSCompoundPredicate(notPredicateWithSubpredicate: HKQuery.predicateForObjects(from: .default()))
    }

    func observe(_ fields: Set<HealthFeed>, update: @escaping ReadUpdate) async throws {
        stop()
        let token = observation
        var backgroundFailure = false
        for type in fields.flatMap(\.types) {
            guard token == observation else { throw HealthFailure.session }
            let observer = HKObserverQuery(sampleType: type, predicate: otherSources) { _, finish, error in
                guard error == nil else { finish(); return }
                let completion = Completion(finish)
                Task {
                    defer { completion.finish() }
                    await update()
                }
            }
            observers.append(observer)
            store.execute(observer)
            do { try await store.enableBackgroundDelivery(for: type, frequency: .hourly) }
            catch { backgroundFailure = true }
        }
        if backgroundFailure { throw HealthFailure.unavailable }
    }

    func unsubscribe(_ fields: Set<HealthFeed>) async {
        guard available else { return }
        for type in fields.intersection(HealthFeed.imports).flatMap(\.types) {
            try? await store.disableBackgroundDelivery(for: type)
        }
    }

    func stop() {
        observation = UUID()
        for observer in observers { store.stop(observer) }
        observers.removeAll()
    }

    static func metadata(_ key: String, _ revision: Int = 1) -> [String: Any] {
        [HKMetadataKeySyncIdentifier: key, HKMetadataKeySyncVersion: revision]
    }

    func save(_ rows: [HealthRow], prefix: String, revision: Int, check: @escaping Fence) async throws {
        guard let field = rows.first?.field, HealthFeed.signals.contains(field),
              rows.allSatisfy({ $0.field == field && ($0.stage != nil) == (field == .sleep) })
        else { throw HealthFailure.invalid }
        let samples: [HKSample] = try rows.map { row in
            guard row.end >= row.start, row.value.isFinite else { throw HealthFailure.invalid }
            let metadata = Self.metadata(row.key(prefix), revision)
            if let stage = row.stage {
                let value: HKCategoryValueSleepAnalysis
                switch stage {
                case "asleep": value = .asleepUnspecified
                case "light": value = .asleepCore
                case "deep": value = .asleepDeep
                case "rem": value = .asleepREM
                case "awake": value = .awake
                default: throw HealthFailure.invalid
                }
                return HKCategorySample(type: HKCategoryType(.sleepAnalysis), value: value.rawValue,
                                        start: row.start, end: row.end, metadata: metadata)
            }
            guard let type = row.field.types.first as? HKQuantityType else { throw HealthFailure.invalid }
            let value = HKQuantity(unit: row.field.unit, doubleValue: row.value)
            return HKQuantitySample(type: type, quantity: value, start: row.start, end: row.end, metadata: metadata)
        }
        try await check()
        guard allows(field) else { throw HealthFailure.permissions }
        try await store.save(samples)
    }
}
#endif
