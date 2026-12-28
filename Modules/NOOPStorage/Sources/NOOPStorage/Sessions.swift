import CryptoKit
import Foundation

extension HealthStore {
    public func legacyLiftState(source: String) throws -> Data? {
        try checkReference()
        guard legacy != nil else { return nil }
        let raw = try db.bytes("SELECT data FROM legacy.liftReceiptState WHERE deviceId=?", [.text(source)])
        // A restored source may have never initialized its 3.0 training timeline.
        // Do not reconstruct a live workout from the older receipt in that case.
        // The original in-place upgrade must still be able to resume its draft.
        guard restoredLibrary, let raw else { return raw }
        guard var envelope = try JSONSerialization.jsonObject(with: raw) as? [String: Any] else {
            throw StorageError.invalidDatabase
        }
        for field in ["activeSession", "restTimerEndDate", "workoutRestOverrideSeconds",
                      "completedExerciseIDs", "activeExerciseIDsOverride", "activePlanOverrides",
                      "activeSupersetGroups"] {
            envelope.removeValue(forKey: field)
        }
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    public func blob(namespace: String, id: String, source: String) throws -> Data? {
        try db.bytes("SELECT body FROM blob WHERE source=? AND namespace=? AND id=?",
                     [.text(source), .text(namespace), .text(id)])
    }

    public func blobIDs(namespace: String, source: String, after: String = "", limit: Int = 500) throws -> [String] {
        try validateLimit(limit, max: 10_000)
        let rows = try db.rows("SELECT id FROM blob WHERE source=? AND namespace=? AND id>? ORDER BY id LIMIT ?",
                               [.text(source), .text(namespace), .text(after), .integer(Int64(limit))])
        var ids: [String] = []
        while try rows.next() {
            guard let id = rows.string(0) else { throw StorageError.invalidDatabase }
            ids.append(id)
        }
        return ids
    }

    public func putBlob(_ data: Data?, namespace: String, id: String, for token: SourceToken) throws {
        try putBlobs([.init(namespace: namespace, id: id, data: data)], for: token)
    }

    public func putBlobs(_ changes: [BlobChange], for token: SourceToken) throws {
        try write(token) { try update(changes, token) }
    }

    /// Commit a GPS checkpoint or erase a finished/discarded route. A draft
    /// may predate the atomic writer, so never rely on its recorded block count.
    public func commitTrainingDraft(_ data: Data, blocks: [String: Data], removingRoute id: UUID?,
                                    for token: SourceToken) throws {
        struct Draft: Decodable {
            struct Owner: Decodable { let id: UUID }
            let current: Owner?
        }
        let key = "training.draft.v1"
        let decoder = PropertyListDecoder()
        let next = try decoder.decode(Draft.self, from: data).current?.id
        try write(token) {
            guard let previous = try blob(namespace: "training", id: key, source: token.id),
                  let owner = try decoder.decode(Draft.self, from: previous).current?.id,
                  owner == (id ?? next) else { throw StorageError.concurrentChange }
            let prefix = "training.route.\(owner.uuidString)."
            if id != nil {
                guard blocks.isEmpty, next == nil else { throw StorageError.invalid("training cleanup") }
                try db.run("DELETE FROM blob WHERE source=? AND namespace='training' AND id GLOB ?",
                           [.text(token.id), .text(prefix + "*")])
            } else {
                let changes = try blocks.map { name, block in
                    guard name.hasPrefix(prefix) else { throw StorageError.invalid("training route") }
                    return BlobChange(namespace: "training", id: name, data: block)
                }
                try update(changes, token)
            }
            try update([BlobChange(namespace: "training", id: key, data: data)], token)
        }
    }

    /// Match-and-claim for notification identities and background leases. Nil expects absence.
    public func compareAndSet(_ change: BlobChange, expected: Data?, for token: SourceToken) throws -> Bool {
        try write(token) {
            guard try blob(namespace: change.namespace, id: change.id, source: token.id) == expected else { return false }
            try update([change], token)
            return true
        }
    }

    func update(_ changes: [BlobChange], _ token: SourceToken) throws {
        for change in changes {
            try key(change.id)
            try key(change.namespace)
            let args: [Value] = [.text(token.id), .text(change.namespace), .text(change.id)]
            if let data = change.data {
                try checkSize(data)
                try db.run("INSERT OR REPLACE INTO blob VALUES(?,?,?,?)", args + [.blob(data)])
            } else {
                try db.run("DELETE FROM blob WHERE source=? AND namespace=? AND id=?", args)
            }
        }
    }

    private static let liftIdentity = """
        CASE WHEN w.sport='Strength Training' AND w.source='manual' THEN (
           SELECT l.id FROM legacy.liftSession l
           WHERE l.deviceId=w.deviceId AND l.startTs=w.startTs AND l.sport=w.sport
             AND l.endTs=w.endTs AND l.programName=w.notes AND l.programId IS NULL
        ) END
        """

    private func workoutOwners(_ source: String) throws -> [String] {
        var owners = try legacyOwners(source)
        if try ownsSharedLegacy(source) { owners += ["lifting", "activity-file"] }
        return owners
    }

    // The v62 key is a one-way projection of owner, start and sport. For a
    // deletion by UUID without a start hint, stream only the identity fields.
    @discardableResult
    private func enqueueLegacyWorkout(_ id: UUID, start: Date?, _ token: SourceToken) throws -> Bool {
        guard legacy != nil else { return false }
        for owner in try workoutOwners(token.id) {
            var parameters: [Value] = [.text(owner)]
            if let start { parameters.append(.number(start.unix)) }
            let filter = start == nil ? "" : " AND startTs=?"
            let rows = try db.rows("""
                SELECT w.startTs,w.endTs,w.sport,\(Self.liftIdentity)
                FROM legacy.workout w WHERE w.deviceId=?\(filter)
                """, parameters)
            while try rows.next() {
                try Task.checkCancellation()
                guard let sport = rows.string(2) else { throw StorageError.invalidDatabase }
                if rows.string(3).flatMap(UUID.init(uuidString:)) == id ||
                    historicalID(owner: owner, start: rows.int(0), sport: sport) == id {
                    try enqueueEdit(Date(timeIntervalSince1970: Double(rows.int(0))),
                                    Date(timeIntervalSince1970: Double(rows.int(1))), token)
                    return true
                }
            }
        }
        return false
    }

    /// Persists the completed session atomically with optional active-session removal or Lift state updates.
    public func save(_ workout: StoredWorkout, for token: SourceToken, blobs: [BlobChange] = [],
                     newRunPost: Data? = nil) throws {
        try write(token) {
            let inserted = try writeWorkout(workout, token, editing: true)
            // A removed post is also a final decision. Only a genuinely new
            // native workout may enqueue, even when the first save was offline.
            if inserted, let newRunPost, workout.origin == "noop", !isIsolated,
               let source = try activeSource(), source.kind == "liveBLE", source.peripheralID != nil,
               (try? requiresReconnect()) == false {
                try checkSize(newRunPost)
                try db.run("INSERT OR IGNORE INTO blob VALUES(?,'strava.pending',?,?)",
                           [.text(token.id), .text(workout.id.uuidString), .blob(newRunPost)])
            }
            try enqueueEdit(workout.start, workout.end, token)
            try update(blobs, token)
            try bump(token)
        }
    }

    /// Replace an owned Lift receipt and its timeline in one transaction. A delayed
    /// editor cannot recreate a deleted workout or overwrite a more recent draft.
    public func correctLift(_ workout: StoredWorkout, for token: SourceToken,
                            expectedAttachment: Data, expectedReceipt: Data, expectedTimeline: Data,
                            timeline: Data, scoringChanged: Bool) throws {
        try write(token) {
            let receipt = "training.workout.\(workout.id.uuidString)"
            let index = "training.timeline.v1"
            guard workout.origin == "lifting", let payload = workout.payload, !payload.isEmpty,
                  !timeline.isEmpty else { throw StorageError.protectedRecord }
            let rows = try db.rows("SELECT body FROM workout WHERE source=? AND id=? AND body IS NOT NULL",
                                    [.text(token.id), .text(workout.id.uuidString)])
            guard try rows.next() else { throw StorageError.concurrentChange }
            let old: StoredWorkout = try rows.decoded(0)
            guard old.id == workout.id, old.origin == workout.origin, old.sport == workout.sport,
                  old.start == workout.start, old.end == workout.end, old.duration == workout.duration else {
                throw StorageError.protectedRecord
            }
            guard try workoutPayload(id: workout.id, source: token.id) == expectedAttachment,
                  try blob(namespace: "training", id: receipt, source: token.id) == expectedReceipt,
                  try blob(namespace: "training", id: index, source: token.id) == expectedTimeline else {
                throw StorageError.concurrentChange
            }
            try writeWorkout(workout, token)
            try update([BlobChange(namespace: "training", id: receipt, data: payload),
                        BlobChange(namespace: "training", id: index, data: timeline)], token)
            if scoringChanged { try enqueueEdit(workout.start, workout.end, token) }
            try bump(token)
        }
    }

    @discardableResult
    func writeWorkout(_ workout: StoredWorkout, _ token: SourceToken, editing: Bool = false) throws -> Bool {
        try window(workout.start, workout.end)
        try key(workout.sport)
        try key(workout.origin)
        try checkSize(workout.payload)
        var header = workout
        header.payload = nil
        let data = try encoded(header)
        let key: [Value] = [.text(token.id), .text(workout.id.uuidString)]
        let previous = try db.rows("SELECT start,end,body IS NOT NULL FROM workout WHERE source=? AND id=?", key)
        var inserted = false
        if try previous.next() {
            guard previous.number(0) == workout.start.unix, previous.int(2) == 1,
                  let end = previous.number(1) else { throw StorageError.protectedRecord }
            if editing, end > workout.end.unix {
                try enqueueEdit(workout.start, Date(timeIntervalSince1970: end), token)
            }
        } else if editing {
            inserted = try !enqueueLegacyWorkout(workout.id, start: workout.start, token)
        }
        try db.run("""
            INSERT INTO workout VALUES(?,?,?,?,?)
            ON CONFLICT(source,id) DO UPDATE SET end=excluded.end,body=excluded.body
            """, key + [.number(workout.start.unix), .number(workout.end.unix), .blob(data)])
        // A concurrent re-import wins over a stale Train cleanup plan.
        try db.run("DELETE FROM blob WHERE source=? AND namespace='import.removed' AND id=?", key)
        if let payload = workout.payload {
            try db.run("INSERT OR REPLACE INTO attachment VALUES(?,?,?)", key + [.blob(payload)])
        }
        return inserted
    }

    public func deleteWorkout(id: UUID, for token: SourceToken, blobs: [BlobChange] = []) throws {
        try write(token) {
            let args: [Value] = [.text(token.id), .text(id.uuidString)]
            try bump(token)
            try update(blobs, token)
            let row = try db.rows("SELECT start,end FROM workout WHERE source=? AND id=? AND body IS NOT NULL", args)
            if try row.next(), let start = row.number(0), let end = row.number(1) {
                try enqueueEdit(Date(timeIntervalSince1970: start), Date(timeIntervalSince1970: end), token)
            } else {
                try enqueueLegacyWorkout(id, start: nil, token)
            }
            try db.run("DELETE FROM blob WHERE source=? AND namespace='strava.pending' AND id=?", args)
            try db.run("DELETE FROM attachment WHERE source=? AND id=?", args)
            try db.run("""
                INSERT INTO workout VALUES(?,?,0,0,NULL)
                ON CONFLICT(source,id) DO UPDATE SET body=NULL, start=0, end=0
                """, args)
        }
    }

    public func workoutPayload(id: UUID, source: String) throws -> Data? {
        try db.bytes("SELECT data FROM attachment WHERE source=? AND id=?", [.text(source), .text(id.uuidString)])
    }

    /// Use includePayload: false for lists to avoid loading GPS tracks and set-level recordings.
    public func workouts(from: Date, to: Date, source: String, includePayload: Bool = true,
                         limit: Int = 2000) throws -> [StoredWorkout] {
        try window(from, to)
        try validateLimit(limit, max: 10_000)
        try checkReference()
        var items: [UUID: StoredWorkout] = [:]
        let range: [Value] = [.text(source), .number(from.unix), .number(to.unix), .integer(Int64(limit))]
        let rows = try db.rows("""
            SELECT body FROM workout WHERE source=? AND start>=? AND start<? AND body IS NOT NULL
            ORDER BY start DESC,id DESC LIMIT ?
            """, range)
        var total = 0
        while try rows.next() {
            var workout: StoredWorkout = try rows.decoded(0)
            if includePayload {
                workout.payload = try workoutPayload(id: workout.id, source: source)
                total += workout.payload?.count ?? 0
                guard total <= 64 << 20 else { throw StorageError.invalid("fetch workout payloads individually") }
            }
            items[workout.id] = workout
        }
        if legacy != nil {
            let masked = try db.prepare("SELECT 1 FROM workout WHERE source=? AND id=?")
            for owner in try workoutOwners(source) {
                let old = try legacyWorkoutRows(owner: owner, from: from, to: to)
                var count = 0
                while count < limit, try old.next() {
                    guard let item = try legacyWorkout(old, owner: owner, source: source, masked: masked) else { continue }
                    items[item.id] = item
                    count += 1
                }
            }
        }
        return Array(items.values.sorted {
            $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start
        }.suffix(limit))
    }

    private func legacyWorkoutRows(owner: String, from: Date, to: Date,
                                   after: (Double, String)? = nil) throws -> Rows {
        var args: [Value] = [.text(owner), .number(from.unix), .number(to.unix)]
        if let after { args += [.number(after.0), .text(after.1)] }
        return try db.rows("""
            SELECT startTs,endTs,sport,source,durationS,energyKcal,avgHr,maxHr,strain,strainVersion,
                   distanceM,notes,zonesJSON,\(Self.liftIdentity)
            FROM legacy.workout w WHERE deviceId=? AND startTs>=? AND startTs<?
            \(after == nil ? "" : "AND (startTs,sport)<(?,?)")
            ORDER BY startTs DESC,sport DESC
            """, args)
    }

    private func legacyWorkout(_ old: Rows, owner: String, source: String, masked: Rows) throws -> StoredWorkout? {
        guard let sport = old.string(2), let origin = old.string(3) else { throw StorageError.invalidDatabase }
        let fallback = historicalID(owner: owner, start: old.int(0), sport: sport)
        let id = old.string(13).flatMap(UUID.init(uuidString:)) ?? fallback
        if try masked.bind([.text(source),.text(id.uuidString)]).next() { return nil }
        if id != fallback, try masked.bind([.text(source),.text(fallback.uuidString)]).next() { return nil }
        return StoredWorkout(
            id: id, start: Date(timeIntervalSince1970: Double(old.int(0))),
            end: Date(timeIntervalSince1970: Double(old.int(1))), sport: sport, origin: origin,
            duration: old.number(4), energyKcal: old.number(5), averageHR: old.integer(6),
            maxHR: old.integer(7), strain: old.number(8), strainVersion: old.integer(9),
            distanceM: old.number(10), notes: old.string(11), zonesJSON: old.string(12))
    }

    @_spi(Training) public struct WorkoutCursor: Sendable {
        fileprivate let source: SourceToken
        fileprivate let revision: Int64
        fileprivate let end: Date
        fileprivate let owners: [String]
        fileprivate var stream = 0
        fileprivate var key: (Double, String)?
    }

    /// Scan native rows first, then the same v62 owners and masks as workouts().
    /// Count scanned keys, including tombstones' hidden originals. Even an empty
    /// page can have a successor. Neither the GPS nor Lift payload is fetched.
    @_spi(Training) public func workoutPage(before end: Date, for token: SourceToken,
                                           after previous: WorkoutCursor? = nil, limit: Int = 1024)
        throws -> (items: [StoredWorkout], next: WorkoutCursor?) {
        let epoch = Date(timeIntervalSince1970: 0)
        try window(epoch, end)
        try validateLimit(limit, max: 10_000)
        guard try currentToken() == token else { throw StorageError.staleSource }
        let revision = try editRevision(source: token.id)
        var cursor = try previous ?? WorkoutCursor(source: token, revision: revision, end: end,
                                                   owners: legacy == nil ? [] : workoutOwners(token.id))
        guard cursor.source == token, cursor.revision == revision, cursor.end == end else {
            throw StorageError.concurrentChange
        }
        var items: [StoredWorkout] = []
        var remaining = limit
        while cursor.stream <= cursor.owners.count {
            try Task.checkCancellation()
            let owner = cursor.stream == 0 ? nil : cursor.owners[cursor.stream - 1]
            let rows: Rows
            let masked: Rows?
            if let owner {
                rows = try legacyWorkoutRows(owner: owner, from: epoch, to: end, after: cursor.key)
                masked = try db.prepare("SELECT 1 FROM workout WHERE source=? AND id=?")
            } else {
                var args: [Value] = [.text(token.id), .number(end.unix)]
                if let key = cursor.key { args += [.number(key.0), .text(key.1)] }
                rows = try db.rows("""
                    SELECT start,body,id FROM workout WHERE source=? AND start>=0 AND start<? AND body IS NOT NULL
                    \(cursor.key == nil ? "" : "AND (start,id)<(?,?)")
                    ORDER BY start DESC,id DESC
                    """, args)
                masked = nil
            }
            while try rows.next() {
                if let owner, let masked {
                    if let item = try legacyWorkout(rows, owner: owner, source: token.id, masked: masked) {
                        items.append(item)
                    }
                } else {
                    items.append(try rows.decoded(1))
                }
                remaining -= 1
                if remaining == 0 {
                    guard let start = rows.number(0), let tie = rows.string(2) else { throw StorageError.invalidDatabase }
                    cursor.key = (start, tie)
                    return (items, cursor)
                }
            }
            cursor.stream += 1
            cursor.key = nil
        }
        return (items, nil)
    }

    /// Stable UUID for a legacy composite key. No generated identifiers on repeated reads or recovery.
    private func historicalID(owner: String, start: Int64, sport: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("NOOP.v62:\(owner.utf8.count):\(owner):\(start):\(sport)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    private func enqueueOldSleep(start: Date, _ token: SourceToken) throws {
        let row = try db.rows("SELECT effective,end,body IS NOT NULL FROM sleep WHERE source=? AND start=?",
                              [.text(token.id), .number(start.unix)])
        if try row.next() {
            if row.int(2) == 1, let first = row.number(0), let last = row.number(1) {
                try enqueueEdit(Date(timeIntervalSince1970: first), Date(timeIntervalSince1970: last), token)
            }
            return
        }
        guard legacy != nil else { return }
        for owner in try legacyOwners(token.id) {
            let old = try db.rows("""
                SELECT COALESCE(startTsAdjusted,startTs),endTs FROM legacy.sleepSession WHERE deviceId=? AND startTs=?
                """, [.text(owner), .number(start.unix)])
            if try old.next(), let first = old.number(0), let last = old.number(1) {
                try enqueueEdit(Date(timeIntervalSince1970: first), Date(timeIntervalSince1970: last), token)
            }
        }
    }

    /// A correction moves the visible start, never the storage key. Check the key
    /// and the visible interval under the same source-checked write transaction.
    public func save(_ night: StoredSleep, for token: SourceToken, replacing old: StoredSleep? = nil,
                     restoringDay: String? = nil) throws {
        try write(token) {
            if night.userEdited {
                guard try sleep(atOriginalStart: night.start, source: token.id) == old else {
                    throw StorageError.concurrentChange
                }
                // At most one result can be the record that is being replaced.
                let overlaps = try sleep(from: night.adjustedStart ?? night.start, to: night.end, source: token.id, limit: 2)
                guard !overlaps.contains(where: { $0.start != old?.start }) else { throw StorageError.protectedRecord }
                try enqueueOldSleep(start: night.start, token)
            } else if old != nil {
                throw StorageError.invalid("automatic sleep cannot replace an edit")
            }
            try writeNight(night, token)
            if let day = restoringDay, night.userEdited, night.origin != "nap" {
                try dayKey(day)
                try update([.init(namespace: "sleep.dismissed", id: day, data: nil)], token)
            }
            if night.userEdited { try enqueueEdit(night.adjustedStart ?? night.start, night.end, token) }
            try bump(token)
        }
    }

    func writeNight(_ night: StoredSleep, _ token: SourceToken) throws {
        try window(night.adjustedStart ?? night.start, night.end)
        guard night.start.unix.isFinite else { throw StorageError.invalid("sleep key") }
        let keys: [Value] = [.text(token.id), .number(night.start.unix)]
        if !night.userEdited {
            let window = keys + [.number((night.adjustedStart ?? night.start).unix), .number(night.end.unix)]
            guard try db.scalar("""
                SELECT 1 FROM sleep WHERE source=?1 AND edited=1
                  AND (start=?2 OR (end>?3 AND effective<?4)) LIMIT 1
                """, window) == nil else { throw StorageError.protectedRecord }
            if legacy != nil {
                for owner in try legacyOwners(token.id) {
                    if try db.scalar("""
                        SELECT 1 FROM legacy.sleepSession s WHERE deviceId=?5 AND userEdited=1
                          AND (startTs=?2 OR (endTs>?3 AND COALESCE(startTsAdjusted,startTs)<?4))
                          AND NOT EXISTS(SELECT 1 FROM sleep WHERE source=?1 AND start=s.startTs) LIMIT 1
                        """, window + [.text(owner)]) != nil { throw StorageError.protectedRecord }
                }
            }
        }
        try db.run("INSERT OR REPLACE INTO sleep VALUES(?,?,?,?,?,?)",
                   keys + [.number(night.end.unix), .number((night.adjustedStart ?? night.start).unix),
                           .integer(night.userEdited ? 1 : 0), .blob(try encoded(night))])
    }

    /// Keep a tombstone so later detection cannot resurrect a dismissed night.
    public func deleteSleep(start: Date, for token: SourceToken, dismissDay: String? = nil, wake: Date? = nil,
                            expecting old: StoredSleep? = nil) throws {
        try write(token) {
            if let old, try sleep(atOriginalStart: start, source: token.id) != old {
                throw StorageError.concurrentChange
            }
            try bump(token)
            try enqueueOldSleep(start: start, token)
            if let wake { try enqueueEdit(wake, wake, token) }
            if let day = dismissDay {
                try dayKey(day)
                try update([.init(namespace: "sleep.dismissed", id: day, data: Data([1]))], token)
            }
            try db.run("INSERT OR REPLACE INTO sleep VALUES(?,?,0,0,1,NULL)", [.text(token.id), .number(start.unix)])
        }
    }

    private static let legacyNightColumns = """
        SELECT startTs,endTs,startTsAdjusted,stagesJSON,userEdited,efficiency,restingHr,avgHrv,
               motionJSON,sleepStateJSON FROM legacy.sleepSession s
        """

    private func legacyNight(_ row: Rows, owner: String) -> StoredSleep {
        var night = StoredSleep(start: Date(timeIntervalSince1970: Double(row.int(0))),
                                end: Date(timeIntervalSince1970: Double(row.int(1))),
                                stagesJSON: row.string(3), userEdited: row.int(4) != 0, origin: owner)
        night.adjustedStart = row.number(2).map(Date.init(timeIntervalSince1970:))
        night.efficiency = row.number(5)
        night.restingHR = row.integer(6)
        night.hrv = row.number(7)
        night.motionJSON = row.string(8)
        night.stateJSON = row.string(9)
        return night
    }

    private func sleep(atOriginalStart start: Date, source: String) throws -> StoredSleep? {
        let row = try db.rows("SELECT body FROM sleep WHERE source=? AND start=?", [.text(source), .number(start.unix)])
        if try row.next() {
            // A manual entry may restore a removed night. Never reveal the masked legacy copy.
            if row.empty(0) { return nil }
            return try row.decoded(0, as: StoredSleep.self)
        }
        guard legacy != nil else { return nil }
        var match: StoredSleep?
        for owner in try legacyOwners(source) {
            let old = try db.rows(Self.legacyNightColumns + " WHERE deviceId=? AND startTs=?",
                                  [.text(owner), .number(start.unix)])
            if try old.next() {
                match = legacyNight(old, owner: owner)
                if match?.userEdited == true { break }
            }
        }
        return match
    }

    public func sleep(from: Date, to: Date, source: String, limit: Int = 1000) throws -> [StoredSleep] {
        try window(from, to)
        try checkReference()
        try validateLimit(limit, max: 4_000)
        var byStart: [Date: StoredSleep] = [:]
        if legacy != nil {
            for id in try legacyOwners(source) {
                let rows = try db.rows("""
                    \(Self.legacyNightColumns)
                    WHERE s.deviceId=? AND s.endTs>? AND COALESCE(s.startTsAdjusted,s.startTs)<?
                      AND NOT EXISTS(SELECT 1 FROM sleep WHERE source=? AND start=s.startTs)
                    ORDER BY startTs DESC LIMIT ?
                    """, [.text(id),.number(from.unix),.number(to.unix),.text(source),.integer(Int64(limit))])
                while try rows.next() {
                    let start = Date(timeIntervalSince1970: Double(rows.int(0)))
                    if byStart[start]?.userEdited == true { continue }
                    byStart[start] = legacyNight(rows, owner: id)
                }
            }
        }
        let rows = try db.rows("SELECT body FROM sleep WHERE source=? AND end>? AND effective<? AND body IS NOT NULL ORDER BY end DESC LIMIT ?",
                               [.text(source),.number(from.unix),.number(to.unix),.integer(Int64(limit))])
        while try rows.next() {
            if rows.empty(0) { continue }
            let night: StoredSleep = try rows.decoded(0)
            if (night.adjustedStart ?? night.start) < to { byStart[night.start] = night }
        }
        return Array(byStart.values.sorted { $0.start < $1.start }.suffix(limit))
    }
}
