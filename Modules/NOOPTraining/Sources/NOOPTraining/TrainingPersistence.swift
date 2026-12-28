import Foundation

/// Uses only the host's source-bound transactional store. Index and live writes are
/// serialized by TrainingModel. Only a source-bound transaction can correct a saved Lift receipt.
actor TrainingPersistence {
    typealias Read = @Sendable (String) async throws -> Data?
    typealias Write = @Sendable (String, Data) async throws -> Void
    typealias WriteDraft = @Sendable (Data, [String: Data], UUID?) async throws -> Void
    typealias Complete = @Sendable (TrainingRecord) async throws -> Void
    typealias Enrich = @Sendable (TrainingRecord) async throws -> TrainingRecord
    typealias Reconcile = @Sendable (Set<UUID>, [String: Data?]) async throws -> Void
    let removedImportWorkouts: @Sendable () async throws -> Set<UUID>
    let reconcileRemovedWorkouts: Reconcile?
    let read: Read
    let write: Write
    let writeDraft: WriteDraft?
    let complete: Complete
    let legacyLift: @Sendable () async throws -> Data?
    let legacyWorkouts: @Sendable () async throws -> [TrainingRecord]
    let legacyZones: @Sendable (TrainingRecord) async throws -> ImportedZoneSplit?
    let enrich: Enrich
    let loadRecorded: @Sendable (UUID) async throws -> TrainingRecord?
    static let indexKey = "training.timeline.v1"
    static let pendingImportKey = "training.import.pending.v1"
    static let activeKey = "training.draft.v1"
    static func recordKey(_ id: UUID) -> String { "training.workout.\(id.uuidString)" }
    static func routeKey(_ id: UUID, _ index: Int) -> String { "training.route.\(id.uuidString).\(index)" }
    private var isValid = true

    init(
        load: @escaping Read, save: @escaping Write, saveDraft: WriteDraft? = nil, complete: @escaping Complete,
        legacyLift: @escaping @Sendable () async throws -> Data?,
        legacyWorkouts: @escaping @Sendable () async throws -> [TrainingRecord],
        legacyZones: @escaping @Sendable (TrainingRecord) async throws -> ImportedZoneSplit? = { _ in nil },
        enrich: @escaping Enrich,
        loadRecorded: @escaping @Sendable (UUID) async throws -> TrainingRecord?,
        removedImportWorkouts: @escaping @Sendable () async throws -> Set<UUID> = { [] },
        reconcileRemovedWorkouts: Reconcile? = nil
    ) {
        read = load
        write = save
        writeDraft = saveDraft
        self.complete = complete
        self.legacyLift = legacyLift
        self.legacyWorkouts = legacyWorkouts
        self.legacyZones = legacyZones
        self.enrich = enrich
        self.loadRecorded = loadRecorded
        self.removedImportWorkouts = removedImportWorkouts
        self.reconcileRemovedWorkouts = reconcileRemovedWorkouts
    }

    private struct Draft: Codable {
        var current: TrainingSession?
    }

    func invalidate() { isValid = false }

    func verify() throws {
        guard isValid else { throw TrainingProblem.stale }
        try Task.checkCancellation()
    }

    private func encode<T: Encodable>(_ value: T, key: String) async throws {
        try verify()
        let bytes = try PropertyListEncoder().encode(value)
        try await write(key, bytes)
        try verify()
    }

    private func decode<T: Decodable>(_ type: T.Type, key: String) async throws -> T? {
        try verify()
        let payload = try await read(key)
        try verify()
        return try payload.map { try PropertyListDecoder().decode(type, from: $0) }
    }

    /// Before releasing the host, rule out an active recording. A saved draft
    /// is tiny on an idle install. Never decode a timeline solely as a probe.
    func restore(maxHR: Int, idle: (@Sendable () -> Void)?) async throws -> (TrainingIndex, TrainingSession?) {
        let draft = try await decode(Draft.self, key: Self.activeKey)
        if let draft, draft.current == nil { idle?() }
        if let index = try await decode(TrainingIndex.self, key: Self.indexKey) {
            let checked = try index.validated()
            guard let draft else { throw TrainingProblem.missing }
            var activity = draft.current
            // Crash after committing the index but before clearing the draft.
            if let current = activity, checked.summaries.contains(where: { $0.id == current.id }) {
                try await clear(current)
                activity = nil
            }
            if var current = activity {
                guard (0...10_000).contains(current.track.blocks),
                    current.heart.zoneTimes.count == 6,
                    current.activeSeconds >= 0, current.activeSeconds.isFinite,
                    current.sets.allSatisfy(\.valid),
                    Set(current.sets.map(\.id)).count == current.sets.count,
                    current.validInterval
                else { throw TrainingProblem.unsupported }
                current.recoverAfterInterruption(now: .now)
                current.track.cut()
                current.heart.cut()
                activity = current
            }
            return (try await refreshing(checked, onLaunch: true, active: activity?.id), activity)
        }
        // No partially written migration is visible until the timeline marker commits last.
        let legacy = try await legacyLift()
        try verify()
        if let idle, draft == nil {
            // v2 has no dedicated draft. Inspect only the active session field
            // before converting old receipts or requesting the workout table.
            struct Header: Decodable {
                struct Active: Decodable { let id: UUID }
                let activeSession: Active?
            }
            if let legacy {
                let header = try JSONDecoder().decode(Header.self, from: legacy)
                if header.activeSession == nil { idle() }
            } else { idle() }
        }
        guard !Movement.byID.isEmpty else { throw TrainingProblem.catalog }
        var index = TrainingIndex(routines: Routine.starter)
        var activity: TrainingSession?
        var records: [TrainingRecord] = []
        if let legacy {
            (index, activity, records) = try LiftUpgrade.convert(legacy, maxHR: maxHR)
        }
        // An interrupted v2 migration may leave a staged draft without its
        // timeline. Never overwrite an unrelated or orphaned active workout.
        if let previous = draft?.current, previous.id != activity?.id { throw TrainingProblem.missing }
        // v2 stores a Lift receipt and its scored workout separately. Only join an exact
        // receipt UUID and time window, never a guessed title or nearest activity.
        let receipts = Dictionary(uniqueKeysWithValues: records.indices.map { (records[$0].id, $0) })
        try verify()
        let pending = try await pendingImport()
        let removed = try await removedImportWorkouts()
        try verify()
        let workouts = try await legacyWorkouts()
        try verify()
        records.reserveCapacity(records.count + workouts.count)
        for row in workouts where !removed.contains(row.id) {
            guard let i = receipts[row.id] else {
                records.append(row)
                continue
            }
            guard records[i].start == row.start, records[i].end == row.end else { throw TrainingProblem.invalid }
            records[i].strain = row.strain
            records[i].averageBPM = row.averageBPM
            records[i].maxBPM = row.maxBPM
            records[i].energyKcal = row.energyKcal
            records[i].zoneTimes = row.zoneTimes
            records[i].seconds = row.seconds
            if row.note != records[i].title { records[i].note = row.note }
        }
        guard Set(records.map(\.id)).count == records.count,
            !records.contains(where: { $0.id == activity?.id })
        else { throw TrainingProblem.invalid }
        records.sort { $0.start > $1.start }
        activity?.recoverAfterInterruption(now: .now)
        let updated = try await reconcile(index, removed: removed, adding: records, pending: pending, draft: Draft(current: activity))
        return (updated, activity)
    }

    private func pendingImport() async throws -> Data? {
        try verify()
        guard reconcileRemovedWorkouts != nil else { return nil }
        let pending = try await read(Self.pendingImportKey)
        try verify()
        return pending
    }

    func refreshing(_ index: TrainingIndex, onLaunch: Bool = false, active: UUID? = nil) async throws -> TrainingIndex {
        let pending = try await pendingImport()
        let removed = try await removedImportWorkouts()
        try verify()
        // Older timelines may have acknowledged an import after indexing only
        // the newest 10,000 workouts. Repair once even if that nonce is gone.
        let repair = index.completeWorkoutScan != true
        if onLaunch && pending == nil && !repair {
            guard !removed.isEmpty else { return index }
            return try await reconcile(index, removed: removed, adding: [], pending: nil)
        }
        var known = Set(index.summaries.map(\.id))
        // A killed finish can already have a durable workout while the draft
        // still owns its native receipt, plan link and pending completion.
        if let active { known.insert(active) }
        let missing = try await legacyWorkouts().filter { !known.contains($0.id) && !removed.contains($0.id) }
        try verify()
        guard repair || pending != nil || !missing.isEmpty || !removed.isEmpty else { return index }
        return try await reconcile(index, removed: removed, adding: missing, pending: pending)
    }

    // Never infer a deletion from absence in the workout query. The host
    // marks only unchanged import rows that it actually removed. A page can mix
    // those rows with v2 Lift receipts, which remain independently authoritative.
    private func reconcile(
        _ index: TrainingIndex, removed: Set<UUID>, adding rows: [TrainingRecord], pending: Data?, draft: Draft? = nil
    ) async throws -> TrainingIndex {
        var next = index
        next.completeWorkoutScan = true
        var changes: [String: Data?] = [:]
        if !removed.isEmpty {
            guard reconcileRemovedWorkouts != nil else { throw TrainingProblem.unsupported }
            var targets = removed.filter { index.imported?[$0] != nil }
            if index.summaries.contains(where: { $0.isLift && targets.contains($0.id) }),
                let legacy = try await legacyLift()
            {
                struct Receipts: Decodable {
                    struct Receipt: Decodable { let id: UUID }
                    let sessions: [Receipt]
                }
                targets.subtract(try JSONDecoder().decode(Receipts.self, from: legacy).sessions.map(\.id))
            }
            try verify()
            let pages = Set(targets.compactMap { index.imported?[$0] })
            for page in pages {
                let key = "training.legacy.\(page)"
                guard var records = try await decode([TrainingRecord].self, key: key) else {
                    throw TrainingProblem.missing
                }
                records.removeAll { targets.contains($0.id) }
                let bytes = records.isEmpty ? nil : try PropertyListEncoder().encode(records)
                changes.updateValue(bytes, forKey: key)
            }
            next.summaries.removeAll { targets.contains($0.id) }
            for i in next.plans.indices where next.plans[i].completedID.map(targets.contains) == true {
                next.plans[i].completedID = nil
            }
            for id in targets { next.imported?.removeValue(forKey: id) }
        }
        if !rows.isEmpty {
            try await append(rows, to: &next, changes: &changes)
            if draft == nil {
                next.summaries.sort { $0.start > $1.start }
                if next.plans.contains(where: { $0.completedID == nil }) {
                    for row in rows where row.reviewedLegacyWorkout != true {
                        next.match(TrainingSummary(row), routineID: row.routineID, calendar: .current)
                    }
                }
            }
        }
        let timeline = try PropertyListEncoder().encode(next.validated())
        try verify()
        if let reconcileRemovedWorkouts {
            if let draft { changes[Self.activeKey] = try PropertyListEncoder().encode(draft) }
            changes[Self.indexKey] = timeline
            // The host compares and consumes the observed nonce in the same
            // transaction as the timeline, pages and removal acknowledgements.
            if let pending { changes[Self.pendingImportKey] = pending }
            // The host rejects stale batches if an undo or reimport raced our reads.
            try await reconcileRemovedWorkouts(removed, changes)
        } else {
            // Hosts without import undo retain their original index-last protocol.
            for (key, bytes) in changes {
                try verify()
                if let bytes { try await write(key, bytes) }
            }
            if let draft { try await encode(draft, key: Self.activeKey) }
            try verify()
            try await write(Self.indexKey, timeline)
        }
        try verify()
        return next
    }

    private func append(
        _ records: [TrainingRecord], to index: inout TrainingIndex, changes: inout [String: Data?]
    ) async throws {
        // Most legacy rows have only totals. Batch them so 10,000 rows need ~80
        // transactional writes instead of 10,000. Keep large Lift histories bounded.
        var imported = index.imported ?? [:]
        imported.reserveCapacity(imported.count + records.count)
        index.summaries.reserveCapacity(index.summaries.count + records.count)
        var page: [TrainingRecord] = []
        page.reserveCapacity(128)
        let previous = imported.values.max() ?? -1
        guard previous < Int.max - records.count else { throw TrainingProblem.unsupported }
        var number = previous + 1
        var entries = 0
        for record in records {
            if page.count >= 128 || entries >= 2048 {
                changes["training.legacy.\(number)"] = try PropertyListEncoder().encode(page)
                page.removeAll(keepingCapacity: true)
                number += 1
                entries = 0
            }
            page.append(record)
            entries += record.sets.count + record.route.count + record.heartRate.count
            imported[record.id] = number
            // Build the progress index once. Keep full sets in their existing workout payload.
            if record.isLift && record.sets.isEmpty { try verify() }
            if record.isLift, record.sets.isEmpty, let lift = try await loadRecorded(record.id) {
                try verify()
                guard lift.id == record.id, lift.isLift, lift.sets.allSatisfy(\.valid),
                    Set(lift.sets.map(\.id)).count == lift.sets.count
                else { throw TrainingProblem.invalid }
                index.summaries.append(TrainingSummary(lift))
            } else {
                index.summaries.append(TrainingSummary(record))
            }
        }
        if !page.isEmpty { changes["training.legacy.\(number)"] = try PropertyListEncoder().encode(page) }
        index.imported = imported
    }

    private func scored(_ original: TrainingRecord) async throws -> TrainingRecord {
        var record = original
        let enriched = try await enrich(record)
        guard enriched.id == record.id, enriched.zoneTimes.count == 6,
            enriched.zoneTimes.allSatisfy({ $0.isFinite && $0 >= 0 }),
            enriched.energyKcal.map({ $0.isFinite && $0 >= 0 }) ?? true,
            enriched.strain.map({ (0...21).contains($0) }) ?? true
        else { throw TrainingProblem.invalid }
        record.zoneTimes = enriched.zoneTimes
        record.strain = enriched.strain
        record.energyKcal = enriched.energyKcal
        return record
    }

    /// The host atomically compares the old receipt and timeline, replaces both
    /// copies of the workout, and marks its score inputs dirty in the same source.
    typealias Correct = @Sendable (TrainingRecord, Data, Data, [String: Data?]) async throws -> Void

    func correcting(_ draft: LiftCorrection, in index: TrainingIndex, commit: Correct) async throws
        -> (TrainingRecord, TrainingIndex)
    {
        try verify()
        let original = draft.original
        let key = Self.recordKey(original.id)
        guard index.imported?[original.id] == nil,
            let position = index.summaries.firstIndex(where: { $0.id == original.id && $0.isLift }),
            let payload = try await read(key),
            try PropertyListDecoder().decode(TrainingRecord.self, from: payload) == original,
            let timeline = try await read(Self.indexKey),
            try PropertyListDecoder().decode(TrainingIndex.self, from: timeline) == index
        else { throw TrainingProblem.missing }
        try verify()
        var saved = try draft.applying()
        if saved.sets != original.sets {
            saved.strain = nil
            saved = try await scored(saved)
        }
        var updated = index
        updated.summaries[position] = TrainingSummary(saved)
        let changes = [
            Self.indexKey: try PropertyListEncoder().encode(updated.validated()),
            key: try PropertyListEncoder().encode(saved)
        ]
        try verify()
        try await commit(saved, payload, timeline, changes)
        return (saved, updated)
    }

    func removing(
        _ id: UUID, from index: TrainingIndex,
        remove: @Sendable (UUID, [String: Data?]) async throws -> Void
    ) async throws -> TrainingIndex {
        try verify()
        guard index.imported?[id] == nil, index.summaries.contains(where: { $0.id == id }) else {
            throw TrainingProblem.missing
        }
        var next = index
        next.summaries.removeAll { $0.id == id }
        for i in next.plans.indices where next.plans[i].completedID == id {
            next.plans[i].completedID = nil
        }
        let timeline = try PropertyListEncoder().encode(next.validated())
        try await remove(id, [Self.indexKey: timeline, Self.recordKey(id): nil])
        try verify()
        return next
    }

    func store(_ index: TrainingIndex) async throws {
        try await encode(index.validated(), key: Self.indexKey)
    }

    func detail(_ id: UUID, page: Int?) async throws -> TrainingRecord {
        if let page {
            try verify()
            if let item = try await loadRecorded(id) {
                try verify()
                guard item.id == id, item.zoneTimes.count == 6 else { throw TrainingProblem.invalid }
                return item
            }
            guard let records = try await decode([TrainingRecord].self, key: "training.legacy.\(page)"),
                var item = records.first(where: { $0.id == id }), item.zoneTimes.count == 6
            else {
                throw TrainingProblem.missing
            }
            // Older pages either lack v62 percentages or carry the CSV
            // importer's estimates as seconds. Correct only this read.
            if !item.isLift, item.importedZones == nil, item.recordedByNOOP != true {
                if let split = try await legacyZones(item) {
                    item.importedZones = split
                    item.zoneTimes = Array(repeating: 0, count: 6)
                }
                try verify()
            }
            return item
        }
        guard let item = try await decode(TrainingRecord.self, key: Self.recordKey(id)),
            item.id == id, item.zoneTimes.count == 6
        else { throw TrainingProblem.missing }
        return item
    }

    /// The app commits new GPS blocks and the draft that references them together.
    func checkpoint(_ session: TrainingSession) async throws -> Int {
        try verify()
        var value = session
        value.savedAt = .now
        let stride = TrainingTrack.blockSize
        let n = value.track.tail.count / stride
        var additions: [String: Data] = [:]
        for i in 0..<n {
            let block = Array(value.track.tail[i * stride..<(i + 1) * stride])
            let key = Self.routeKey(session.id, session.track.blocks + i)
            if writeDraft != nil { additions[key] = try PropertyListEncoder().encode(block) }
            else { try await encode(block, key: key) }
        }
        if n > 0 {
            value.track.tail.removeFirst(n * stride)
            value.track.blocks += n
        }
        let draft = Draft(current: value)
        if let writeDraft, !additions.isEmpty {
            try verify()
            try await writeDraft(PropertyListEncoder().encode(draft), additions, nil)
            try verify()
        } else {
            try await encode(draft, key: Self.activeKey)
        }
        return value.track.blocks
    }

    private func route(_ session: TrainingSession) async throws -> [TrainingPoint] {
        var track: [TrainingPoint] = []
        track.reserveCapacity(session.track.blocks * TrainingTrack.blockSize + session.track.tail.count)
        for i in 0..<session.track.blocks {
            guard let block = try await decode([TrainingPoint].self, key: Self.routeKey(session.id, i)),
                block.count == TrainingTrack.blockSize
            else { throw TrainingProblem.missing }
            track += block
        }
        track += session.track.tail
        return track
    }

    /// The durable ending marker pins the exact session if the process dies during export.
    /// On retry, reuse the recorded score and identity so delivery is idempotent.
    func finish(_ session: TrainingSession, index: TrainingIndex) async throws -> (TrainingRecord, TrainingIndex) {
        guard session.ending, session.paused else { throw TrainingProblem.invalid }
        let blocks = try await checkpoint(session)
        let key = Self.recordKey(session.id)
        var record: TrainingRecord
        if let saved = try await decode(TrainingRecord.self, key: key) {
            guard saved.id == session.id, saved.start == session.start, saved.end == session.stoppedAt else {
                throw TrainingProblem.collision
            }
            record = saved
        } else {
            record = try await session.record(route: route(session))
            record = try await scored(record)
            try await encode(record, key: key)
        }
        try verify()
        try await complete(record)
        try verify()
        var latest = index
        latest.add(record, planID: session.planID)
        if let reviewID = session.legacyReviewID { latest.reviewedLegacyID = reviewID }
        if session.isLift {
            var ids = Set(latest.exercises.map(\.id))
            for item in session.routine?.items ?? [] where Movement.byID[item.id] == nil && ids.insert(item.id).inserted
            {
                latest.exercises.append(item.move)
            }
        }
        try await store(latest)
        var cleanup = session
        cleanup.track.blocks = blocks
        try await clear(cleanup)
        return (record, latest)
    }

    func clear(_ activity: TrainingSession) async throws {
        if let writeDraft {
            try verify()
            try await writeDraft(PropertyListEncoder().encode(Draft(current: nil)), [:], activity.id)
            try verify()
            return
        }
        // Invalidate first. A later cleanup failure may never bring a discarded session back.
        try await encode(Draft(current: nil), key: Self.activeKey)
        for index in 0..<activity.track.blocks {
            try verify()
            try await write(Self.routeKey(activity.id, index), Data())
        }
    }
}

extension TrainingSession {
    var validInterval: Bool {
        guard let interval else { return true }
        return (5...3600).contains(interval.work) && (0...1800).contains(interval.recovery)
            && (1...100).contains(interval.rounds)
    }
}
