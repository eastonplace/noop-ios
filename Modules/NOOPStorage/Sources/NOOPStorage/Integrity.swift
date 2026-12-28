import Foundation

extension HealthStore {
    static let registrySchema = "CREATE TABLE IF NOT EXISTS legacyRegistry(id INTEGER PRIMARY KEY CHECK(id=1), digest BLOB NOT NULL)"

    // The archive checksum detects damage but does not authenticate a file chosen in Files.
    // Compare our own DDL before any write. In particular, a trigger must never run during
    // consent removal, identity rotation or the first schema extension after a restore.
    private static func canonical(_ sql: String) -> String {
        sql.replacingOccurrences(of: "CREATE TABLE IF NOT EXISTS", with: "CREATE TABLE")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    // SQLite preserves our DDL apart from the IF NOT EXISTS clause. Only
    // normalize whitespace for older copies whose formatting actually differs.
    private static let requiredSchema = Set(schema.split(separator: ";").map {
        $0.trimmingCharacters(in: .whitespacesAndNewlines)
    })
    private static let optionalSchema = Set([registrySchema, importSchema].map {
        $0.replacingOccurrences(of: "CREATE TABLE IF NOT EXISTS", with: "CREATE TABLE")
    })
    private static let normalizedSchema = Dictionary(uniqueKeysWithValues:
        requiredSchema.union(optionalSchema).map { (canonical($0), $0) })

    static func validateSidecar(_ db: Database, expected: String?) throws {
        guard try db.scalar("PRAGMA application_id") == String(appID),
              try db.scalar("PRAGMA user_version") == "1" else { throw StorageError.invalidDatabase }
        var missing = requiredSchema
        let definitions = try db.rows("""
            SELECT sql FROM main.sqlite_schema
            WHERE name NOT GLOB 'sqlite_*' AND sql IS NOT NULL
            """)
        while try definitions.next() {
            guard let sql = definitions.string(0), sql.utf8.count < 16_384 else { throw StorageError.invalidDatabase }
            if missing.remove(sql) != nil || optionalSchema.contains(sql) { continue }
            guard let key = normalizedSchema[canonical(sql)],
                  missing.remove(key) != nil || optionalSchema.contains(key) else { throw StorageError.invalidDatabase }
        }
        guard missing.isEmpty else { throw StorageError.invalidDatabase }
        let state = try db.rows("""
            SELECT storeID,active FROM main.state
            WHERE id=1 AND typeof(generation)='integer' AND generation BETWEEN 0 AND 9223372036854775806
              AND imported IN (0,1)
            """)
        guard try state.next(), let id = state.string(0), UUID(uuidString: id) != nil,
              expected == nil || expected == id else { throw StorageError.invalidDatabase }
        let active = state.string(1)
        let sources = try db.rows("SELECT id,body FROM main.source")
        var found = active == nil
        var peripherals = Set<UUID>()
        while try sources.next() {
            guard let key = sources.string(0), let source = try? sources.decoded(1, as: Source.self),
                  key == source.id else { throw StorageError.invalidDatabase }
            if let peripheral = source.peripheralID, !peripherals.insert(peripheral).inserted {
                throw LegacyUpgradeIssue(.ambiguousPairing)
            }
            if active == key {
                guard !source.archived, source.brand.uppercased() == "WHOOP",
                      ["liveBLE","historyBLE"].contains(source.kind) else { throw StorageError.invalidDatabase }
                found = true
            }
        }
        guard found else { throw StorageError.invalidDatabase }
    }

    /// Check the schema actually read by the adapter. A v62 marker alone cannot prove that a
    /// partially restored database includes all required sensors, privacy fields and corrections.
    static func validateLegacyTables(_ db: Database) throws {
        var required = [
            "grdb_migrations": "identifier", "todayHealthSnapshotDatabase": "id",
            "pairedDevice": "id,brand,model,nickname,sourceKind,status,peripheralId,historyLineage,historyCursorEpoch",
            "sourceTransitionJournal": "transitionId,version,mutationKind,sourceDeviceId,targetDeviceId,previousActiveDeviceId,stage,cleanupWorkId,historicalEpoch,externalEpoch,sinkEpoch,commitJSON",
            "sourcePrivacyCleanupWork": "transitionId,sourceDeviceId,cleanupWorkId,category,state,authorizationBlockedAt,lastRearmedAt,leaseExpiresAt,nextAttemptAt",
            "dailyMetric": "deviceId,day,totalSleepMin,efficiency,deepMin,remMin,lightMin,disturbances,restingHr,avgHrv,recovery,strain,exerciseCount,spo2Pct,skinTempDevC,respRateBpm,steps,activeKcalEst,strainVersion",
            "metricSeries": "deviceId,day,key,value",
            "workout": "deviceId,startTs,endTs,sport,source,durationS,energyKcal,avgHr,maxHr,strain,distanceM,notes,zonesJSON,strainVersion",
            "sleepSession": "deviceId,startTs,endTs,efficiency,restingHr,avgHrv,stagesJSON,userEdited,startTsAdjusted,motionJSON,sleepStateJSON",
            "journal": "deviceId,day,question,answeredYes,notes,numericValue", "journalDayNote": "deviceId,day,note",
            "liftReceiptState": "deviceId,data", "liftSession": "id,deviceId,startTs,endTs,sport,programId,programName",
            "coachingStack": "id,name,isActive,sortIndex", "coachingStackItem": "stackId,canonicalQuestion,dose,sortIndex",
            "event": "deviceId,ts,kind,payloadJSON"
        ]
        for kind in SampleKind.allCases {
            if let (table, columns) = kind.v62 { required[table] = "deviceId,ts," + columns }
        }
        let names = try db.rows("SELECT name FROM legacy.sqlite_schema WHERE type='table'")
        while try names.next() {
            guard let table = names.string(0), let columns = required.removeValue(forKey: table) else { continue }
            guard (try? db.prepare("SELECT \(columns) FROM legacy.\(table) LIMIT 0")) != nil else {
                throw StorageError.legacyMismatch
            }
        }
        guard required.isEmpty else { throw StorageError.legacyMismatch }
    }
}
