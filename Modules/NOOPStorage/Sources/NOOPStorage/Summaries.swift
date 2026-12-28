import Foundation

// v62 stores some WHOOP score days only in metricSeries. Keep the read,
// latest-day lookup, review and write barriers on exactly the same keys.
private let scoreKeys = ["recovery", "strain", "sleep_performance", "noop_sleep_performance_v2", "sleep_score"]
private let scoreFilter = "key IN ('" + scoreKeys.joined(separator: "','") + "')"

extension DaySummary {
    fileprivate static let standaloneStressModel = "2.0.4.stress"

    public var fromLegacyStore: Bool { model == "2.0.4" || isStandaloneStress }

    /// A display-only reading can coexist with a day still eligible for history review.
    public var isStandaloneStress: Bool { model == Self.standaloneStressModel }
}

extension HealthStore {
    func protectsLegacyDay(_ day: String, source: String) throws -> Bool {
        guard legacy != nil else { return false }
        for owner in try legacyOwners(source) {
            if try db.scalar("""
                SELECT 1 FROM legacy.dailyMetric WHERE deviceId=?1 AND day=?2
                UNION ALL
                SELECT 1 FROM legacy.metricSeries WHERE deviceId=?1 AND day=?2 AND \(scoreFilter)
                LIMIT 1
                """, [.text(owner), .text(day)]) != nil { return true }
        }
        return false
    }

    public func latestDay(source: String) throws -> DaySummary? {
        try checkReference()
        var candidates = [try db.scalar("SELECT max(day) FROM day WHERE source=?", [.text(source)])]
        if legacy != nil {
            for id in try legacyOwners(source) {
                let daily = try db.scalar("SELECT max(day) FROM legacy.dailyMetric WHERE deviceId=?", [.text(id)])
                candidates.append(daily)
                // Scan backwards in (deviceId, day, key), stopping at the latest
                // dailyMetric. A large historical series need not be materialized.
                candidates.append(try db.scalar("""
                    SELECT day FROM legacy.metricSeries WHERE deviceId=? AND day>? AND \(scoreFilter)
                    ORDER BY day DESC LIMIT 1
                    """, [.text(id), .text(daily ?? "")]))
            }
        }
        guard let date = candidates.compactMap({ $0 }).max() else { return nil }
        return try days(from: date, through: date, source: source).first
    }

    /// Date keys are inclusive. Calculated NOOP records take precedence over imported WHOOP scores.
    /// The original other record remains accessible via legacyDays(deviceID:from:through:).
    /// Include standalone Stress only for presentation. It is not a scored day,
    /// a write barrier, a calibration input or a candidate for latestDay.
    public func days(from: String, through: String, source: String, displayStress: Bool = false) throws -> [DaySummary] {
        try dayRange(from, through)
        try checkReference()
        var result: [String: DaySummary] = [:]
        var standalone: [String: (owner: String, value: Double)] = [:]
        if legacy != nil {
            for id in try legacyOwners(source) {
                // v62 read the imported strap and its permitted canonical fallback,
                // never a computed sibling or another paired device.
                let collect = displayStress && (id == source || id == "my-whoop")
                for summary in try legacyDays(deviceID: id, from: from, through: through, collectStress: collect,
                                               standalone: &standalone) {
                    result[summary.day] = summary.fillingGaps(from: result[summary.day])
                }
            }
        }
        let rows = try db.rows("SELECT day,body FROM day WHERE source=? AND day BETWEEN ? AND ? ORDER BY day LIMIT 4001",
                               [.text(source),.text(from),.text(through)])
        while try rows.next() {
            let summary: DaySummary = try rows.decoded(1)
            guard summary.day == rows.string(0), summary.sourceID == source else { throw StorageError.invalidDatabase }
            // An older sidecar could have filled an apparently empty date.
            // Keep the original scores authoritative without modifying either file.
            result[summary.day] = result[summary.day]?.fillingGaps(from: summary) ?? summary
        }
        for (day, stress) in standalone where result[day]?.metrics["stress"] == nil {
            if result[day] == nil {
                var row = DaySummary(day: day, model: DaySummary.standaloneStressModel)
                row.sourceID = stress.owner
                result[day] = row
            }
            result[day]?.metrics["stress"] = stress.value
        }
        guard result.count <= 4000 else { throw StorageError.invalid("page days by date") }
        return result.values.sorted { $0.day < $1.day }
    }

    public func legacyDays(deviceID: String, from: String, through: String) throws -> [DaySummary] {
        var unused: [String: (owner: String, value: Double)] = [:]
        return try legacyDays(deviceID: deviceID, from: from, through: through, collectStress: false, standalone: &unused)
    }

    private func legacyDays(deviceID: String, from: String, through: String, collectStress: Bool,
                            standalone: inout [String: (owner: String, value: Double)]) throws -> [DaySummary] {
        guard legacy != nil else { return [] }
        try checkReference()
        try dayRange(from, through)
        let args: [Value] = [.text(deviceID),.text(from),.text(through)]
        let rows = try db.rows("""
            SELECT day,totalSleepMin,efficiency,deepMin,remMin,lightMin,disturbances,restingHr,
                avgHrv,recovery,strain,exerciseCount,spo2Pct,skinTempDevC,respRateBpm,steps,activeKcalEst,
                spo2Red,spo2Ir,strainVersion
            FROM legacy.dailyMetric WHERE deviceId=? AND day BETWEEN ? AND ? ORDER BY day LIMIT 4001
            """, args)
        var results: [DaySummary] = []
        var index: [String: Int] = [:]
        while try rows.next() {
            guard let day = rows.string(0) else { throw StorageError.invalidDatabase }
            try dayKey(day)
            var value = DaySummary(day: day, model: "2.0.4", recovery: rows.number(9), strain: rows.number(10),
                                   strainVersion: rows.integer(19))
            value.sourceID = deviceID
            value.totalSleepMin = rows.number(1)
            value.efficiency = rows.number(2)
            value.deepMin = rows.number(3)
            value.remMin = rows.number(4)
            value.lightMin = rows.number(5)
            value.disturbances = rows.integer(6)
            value.restingHR = rows.integer(7)
            value.hrv = rows.number(8)
            value.exerciseCount = rows.integer(11)
            value.spo2 = rows.number(12)
            // v62 stored both signed offsets and absolute WHOOP export °C
            // here. Keep the old VitalBands boundary before merging aliases.
            if let skin = rows.number(13) {
                if skin >= 20 { value.metrics["legacyAbsoluteSkinC"] = skin }
                else { value.skinTemperatureDeviation = skin }
            }
            value.respiration = rows.number(14)
            value.steps = rows.integer(15)
            value.calories = rows.number(16)
            value.metrics["spo2Red"] = rows.number(17)
            value.metrics["spo2Ir"] = rows.number(18)
            index[day] = results.count
            results.append(value)
        }
        guard results.count <= 4000 else { throw StorageError.invalid("page days by date") }
        let dailyCount = results.count
        let values = try db.rows("""
            SELECT day,key,value FROM legacy.metricSeries WHERE deviceId=? AND day BETWEEN ? AND ?
            ORDER BY day,key LIMIT 500001
            """, args)
        // A day without a daily row may contain many unrelated measurements.
        // Keep its other fields only if we encounter a recognized score.
        var pending = [String: Double]()
        var pendingDay: String?
        var n = 0
        while try values.next() {
            n += 1
            guard n <= 500_000 else { throw StorageError.invalid("page metrics by date") }
            guard let day = values.string(0), let key = values.string(1) else { continue }
            if let i = index[day] {
                results[i].metrics[key] = values.number(2)
                continue
            }
            if collectStress, key == "stress", values.isNumeric(2), let value = values.number(2), (0...3).contains(value),
               (try? dayKey(day)) != nil {
                guard standalone[day] != nil || standalone.count < 4000 else { throw StorageError.invalid("page days by date") }
                standalone[day] = (deviceID, value)
            }
            if pendingDay != day {
                pending.removeAll(keepingCapacity: true)
                pendingDay = day
            }
            pending[key] = values.number(2)
            guard scoreKeys.contains(key) else { continue }
            try dayKey(day)
            guard results.count < 4000 else { throw StorageError.invalid("page days by date") }
            var value = DaySummary(day: day, model: "2.0.4")
            value.sourceID = deviceID
            value.metrics = pending
            index[day] = results.count
            results.append(value)
        }
        for i in results.indices {
            let metrics = results[i].metrics
            if results[i].recovery == nil { results[i].recovery = metrics["recovery"] }
            if results[i].strain == nil { results[i].strain = metrics["strain"] }
            results[i].sleepScore = metrics["noop_sleep_performance_v2"]
                ?? metrics["sleep_performance"] ?? metrics["sleep_score"]
        }
        if dailyCount > 0 && dailyCount != results.count { results.sort { $0.day < $1.day } }
        return results
    }

    public func save(_ summary: DaySummary, for token: SourceToken, sealed: Bool = false) throws {
        try write(token) { try writeDay(summary, token, sealed) }
    }

    /// Publish recalculated days and mark their input work done in the same transaction.
    public func publish(_ summaries: [DaySummary], receipts: [CommitReceipt], for token: SourceToken,
                        expecting revision: Int64? = nil, sleep: [StoredSleep] = [],
                        replacingAutoStarts: [Date] = [], batch: AnalysisBatch? = nil,
                        remaining: [String] = []) throws {
        try write(token) {
            if let revision, try editRevision(source: token.id) != revision { throw StorageError.concurrentChange }
            for start in Set(replacingAutoStarts) {
                let args: [Value] = [.text(token.id), .number(start.unix)]
                let previous = try db.rows("SELECT body FROM sleep WHERE source=? AND start=? AND edited=0", args)
                guard try previous.next() else { throw StorageError.protectedRecord }
                let night: StoredSleep = try previous.decoded(0)
                guard night.origin == "noop3", !night.userEdited else { throw StorageError.protectedRecord }
                try db.run("DELETE FROM sleep WHERE source=? AND start=?", args)
            }
            for night in sleep {
                guard !night.userEdited else { throw StorageError.protectedRecord }
                try writeNight(night, token)
            }
            for summary in summaries {
                try Task.checkCancellation()
                try writeDay(summary, token, false)
            }
            try finish(receipts, token)
            if let batch { try advance(batch, remaining: remaining, token: token) }
        }
    }

    func writeDay(_ summary: DaySummary, _ token: SourceToken, _ sealed: Bool) throws {
        try dayKey(summary.day)
        try key(summary.model)
        if let id = summary.sourceID, id != token.id { throw StorageError.staleSource }
        if let zone = summary.timeZoneID, TimeZone(identifier: zone) == nil { throw StorageError.invalid("zone") }
        for score in [summary.recovery, summary.strain, summary.sleepScore].compactMap({ $0 }) {
            guard (0...100).contains(score) else { throw StorageError.invalid("score") }
        }
        guard try !protectsLegacyDay(summary.day, source: token.id) else { throw StorageError.protectedRecord }
        let old = try db.rows("SELECT sealed,body FROM day WHERE source=? AND day=?", [.text(token.id),.text(summary.day)])
        if try old.next() {
            let value: DaySummary = try old.decoded(1)
            guard old.int(0) == 0, value.model == summary.model else { throw StorageError.protectedRecord }
        }
        var stored = summary
        stored.sourceID = token.id
        try db.run("INSERT OR REPLACE INTO day VALUES(?,?,?,?)",
                   [.text(token.id), .text(summary.day), .blob(try encoded(stored)), .integer(sealed ? 1 : 0)])
    }

    public func sealDays(before day: String, for token: SourceToken) throws {
        try dayKey(day)
        try write(token) {
            try db.run("UPDATE day SET sealed=1 WHERE source=? AND day<? AND sealed=0", [.text(token.id),.text(day)])
        }
    }

    /// Safe same-day mutation. A quick yes/no answer cannot erase quantity or note.
    public func setAnswer(_ yes: Bool, question: String, day: String, for token: SourceToken) throws {
        try key(question)
        try write(token) {
            var entry = try journal(day: day, source: token.id)
            entry.answers[question, default: .init(yes: yes)].yes = yes
            try writeEntry(entry, token)
        }
    }

    public func journal(day: String, source: String) throws -> JournalEntry {
        try readJournal(from: day, through: day, source: source)[day] ?? JournalEntry(day: day)
    }

    public func journals(from: String, through: String, source: String) throws -> [JournalEntry] {
        try readJournal(from: from, through: through, source: source).values.filter {
            !$0.answers.isEmpty || $0.note?.isEmpty == false
        }.sorted { $0.day < $1.day }
    }

    private func readJournal(from: String, through: String, source: String) throws -> [String: JournalEntry] {
        try dayRange(from, through)
        try checkReference()
        let row = try db.rows("""
            SELECT day,body FROM journal WHERE source=? AND day BETWEEN ? AND ? ORDER BY day LIMIT 4001
            """, [.text(source),.text(from),.text(through)])
        var result: [String: JournalEntry] = [:]
        var bytes = 0
        while try row.next() {
            guard let day = row.string(0), let data = row.data(1) else { throw StorageError.invalidDatabase }
            bytes += data.count
            guard bytes <= 32 << 20, result.count < 4000 else { throw StorageError.invalid("page journal by date") }
            let entry = try JSONDecoder().decode(JournalEntry.self, from: data)
            guard entry.day == day else { throw StorageError.invalidDatabase }
            result[day] = entry
        }
        if from == through, !result.isEmpty { return result }
        guard try hasLegacySource(source) else { return result }
        let overridden = Set(result.keys)
        for id in try ownsSharedLegacy(source) ? [source, "noop-journal"] : [source] {
            let args: [Value] = [.text(id), .text(from), .text(through)]
            let answers = try db.rows("""
                SELECT day,question,answeredYes,numericValue,notes FROM legacy.journal
                WHERE deviceId=? AND day BETWEEN ? AND ? ORDER BY day LIMIT 200001
                """, args)
            var count = 0
            while try answers.next() {
                count += 1
                guard count <= 200000 else { throw StorageError.invalid("page answers by date") }
                if count.isMultiple(of: 1024) { try Task.checkCancellation() }
                guard let day = answers.string(0), !overridden.contains(day), let key = answers.string(1) else { continue }
                let answer = JournalAnswer(yes: answers.int(2) != 0, value: answers.number(3), note: answers.string(4))
                bytes += key.utf8.count + (answer.note?.utf8.count ?? 0)
                result[day, default: JournalEntry(day: day)].answers[key] = answer
                guard result.count <= 4000, bytes <= 32 << 20 else { throw StorageError.invalid("page journal by date") }
            }
            let notes = try db.rows("""
                SELECT day,note FROM legacy.journalDayNote WHERE deviceId=? AND day BETWEEN ? AND ? LIMIT 4001
                """, args)
            while try notes.next() {
                guard let day = notes.string(0), !overridden.contains(day), let note = notes.string(1) else { continue }
                bytes += note.utf8.count
                result[day, default: JournalEntry(day: day)].note = note
                guard result.count <= 4000, bytes <= 32 << 20 else { throw StorageError.invalid("page journal by date") }
            }
        }
        return result
    }

    public func legacyMetrics(key: String, from: String, through: String, deviceID: String) throws -> [String: Double] {
        try dayRange(from, through)
        try checkReference()
        guard legacy != nil else { return [:] }
        let rows = try db.rows("""
            SELECT day,value FROM legacy.metricSeries WHERE deviceId=? AND day BETWEEN ? AND ? AND key=? LIMIT 4001
            """, [.text(deviceID),.text(from),.text(through),.text(key)])
        var result = [String: Double]()
        while try rows.next() {
            guard let day = rows.string(0), let value = rows.number(1), value.isFinite else { throw StorageError.invalidDatabase }
            result[day] = value
            guard result.count <= 4000 else { throw StorageError.invalid("page metric by date") }
        }
        return result
    }

    /// Replaces a complete journal day. Use replacing: to reject a stale editing snapshot.
    public func save(_ entry: JournalEntry, for token: SourceToken, replacing previous: JournalEntry? = nil) throws {
        try write(token) {
            if let previous, try journal(day: entry.day, source: token.id) != previous {
                throw StorageError.concurrentChange
            }
            try writeEntry(entry, token)
        }
    }

    func writeEntry(_ entry: JournalEntry, _ token: SourceToken) throws {
        try dayKey(entry.day)
        try bump(token)
        for name in entry.answers.keys { try key(name) }
        try db.run("INSERT OR REPLACE INTO journal VALUES(?,?,?)",
                   [.text(token.id), .text(entry.day), .blob(try encoded(entry))])
    }
}

private func dayRange(_ from: String, _ through: String) throws {
    try dayKey(from)
    try dayKey(through)
    guard from <= through else { throw StorageError.invalid("day range") }
}

extension HealthStore {
    /// Reads exact historical namespace/key without merging computed, imported or native values.
    public func legacyMetric(key: String, day: String, deviceID: String) throws -> Double? {
        guard legacy != nil else { return nil }
        try checkReference()
        try dayKey(day)
        let row = try db.rows("SELECT value FROM legacy.metricSeries WHERE deviceId=? AND day=? AND key=?",
                              [.text(deviceID),.text(day),.text(key)])
        return try row.next() ? row.number(0) : nil
    }
}

extension HealthStore {
    public func hasLegacySource(_ id: String) throws -> Bool {
        try checkReference()
        guard legacy != nil else { return false }
        return try db.scalar("SELECT 1 FROM legacy.pairedDevice WHERE id=?", [.text(id)]) != nil
    }

    /// Imported questions only. Native custom questions are managed by the journal catalog.
    public func journalQuestions(source: String) throws -> [String] {
        var keys = Set(try blobIDs(namespace: "import.questions", source: source, limit: 10_000))
        if try hasLegacySource(source) {
            let fallback = try ownsSharedLegacy(source) ? "noop-journal" : source
            let rows = try db.rows("""
                SELECT DISTINCT question FROM legacy.journal WHERE deviceId IN (?,?)
                ORDER BY question LIMIT 10001
                """, [.text(source),.text(fallback)])
            while try rows.next() {
                if let key = rows.string(0) { keys.insert(key) }
                guard keys.count <= 10_000 else { throw StorageError.invalid("question count") }
            }
        }
        return keys.sorted()
    }

    public func legacyJournalStacks() throws -> [String: [String: Double?]] {
        try checkReference()
        guard legacy != nil else { return [:] }
        let rows = try db.rows("""
            SELECT s.id,s.name,i.canonicalQuestion,i.dose
            FROM legacy.coachingStack s JOIN legacy.coachingStackItem i ON i.stackId=s.id
            WHERE s.isActive=1 ORDER BY s.sortIndex,s.id,i.sortIndex LIMIT 10001
            """)
        var stacks: [String: [String: Double?]] = [:]
        var previous: String?
        var name = ""
        var count = 0
        var suffix: [String: Int] = [:]
        while try rows.next() {
            count += 1
            guard count <= 10000, let id = rows.string(0), let title = rows.string(1), let question = rows.string(2)
            else { throw StorageError.invalidDatabase }
            if id != previous {
                previous = id
                name = title
                while stacks[name] != nil {
                    suffix[title, default: 1] += 1
                    name = title + " " + String(suffix[title] ?? 2)
                }
            }
            stacks[name, default: [:]].updateValue(rows.number(3), forKey: question)
        }
        return stacks
    }
}

extension HealthStore {
    public func ownsLegacyDefaults(_ id: String) throws -> Bool {
        guard !restoredLibrary else { return false }
        return try ownsSharedLegacy(id)
    }

    public func ownsSharedLegacy(_ source: String) throws -> Bool {
        try checkReference()
        guard legacy != nil else { return false }
        return try db.scalar("""
            SELECT 1 FROM legacy.pairedDevice WHERE id=? AND status='active'
            AND upper(brand)='WHOOP' AND sourceKind IN ('liveBLE','historyBLE')
            """, [.text(source)]) != nil
    }

    /// v62 ActiveSourceReadPolicy, ordered from fallback to strongest. Restrict canonical
    /// aliases to that archive's actual live WHOOP. A new or previously inactive strap is isolated.
    func legacyOwners(_ source: String) throws -> [String] {
        // In v62 HistoricalCursorScope includes deviceId. Equal lineage or model
        // alone cannot prove that two different registered IDs own one history.
        let computed = source + "-noop"
        let rows = try db.rows("SELECT id FROM legacy.pairedDevice WHERE id IN (?, 'my-whoop', 'my-whoop-noop')",
                               [.text(computed)])
        var registered = Set<String>()
        while try rows.next() { if let id = rows.string(0) { registered.insert(id) } }
        var owners = registered.contains(computed) ? [source] : [source, computed]
        if source != "my-whoop", !registered.contains("my-whoop"), try ownsSharedLegacy(source) {
            owners.insert("my-whoop", at: 0)
            if !registered.contains("my-whoop-noop") { owners.append("my-whoop-noop") }
        }
        return owners
    }

    /// Exact v62 LocalCoachSourceScope storage key. Refuse to guess a missing lineage.
    public func legacyCoachScope(source: String) throws -> String? {
        try checkReference()
        // Only an in-place upgrade can claim conversations in this phone's
        // application support folder. An archive supplies its own identifiers.
        guard legacy != nil, !restoredLibrary else { return nil }
        let row = try db.rows("""
            SELECT historyLineage,historyCursorEpoch FROM legacy.pairedDevice
            WHERE id=? AND status!='archived' AND upper(brand)='WHOOP' AND sourceKind IN ('liveBLE','historyBLE')
            """, [.text(source)])
        guard try row.next(), let lineage = row.string(0), !lineage.isEmpty,
              let database = try db.scalar("SELECT legacyID FROM state") else { return nil }
        let live = "live:\(source):\(lineage):\(row.int(1))"
        let owners = Set([source, source + "-noop", "my-whoop", "my-whoop-noop", "apple-health", live])
        let dashboard = "dashboard:my-whoop"
        return [dashboard, database, dashboard, owners.sorted().joined(separator: ","),
                "today-health-v3|strain-v2|sleep-performance-v2", live].joined(separator: "|")
    }

    public func legacyNutrition(from: String, through: String) throws -> [String: [String: Double]] {
        try checkReference()
        try dayRange(from, through)
        guard legacy != nil else { return [:] }
        let rows = try db.rows("""
            SELECT day,key,value FROM legacy.metricSeries WHERE deviceId='nutrition-csv'
              AND day BETWEEN ? AND ? AND key IN ('calories_in','protein_g','carbs_g','fat_g')
            ORDER BY day LIMIT 16001
            """, [.text(from),.text(through)])
        var results: [String: [String: Double]] = [:]
        while try rows.next() {
            guard let date = rows.string(0), let key = rows.string(1), let value = rows.number(2), value.isFinite else {
                throw StorageError.invalidDatabase
            }
            results[date, default: [:]][key] = value
            guard results.count <= 4000 else { throw StorageError.invalid("page nutrition by date") }
        }
        return results
    }
}

private extension DaySummary {
    /// The calculated sibling can be a sparse update containing only a strain score.
    /// A missing calculated value never hides the corresponding original measurement.
    func fillingGaps(from base: Self?) -> Self {
        guard let base else { return self }
        var row = self
        row.recovery = recovery ?? base.recovery
        if strain == nil {
            row.strain = base.strain
            row.strainVersion = base.strainVersion
        }
        row.sleepScore = sleepScore ?? base.sleepScore
        row.totalSleepMin = totalSleepMin ?? base.totalSleepMin
        row.efficiency = efficiency ?? base.efficiency
        row.deepMin = deepMin ?? base.deepMin
        row.remMin = remMin ?? base.remMin
        row.lightMin = lightMin ?? base.lightMin
        row.restingHR = restingHR ?? base.restingHR
        row.steps = steps ?? base.steps
        row.disturbances = disturbances ?? base.disturbances
        row.exerciseCount = exerciseCount ?? base.exerciseCount
        row.hrv = hrv ?? base.hrv
        row.spo2 = spo2 ?? base.spo2
        row.skinTemperatureDeviation = skinTemperatureDeviation ?? base.skinTemperatureDeviation
        row.respiration = respiration ?? base.respiration
        row.calories = calories ?? base.calories
        row.metrics.merge(base.metrics) { current, _ in current }
        return row
    }
}
