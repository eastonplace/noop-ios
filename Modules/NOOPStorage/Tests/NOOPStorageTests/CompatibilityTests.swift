import Foundation
import Testing
@_spi(Scoring) @testable import NOOPStorage

private let fixture = """
    INSERT INTO hrSample(deviceId,ts,bpm) VALUES ('my-whoop',1000,70),('foreign',1000,130);
    INSERT INTO rrInterval(deviceId,ts,rrMs,source,sourceOrdinal,tsSuspect) VALUES
        ('my-whoop',1000,801,'whoop4_historical',0,NULL),('my-whoop',1000,800,'whoop4_historical',1,0),
        ('my-whoop',1001,500,'whoop4_historical',0,1),('my-whoop',1001,670,'whoop4_realtime',0,NULL);
    INSERT INTO battery(deviceId,ts,soc,mv,charging) VALUES ('my-whoop',950,88,3000,0),('my-whoop',951,NULL,3050,1);
    INSERT INTO event(deviceId,ts,kind,payloadJSON) VALUES('my-whoop',1000,'off-wrist','{}');
    INSERT INTO dailyMetric(deviceId,day,strain,recovery,strainVersion,activeKcalEst)
        VALUES ('my-whoop-noop','2026-12-25',63,78,2,2412),('my-whoop','2026-12-25',17,63,NULL,2000);
    INSERT INTO metricSeries VALUES('my-whoop-noop','2026-12-25','sleep_performance',69),
        ('my-whoop-noop','2026-12-25','noop_sleep_performance_v2',83);
    INSERT INTO journal VALUES('noop-journal','2026-12-25','Coffee',1,'iced',2.25);
    INSERT INTO journalDayNote VALUES('noop-journal','2026-12-25','Rest');
    INSERT INTO sleepSession(deviceId,startTs,endTs,avgHrv,userEdited,startTsAdjusted,stagesJSON)
        VALUES('my-whoop-noop',1000,5000,72,1,900,'[1,2]');
    INSERT INTO workout(deviceId,startTs,endTs,sport,source,notes,strainVersion)
        VALUES ('my-whoop',1000,1020,'Run','manual','morning',2);
    INSERT INTO liftReceiptState VALUES('my-whoop',X'010203');
    """

func at(_ t: Double) -> Date { Date(timeIntervalSince1970: t) }

@Test func v62KeepsScoresEditsNotesAndTransport() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(fixture)
    let reference = try Data(contentsOf: box.legacy)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(try await store.currentToken())
    let source = token.id
    let day = "2026-12-25"
    let value = try #require(try await store.latestDay(source: source))
    #expect(value.sourceID == "my-whoop-noop")
    #expect(value.sleepScore == 83 && value.strain == 63 && value.recovery == 78)
    #expect(value.calories == 2412 && value.strainVersion == 2)
    let imported = try await store.legacyDays(deviceID: source, from: day, through: day)
    #expect(imported.first?.strain == 17)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(DaySummary(day: day, model: "new", recovery: 99), for: token)
    }
    let beats = try await store.scoringRR(from: at(980), to: at(1002), source: source, isWhoop5: false)
    #expect(beats.map(\.value) == [801,800])
    #expect(try await store.samples(.rr, from: at(980), to: at(1002), source: source).count == 4)
    #expect(try await store.latestSamples(.heartRate, source: source).map(\.value) == [70])
    #expect(try await store.latestSamples(.battery, source: source).first?.value == 88)
    #expect(try await store.events(from: at(900), to: at(2000), source: source).first?.kind == "off-wrist")
    #expect(try await store.legacyLiftState(source: source) == Data([1,2,3]))
    #expect(try await store.legacyLiftState(source: "elsewhere") == nil)
    let night = try #require(try await store.sleep(from: at(910), to: at(920), source: source).first)
    #expect(night.adjustedStart == at(900) && night.userEdited && night.hrv == 72)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(StoredSleep(start: at(1000), end: at(2000)), for: token)
    }
    let original = try await store.journal(day: day, source: source)
    #expect(original.note == "Rest")
    try await store.setAnswer(false, question: "Coffee", day: day, for: token)
    let updated = try await store.journal(day: day, source: source)
    #expect(updated.answers["Coffee"] == JournalAnswer(yes: false, value: 2.25, note: "iced"))
    await #expect(throws: StorageError.concurrentChange) {
        try await store.save(original, for: token, replacing: original)
    }
    let run = try #require(try await store.workouts(from: at(990), to: at(1500), source: source).first)
    #expect(run.notes == "morning")
    await store.close()
    let reopened = try HealthStore(url: box.db, legacyURL: box.legacy)
    #expect(try await reopened.workouts(from: at(990), to: at(1500), source: source) == [run])
    try await reopened.deleteWorkout(id: run.id, for: token)
    #expect(try await reopened.workouts(from: at(990), to: at(1500), source: source).isEmpty)
    try await reopened.deleteSleep(start: at(1000), for: token)
    #expect(try await reopened.sleep(from: at(910), to: at(5100), source: source).isEmpty)
    #expect(try await reopened.latestDay(source: source) == value)
    await #expect(throws: StorageError.protectedRecord) { try await reopened.deleteSource(token) }
    await reopened.close()
    #expect(try Data(contentsOf: box.legacy) == reference)
}

@Test func rejectMissingSwappedOrCorruptHistory() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed()
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    await store.close()
    #expect(throws: StorageError.legacyMismatch) { try HealthStore(url: box.db) }
    let db = try Database(box.legacy)
    try db.run("UPDATE todayHealthSnapshotDatabase SET id=?", [.text(UUID().uuidString)])
    db.close()
    #expect(throws: StorageError.legacyMismatch) { try HealthStore(url: box.db, legacyURL: box.legacy) }
    let missing = box.folder.appendingPathComponent("unknown.sqlite")
    #expect(throws: StorageError.self) { try HealthStore(url: box.db, legacyURL: missing) }
    #expect(!FileManager.default.fileExists(atPath: missing.path))
    let replacement = box.folder.appendingPathComponent("damaged.sqlite")
    let bytes = Data(repeating: 37, count: 2048)
    try bytes.write(to: replacement)
    #expect(throws: StorageError.self) { try HealthStore(url: replacement) }
    #expect(try Data(contentsOf: replacement) == bytes)
}

@Test func unknownVersionAndMultipleActiveDevicesFailClosed() throws {
    for bad in [
        "INSERT INTO grdb_migrations VALUES ('v63-unknown')",
        "UPDATE pairedDevice SET peripheralId='not-a-uuid'",
        "INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt) VALUES('other','WHOOP','5','liveBLE','hr','active',0,0)",
        "DROP TABLE journalDayNote"
    ] {
        let box = try Sandbox()
        defer { box.destroy() }
        try box.seed(bad)
        #expect(throws: StorageError.legacyMismatch) { try HealthStore(url: box.db, legacyURL: box.legacy) }
    }
}

@Test func restartRegistryMigrationAfterCommittedPage() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<136)
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
        SELECT printf('archived-%03d',x),'WHOOP','4.0','liveBLE','hr','archived',0,0 FROM n;
        """)
    let initial = try HealthStore(url: box.db, legacyURL: box.legacy)
    await initial.close()
    let db = try Database(box.db)
    try db.run("ATTACH DATABASE ? AS legacy", [.text(box.legacy.absoluteString + "?mode=ro")])
    try db.exec("UPDATE state SET imported=0,active=NULL,lastID=NULL; DELETE FROM source;")
    #expect(throws: CancellationError.self) {
        try HealthStore.migrateSources(db) { throw CancellationError() }
    }
    #expect(try db.scalar("SELECT count(*) FROM source") == "64")
    #expect(try db.scalar("SELECT lastID FROM state") == "archived-064")
    db.close()
    let oldFolder = box.folder.appending(path: "OpenWhoop")
    try FileManager.default.createDirectory(at: oldFolder, withIntermediateDirectories: false)
    try FileManager.default.moveItem(at: box.legacy, to: oldFolder.appending(path: "whoop.sqlite"))
    #expect(!FileManager.default.fileExists(atPath: box.folder.appending(path: "NOOP3/selection.json").path))
    let resumed = try HealthStore.openSelected(under: box.folder)
    #expect(FileManager.default.fileExists(atPath: box.folder.appending(path: "NOOP3/selection.json").path))
    let all = try await resumed.sources()
    #expect(all.count == 137 && all.filter(\.archived).count == 136)
    #expect(try await resumed.activeSource()?.id == "my-whoop")
    await #expect(throws: StorageError.archivedSource) {
        try await resumed.activate(Source(id: "archived-001", model: "4.0"))
    }
    await resumed.close()
}

@Test func archiveRoundTripAndTamperRejection() async throws {
    for upgraded in [true, false] {
        let box = try Sandbox()
        defer { box.destroy() }
        if upgraded { try box.seed(fixture) }
        let store = try HealthStore(url: box.db, legacyURL: upgraded ? box.legacy : nil)
        let token: SourceToken
        if upgraded { token = try #require(try await store.currentToken()) }
        else { token = try await store.activate(Source(id: "a",model: "4.0")) }
        try await store.putBlob(Data([7]), namespace: "prefs", id: "one", for: token)
        let destination = box.folder.appendingPathComponent("backup")
        let restored = box.folder.appendingPathComponent("restored")
        try await store.backup(to: destination)
        try await HealthStore.verifyBackup(at: destination)
        try await store.putBlob(Data([9]), namespace: "prefs", id: "one", for: token)
        let files = try await HealthStore.restoreBackup(from: destination, to: restored)
        let read = try HealthStore(url: files.database, legacyURL: files.legacy)
        #expect(try await read.blob(namespace: "prefs", id: "one", source: token.id) == Data([7]))
        #expect(try await store.blob(namespace: "prefs", id: "one", source: token.id) == Data([9]))
        if upgraded { #expect(try await read.latestDay(source: token.id)?.sleepScore == 83) }
        await #expect(throws: StorageError.backupFailed) { try await store.backup(to: destination) }
        let repair = box.folder.appendingPathComponent("rejected")
        try Data([77]).write(to: destination.appendingPathComponent(upgraded ? "whoop.sqlite" : "noop.sqlite"))
        await #expect(throws: StorageError.backupFailed) {
            try await HealthStore.restoreBackup(from: destination, to: repair)
        }
        #expect(!FileManager.default.fileExists(atPath: repair.path))
        await read.close()
        await store.close()
    }
}

@Test func sparseCalculatedSiblingPreservesUnderlyingScores() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO dailyMetric(deviceId,day,recovery,strain,avgHrv,totalSleepMin)
        VALUES ('my-whoop','2026-12-27',57.8,67.2,83.6,459.4),
               ('my-whoop-noop','2026-12-27',NULL,64.77855368433903,NULL,NULL);
        INSERT INTO metricSeries VALUES ('my-whoop','2026-12-27','sleep_performance',86.7),
            ('my-whoop','2026-12-27','weightKg',76.41), ('my-whoop-noop','2026-12-27','computed_row_source',1);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let row = try #require(await store.latestDay(source: "my-whoop"))
    #expect(row.recovery == 57.8 && row.strain == 64.77855368433903)
    #expect(row.hrv == 83.6 && row.totalSleepMin == 459.4 && row.sleepScore == 86.7)
    #expect(row.metrics["weightKg"] == 76.41 && row.metrics["computed_row_source"] == 1)
    let raw = try await store.legacyDays(deviceID: "my-whoop-noop", from: row.day, through: row.day)
    #expect(raw.first?.recovery == nil)
    await store.close()
}

@Test func detachedCheckpointRemainsReadOnlyAcrossUpgradeAndBackup() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(fixture)
    let detached = box.folder.appending(path: "detached.sqlite")
    let original = try Data(contentsOf: box.legacy)
    #expect(original[18] == 2 && original[19] == 2)
    try original.write(to: detached)
    #expect(!FileManager.default.fileExists(atPath: detached.path + "-wal"))
    let store = try HealthStore(url: box.db, legacyURL: detached)
    #expect(try await store.latestDay(source: "my-whoop")?.recovery == 78)
    let backup = box.folder.appending(path: "snapshot")
    try await store.backup(to: backup)
    try await HealthStore.verifyBackup(at: backup)
    await store.close()
    #expect(try Data(contentsOf: detached) == original)
}

@Test func existingWALReadAndLaterCommitInvalidateReadsAndWrites() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(fixture)
    let db = try Database(box.legacy)
    try db.exec("PRAGMA wal_autocheckpoint=0")
    try db.run("UPDATE dailyMetric SET recovery=89 WHERE deviceId='my-whoop-noop'")
    let wal = URL(fileURLWithPath: box.legacy.path + "-wal")
    let before = try Data(contentsOf: wal)
    #expect(!before.isEmpty)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    #expect(try await store.latestDay(source: token.id)?.recovery == 89)
    #expect(try Data(contentsOf: wal) == before)
    let backup = box.folder.appending(path: "backup")
    try await store.backup(to: backup)
    let copy = try Database(backup.appending(path: "whoop.sqlite"), readOnly: true)
    #expect(try copy.scalar("SELECT CAST(recovery AS INTEGER) FROM dailyMetric WHERE deviceId='my-whoop-noop'") == "89")
    copy.close()
    try db.run("UPDATE dailyMetric SET recovery=95 WHERE deviceId='my-whoop-noop'")
    await #expect(throws: StorageError.legacyMismatch) { try await store.latestDay(source: token.id) }
    await #expect(throws: StorageError.legacyMismatch) {
        try await store.putBlob(Data([1]), namespace: "stale", id: "write", for: token)
    }
    await store.close()
    db.close()
}

@Test func externalHealthWorkoutRequiresExplicitLookup() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(fixture + """

        INSERT INTO workout(deviceId,startTs,endTs,sport,source)
        VALUES ('apple-health',1050,1120,'Walking','apple-health');
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let strap = try await store.workouts(from: at(0), to: at(1500), source: "my-whoop")
    #expect(strap.map(\.sport) == ["Run"])
    let apple = try await store.workouts(from: at(0), to: at(1500), source: "apple-health")
    #expect(apple.map(\.sport) == ["Walking"])
    await store.close()
}

@Test func bulkJournalUsesExactNativeOverridesAndDateBounds() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(fixture + """

        INSERT INTO journalDayNote VALUES('my-whoop','2026-12-24','Early');
        INSERT INTO journalDayNote VALUES('my-whoop','2026-12-25','Overridden');
        INSERT INTO journalDayNote VALUES('my-whoop','2026-12-26','Hidden');
        INSERT INTO metricSeries VALUES('hydration','2026-12-24','oz',60),('hydration','2026-12-25','oz',70);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    try await store.save(JournalEntry(day: "2026-12-26"), for: token)
    try await store.save(JournalEntry(day: "2026-12-27", note: "Today"), for: token)
    let page = try await store.journals(from: "2026-12-24", through: "2026-12-27", source: token.id)
    #expect(page.map(\.note) == ["Early","Rest","Today"])
    for entry in page {
        #expect(try await store.journal(day: entry.day, source: token.id) == entry)
    }
    let values = try await store.legacyMetrics(key: "oz", from: "2026-12-25", through: "2026-12-26", deviceID: "hydration")
    #expect(values == ["2026-12-25":70])
    await store.close()
}

@Test func onlyExactReceiptLiftPairsShareTheOriginalUUID() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let exact = UUID(), other = UUID()
    try box.seed("""
        INSERT INTO workout(deviceId,startTs,endTs,sport,source,notes)
        VALUES ('my-whoop',100,200,'Strength Training','manual','Press'),
               ('my-whoop',300,400,'Strength Training','manual','Squat');
        INSERT INTO liftSession(id,deviceId,startTs,endTs,sport,programName)
        VALUES ('\(exact.uuidString)','my-whoop',100,200,'Strength Training','Press'),
               ('\(other.uuidString)','my-whoop',300,450,'Strength Training','Squat');
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    let rows = try await store.workouts(from: at(0), to: at(500), source: token.id)
    #expect(rows.count == 2)
    #expect(rows.first?.id == exact)
    #expect(rows.last?.id != other)
    try await store.deleteWorkout(id: exact, for: token)
    let left = try await store.workouts(from: at(0), to: at(500), source: token.id)
    #expect(left.map(\.notes) == ["Squat"])
    await store.close()
}

@Test func cachedSignalBlocksCombineLegacyAndLateNativeOnExactSourceOnly() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(fixture)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    let old = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: false, daily: true)
    #expect(old.first?.frames[1000].pulse == 70)
    #expect(old.first?.beats.map(\.milliseconds) == [801,800])
    let packet = SensorBatch(id: "new", samples: [
        .init(.heartRate, at: at(1000), value: 77, transport: "historical"),
        .init(.rr, at: at(1000), value: 801, transport: "historical"),
        .init(.rr, at: at(1001), value: 500, transport: "historical")
    ])
    try await store.ingest(packet, for: token)
    let updated = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: false, daily: true)
    #expect(updated.first?.frames[1000].pulse == 77)
    #expect(updated.first?.beats.map(\.milliseconds) == [801,800,500])
    #expect(old.first?.frames[1000].pulse == 70)
    await store.close()
}
