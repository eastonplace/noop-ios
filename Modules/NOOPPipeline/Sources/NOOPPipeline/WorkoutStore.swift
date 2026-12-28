import Foundation
import NOOPLogic
import NOOPMetrics
@_spi(Training) import NOOPStorage
import NOOPTraining

public extension SourceSession {
    private func stored(_ session: TrainingRecord, bytes: Data? = nil) throws -> StoredWorkout {
        guard session.start < session.end, session.seconds.isFinite, session.seconds >= 0,
              session.meters.isFinite, session.meters >= 0 else { throw StorageError.invalid("workout bounds") }
        let zoneData = try JSONEncoder().encode(session.zoneTimes)
        return StoredWorkout(id: session.id, start: session.start, end: session.end,
                                sport: session.sport, origin: session.isLift ? "lifting" : "noop",
                                duration: session.seconds, energyKcal: session.energyKcal, averageHR: session.averageBPM,
                                maxHR: session.maxBPM, strain: session.strain.map { min(100, max(0, $0 * 100 / 21)) },
                                strainVersion: 2, distanceM: session.meters > 0 ? session.meters : nil,
                                notes: session.note.isEmpty ? nil : session.note, zonesJSON: String(decoding: zoneData, as: UTF8.self),
                                payload: try bytes ?? PropertyListEncoder().encode(session))
    }

    func record(_ session: TrainingRecord, exportToHealth: Bool = false, sharing: RunSharing? = nil) async throws {
        let row = try stored(session)
        // An upload to HealthKit is independently retryable and does not determine whether a workout is saved.
        let payload = try JSONEncoder().encode(session.end)
        let queues = exportToHealth && session.eligibleForSensorAnalysis ? ["finished", "health.export"] : ["finished"]
        let jobs = queues.map { BlobChange(namespace: $0, id: session.id.uuidString, data: payload) }
        var post: Data?
        if let sharing, sharing.since.timeIntervalSince1970.isFinite, session.start > sharing.since,
           source.kind == "liveBLE", source.peripheralID != nil, !store.isIsolated, StravaRun.isEligible(session) {
            post = try JSONEncoder().encode(RunPost(id: session.id, sharing: sharing, start: session.start))
        }
        try await store.save(row, for: token, blobs: jobs, newRunPost: post)
    }

    /// Receipt and attachment can be equivalent property lists with different
    /// key ordering. Compare decoded values, then guard each original byte string.
    @discardableResult
    func correctLift(_ corrected: TrainingRecord, expectedReceipt: Data, expectedTimeline: Data,
                     changes: [String: Data?]) async throws -> Bool {
        try await check()
        let decoder = PropertyListDecoder()
        let old = try decoder.decode(TrainingRecord.self, from: expectedReceipt)
        let key = "training.workout.\(corrected.id.uuidString)"
        guard old.isLift, old.eligibleForSensorAnalysis, !old.sets.isEmpty,
              !corrected.sets.isEmpty, changes.count == 2,
              let data = changes[key] ?? nil, let timeline = changes["training.timeline.v1"] ?? nil,
              try decoder.decode(TrainingRecord.self, from: data) == corrected else {
            throw StorageError.protectedRecord
        }
        let changed = old.sets != corrected.sets
        var allowed = old
        allowed.title = corrected.title
        allowed.note = corrected.note
        allowed.effort = corrected.effort
        if changed {
            allowed.sets = corrected.sets
            allowed.strain = corrected.strain
            allowed.energyKcal = corrected.energyKcal
            allowed.zoneTimes = corrected.zoneTimes
        }
        guard allowed == corrected, corrected != old else { throw StorageError.protectedRecord }
        guard let attachment = try await store.workoutPayload(id: old.id, source: id),
              try decoder.decode(TrainingRecord.self, from: attachment) == old else { throw StorageError.concurrentChange }
        try await store.correctLift(stored(corrected, bytes: data), for: token, expectedAttachment: attachment,
                                    expectedReceipt: expectedReceipt, expectedTimeline: expectedTimeline,
                                    timeline: timeline, scoringChanged: changed)
        return changed
    }

    func loadRecorded(_ id: UUID) async throws -> TrainingRecord? {
        guard let bytes = try await store.workoutPayload(id: id, source: self.id) else { return nil }
        let result = try PropertyListDecoder().decode(TrainingRecord.self, from: bytes)
        guard result.id == id else { throw StorageError.invalid("workout identity") }
        try await check()
        return result
    }

    func pastWorkouts(before end: Date = Date()) async throws -> [TrainingRecord] {
        var cursor: HealthStore.WorkoutCursor?
        var records: [UUID: StoredWorkout] = [:]
        repeat {
            try Task.checkCancellation()
            let page = try await store.workoutPage(before: end, for: token, after: cursor)
            for row in page.items { records[row.id] = row }
            cursor = page.next
        } while cursor != nil
        try await check()
        return records.values.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start
        }.map {
            var w = TrainingRecord(id: $0.id, title: $0.sport, sport: $0.sport, start: $0.start, end: $0.end,
                                   seconds: $0.duration, meters: $0.distanceM ?? 0, averageBPM: $0.averageHR,
                                   maxBPM: $0.maxHR, note: $0.notes ?? "", isLift: ["lifting", "import.hevy", "import.liftosaur"].contains($0.origin))
            w.strain = $0.strain.map { $0 * 0.21 }
            w.energyKcal = $0.energyKcal
            switch $0.trainingZones {
            case .seconds(let times): w.zoneTimes = times
            case .whoopPercentages(let shares): w.importedZones = ImportedZoneSplit(percentages: shares, duration: $0.duration)
            case nil: break
            }
            return w
        }
    }

    func legacyZones(for record: TrainingRecord) async throws -> ImportedZoneSplit? {
        guard !record.isLift, record.recordedByNOOP != true,
              store.legacyUpgrade != nil || record.zoneTimes.contains(where: { $0 > 0 }) else { return nil }
        guard let row = try await matchingWorkout(record),
              case .whoopPercentages(let shares) = row.trainingZones else { return nil }
        // Only reinterpret a nonzero cache when it is the exact array the
        // CSV importer produced. Leave independent measurements intact.
        if !record.zoneTimes.allSatisfy({ $0 == 0 }) {
            guard row.origin == "import.whoop", row.zoneSplit == .seconds(record.zoneTimes) else { return nil }
        }
        return ImportedZoneSplit(percentages: shares, duration: row.duration)
    }

    private func matchingWorkout(_ record: TrainingRecord) async throws -> StoredWorkout? {
        try await check()
        let rows = try await store.workouts(from: record.start, to: record.start.addingTimeInterval(1),
                                            source: id, includePayload: false)
        try await check()
        return rows.first { $0.id == record.id && $0.sport == record.sport &&
            $0.start == record.start && $0.end == record.end }
    }

    private func workoutSamples(_ record: TrainingRecord, recovery: Bool,
                                linkedPeriods: [DateInterval]? = nil) async throws -> [MetricSample] {
        guard record.eligibleForSensorAnalysis else {
            throw StorageError.invalid("workout duration")
        }
        let legacy = linkedPeriods == nil ? false : try await verifyReviewSource()
        let end = record.end.addingTimeInterval(recovery ? 316 : 0)
        var stream = InputStream(day: record.start)
        var period = 0
        var wear: [(at: Date, off: Bool)] = []
        for kind in [SampleKind.heartRate, .worn] {
            var cursor = record.start
            while cursor < end {
                try Task.checkCancellation()
                let boundary = min(cursor.addingTimeInterval(14_400), end)
                let samples = try await store.samples(kind, from: cursor, to: boundary, source: id, limit: 250_000)
                guard samples.count < 250_000 else { throw StorageError.invalid("workout sample density") }
                if let periods = linkedPeriods {
                    stream.append(samples.filter { row in
                        guard validSignalSource(row, legacy: legacy) else { return false }
                        if kind == .worn {
                            guard row.value == 0 || row.value == 1 else { return false }
                            let off = row.value == 0
                            if (wear.last?.off ?? false) != off { wear.append((row.timestamp, off)) }
                            return true
                        }
                        // Filter before InputStream groups by whole second.
                        // Otherwise a pulse just after a fractional pause or
                        // finish could take precedence over an active pulse.
                        while period < periods.count, row.timestamp >= periods[period].end { period += 1 }
                        if period < periods.count { return row.timestamp >= periods[period].start }
                        return floor(row.timestamp.timeIntervalSince1970) >= record.end.timeIntervalSince1970
                    })
                } else {
                    stream.append(samples)
                }
                cursor = boundary
            }
        }
        var values = try stream.finish(beats: [])
        if !wear.isEmpty {
            var next = 0
            values.removeAll { sample in
                while next < wear.count, wear[next].at < sample.at.addingTimeInterval(1) { next += 1 }
                return next > 0 && wear[next - 1].off
            }
        }
        try await check()
        return values
    }

    /// Fetch an active source's actual pulse only on drilldown. A file
    /// attachment or overlapping workout is not proof of a linked sensor.
    func heartDetails(for record: TrainingRecord, profile: AthleteProfile) async throws -> WorkoutHeartDetails {
        guard source.id != "apple-health", !source.id.hasSuffix("-noop"),
              record.eligibleForSensorAnalysis, let periods = record.heartPeriods,
              let row = try await matchingWorkout(record), !row.origin.hasPrefix("import."),
              abs((row.duration ?? row.end.timeIntervalSince(row.start)) - record.seconds) <= 0.001
        else { throw StorageError.invalid("workout link") }
        let samples = try await workoutSamples(record, recovery: true, linkedPeriods: periods)
        let report = MetricsEngine.workout(samples: samples, periods: periods, profile: profile)
        let details = try WorkoutHeartDetails(record: record, samples: samples,
            currentMaximum: Int(profile.effectiveMaximumHR.rounded()), recovery: report.recovery)
        try await check()
        return details
    }

    func analyze(_ record: TrainingRecord, profile: AthleteProfile, recovery: Bool = false) async throws -> WorkoutReport {
        let values = try await workoutSamples(record, recovery: recovery)
        var periods = record.workingPeriods
        if periods.isEmpty { periods.append(DateInterval(start: record.start, end: record.end)) }
        return MetricsEngine.workout(samples: values, periods: periods, profile: profile, sets: record.lifts(profile))
    }

    func enrich(_ record: TrainingRecord, profile: AthleteProfile) async throws -> TrainingRecord {
        // A recovered clock can predate available sensor history, or have
        // no source. Retain what the person actually logged in those cases.
        guard record.eligibleForSensorAnalysis else { try await check(); return record }
        let result = try await analyze(record, profile: profile)
        var updated = record
        if let strain = result.strain { updated.strain = strain }
        if let calories = result.energyKcal { updated.energyKcal = calories }
        // A new recorder owns its frozen zones, including sensor gaps. The
        // scoring model accepts longer gaps and may have a newer profile.
        if record.zoneMaximumBPM == nil, result.zoneSeconds.reduce(0, +) > 0 {
            updated.zoneTimes = result.zoneSeconds
        }
        return updated
    }
}

extension StoredWorkout {
    /// The CSV importer converted percentages to seconds before storing a
    /// six-element array. Undo only that known conversion. It filled omitted
    /// columns with zero, so those slots cannot be called measured zeroes.
    @_spi(Coach) public var trainingZones: ZoneSplit? {
        let split = zoneSplit
        guard origin == "import.whoop", case .seconds(let times) = split else { return split }
        let elapsed = end.timeIntervalSince(start)
        guard elapsed > 0, elapsed <= 604_800, times.first == 0, times.contains(where: { $0 > 0 }),
              times.allSatisfy({ $0 <= elapsed }) else { return nil }
        let shares: [Double?] = times.dropFirst().map { seconds in
            guard seconds > 0 else { return nil }
            return seconds / elapsed * 100
        }
        return .whoopPercentages(shares)
    }
}

extension TrainingRecord {
    public var eligibleForSensorAnalysis: Bool {
        reviewedLegacyWorkout != true && start < end && end.timeIntervalSince(start) <= 7 * 86400
    }

    func lifts(_ profile: AthleteProfile) -> [StrengthSet] {
        guard isLift else { return [] }
        return sets.map {
            StrengthSet(exercise: $0.exercise, muscleGroup: $0.muscleGroup, equipment: $0.equipment,
                        secondaryMuscles: $0.secondaryMuscles, weightKg: $0.weightKg, reps: $0.reps,
                        rpe: $0.rpe, isWarmup: $0.isWarmup, bodyweightKg: profile.weightKg)
        }
    }

    func muscularLoad(_ profile: AthleteProfile) -> Double {
        StrengthLoad.muscular(sets: lifts(profile), bodyweightKg: profile.weightKg)
    }
}
