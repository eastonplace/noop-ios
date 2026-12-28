#if os(iOS)
import CoreLocation
import Foundation
import HealthKit
import NOOPTraining

private extension TrainingRecord {
    var activity: HKWorkoutActivityType {
        if isLift { return .traditionalStrengthTraining }
        switch sport {
        case "Running", "Treadmill run": return .running
        case "Walking", "Treadmill walk": return .walking
        case "Hiking": return .hiking
        case "Cycling", "Indoor cycle": return .cycling
        case "Rowing", "Row machine": return .rowing
        case "Open-water swim", "Pool swim": return .swimming
        case "Skiing": return .downhillSkiing
        case "Snowboarding": return .snowboarding
        case "Strength", "Weightlifting", "Bodybuilding": return .traditionalStrengthTraining
        case "HIIT": return .highIntensityIntervalTraining
        case "Elliptical": return .elliptical
        case "Yoga": return .yoga
        case "Pilates": return .pilates
        case "Boxing": return .boxing
        case "Basketball": return .basketball
        case "Soccer": return .soccer
        case "Baseball": return .baseball
        case "Badminton": return .badminton
        case "Tennis", "Padel": return .tennis
        case "Squash": return .squash
        case "Racquetball": return .racquetball
        case "Table tennis": return .tableTennis
        case "Volleyball": return .volleyball
        case "Martial arts": return .martialArts
        case "Dancing": return .socialDance
        case "Golf": return .golf
        case "Climbing": return .climbing
        case "Stretching": return .flexibility
        case "Pickleball": return .pickleball
        case "Bowling": return .bowling
        default: return .other
        }
    }

    var distanceType: HKQuantityType? {
        switch activity {
        case .cycling: HKQuantityType(.distanceCycling)
        case .swimming: HKQuantityType(.distanceSwimming)
        case .running, .walking, .hiking: HKQuantityType(.distanceWalkingRunning)
        default: nil
        }
    }

    var configuration: HKWorkoutConfiguration {
        let config = HKWorkoutConfiguration()
        config.activityType = activity
        switch sport {
        case "Pool swim": config.swimmingLocationType = .pool
        case "Open-water swim": config.swimmingLocationType = .openWater
        default: break
        }
        switch sport {
        case "Running", "Walking", "Hiking", "Cycling", "Rowing", "Open-water swim", "Skiing", "Snowboarding":
            config.locationType = .outdoor
        case "Indoor cycle", "Pool swim", "Treadmill run", "Treadmill walk", "Row machine", "Elliptical":
            config.locationType = .indoor
        default: config.locationType = .unknown
        }
        return config
    }
}

extension AppleHealth {
    private func matching(_ key: String) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForObjects(withMetadataKey: HKMetadataKeySyncIdentifier, allowedValues: [key])
        ])
    }

    private func createWorkout(_ training: TrainingRecord, key: String, extras: Set<HealthFeed>,
                               check: @escaping Fence) async throws -> HKWorkout {
        let builder = HKWorkoutBuilder(healthStore: store, configuration: training.configuration, device: nil)
        var quantities: [HKQuantitySample] = []
        func add(_ type: HKQuantityType, _ unit: HKUnit, _ value: Double) throws {
            guard store.authorizationStatus(for: type) == .sharingAuthorized else { throw HealthFailure.permissions }
            let quantity = HKQuantity(unit: unit, doubleValue: value)
            quantities.append(HKQuantitySample(type: type, quantity: quantity, start: training.start, end: training.end,
                                                metadata: Self.metadata(key + "." + type.identifier)))
        }
        if extras.contains(.distance), let type = training.distanceType, training.meters > 0, training.meters.isFinite {
            try add(type, .meter(), training.meters)
        }
        if extras.contains(.workoutEnergy), let calories = training.energyKcal, calories > 0, calories.isFinite {
            try add(HKQuantityType(.activeEnergyBurned), .kilocalorie(), calories)
        }
        try await check()
        try await builder.beginCollection(at: training.start)
        do {
            try await builder.addMetadata(Self.metadata(key))
            if !quantities.isEmpty { try await builder.addSamples(quantities) }
            let events = Projection.pauses(training).flatMap { pause in
                [HKWorkoutEvent(type: .pause, dateInterval: DateInterval(start: pause.start, duration: 0), metadata: nil),
                 HKWorkoutEvent(type: .resume, dateInterval: DateInterval(start: pause.end, duration: 0), metadata: nil)]
            }
            if !events.isEmpty { try await builder.addWorkoutEvents(events) }
            try await builder.endCollection(at: training.end)
            try await check()
            guard allows(.workout) else { throw HealthFailure.permissions }
            for sample in quantities where store.authorizationStatus(for: sample.quantityType) != .sharingAuthorized {
                throw HealthFailure.permissions
            }
            guard let workout = try await builder.finishWorkout() else { throw HealthFailure.incomplete }
            return workout
        } catch {
            builder.discardWorkout()
            throw error
        }
    }

    func workout(_ training: TrainingRecord, key: String, extras: Set<HealthFeed>,
                 segments: [[TrainingPoint]], check: @escaping Fence) async throws {
        guard allows(.workout) else { throw HealthFailure.permissions }
        let query = HKSampleQueryDescriptor(predicates: [.workout(matching(key))], sortDescriptors: [], limit: 2)
        let saved = try await query.result(for: store)
        try await check()
        let workout: HKWorkout
        if let existing = saved.first {
            let shared = SharedWorkout(id: training.id, start: existing.startDate, end: existing.endDate,
                                       repeated: saved.count > 1)
            guard training.start < training.end,
                  shared.status(local: DateInterval(start: training.start, end: training.end)) == .matched else {
                // Never pair a new route with a changed or ambiguous prior export.
                throw HealthFailure.incomplete
            }
            workout = existing
        } else {
            workout = try await createWorkout(training, key: key, extras: extras, check: check)
        }

        // Independent builders keep pause boundaries out of the GPS line. A
        // failed segment can retry without writing a second workout or route.
        for (index, samples) in segments.enumerated() {
            try await check()
            guard extras.contains(.route), allows(.route) else { throw HealthFailure.permissions }
            let routeID = key + ".segment.\(index)"
            let query = HKSampleQueryDescriptor(predicates: [.workoutRoute(matching(routeID))], sortDescriptors: [], limit: 1)
            if try await !query.result(for: store).isEmpty { continue }
            let builder = HKWorkoutRouteBuilder(healthStore: store, device: nil)
            for i in stride(from: 0, to: samples.count, by: 250) {
                try await check()
                let points = samples[i..<min(i + 250, samples.count)].map {
                    CLLocation(coordinate: CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude),
                               altitude: $0.altitude ?? 0, horizontalAccuracy: $0.accuracy,
                               verticalAccuracy: $0.altitude == nil ? -1 : ($0.verticalAccuracy ?? -1),
                               timestamp: $0.date)
                }
                try await builder.insertRouteData(points)
            }
            try await check()
            guard allows(.route) else { throw HealthFailure.permissions }
            guard allows(.workout) else { throw HealthFailure.permissions }
            _ = try await builder.finishRoute(with: workout, metadata: Self.metadata(routeID))
        }
    }
}
#endif
