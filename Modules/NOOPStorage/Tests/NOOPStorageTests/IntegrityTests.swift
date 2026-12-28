import CryptoKit
import Foundation
import Testing
@testable import NOOPStorage

@Test func missingOrReplacedLibraryDoesNotBootstrapAnEmptyProfile() async throws {
    let box = try Sandbox(), other = try Sandbox()
    defer { box.destroy(); other.destroy() }
    let first = try HealthStore.openSelected(under: box.folder)
    let token = try await first.activate(.init(id: "whoop", model: "5"))
    await first.close()
    let saved = box.folder.appending(path: "saved.sqlite")
    try FileManager.default.moveItem(at: box.db, to: saved)
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.openSelected(under: box.folder) }
    #expect(!FileManager.default.fileExists(atPath: box.db.path))
    let second = try HealthStore.openSelected(under: other.folder)
    await second.close()
    try FileManager.default.copyItem(at: other.db, to: box.db)
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.openSelected(under: box.folder) }
    try FileManager.default.removeItem(at: box.db)
    try FileManager.default.moveItem(at: saved, to: box.db)
    let recovered = try HealthStore.openSelected(under: box.folder)
    #expect(try await recovered.currentToken() == token)
    await recovered.close()
}

@Test func offlineHistorySwitchPersistsWithoutLinkingOrReauthorizingEitherStrap() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let first = Source(id: "unbound", model: "4")
    let second = Source(id: "new", model: "5", peripheralID: UUID())
    let store = try HealthStore.openSelected(under: box.folder)
    let a = try await store.activate(first)
    try await store.putBlob(Data([4]), namespace: "journal", id: "a", for: a)
    let b = try await store.activate(second)
    try await store.putBlob(Data([5]), namespace: "journal", id: "a", for: b)
    var changed = first
    changed.peripheralID = UUID()
    let invalid = changed
    await #expect(throws: StorageError.staleSource) { try await store.openOffline(invalid, replacing: b) }
    await #expect(throws: StorageError.staleSource) { try await store.openOffline(first, replacing: a) }
    #expect(try await !store.requiresReconnect())
    let selected = try await store.openOffline(first, replacing: b)
    await #expect(throws: StorageError.staleSource) { try await store.libraryBinding(for: a) }
    #expect(try await store.libraryBinding(for: selected).requiresReconnect)
    #expect(try await store.requiresReconnect())
    await store.close()
    let reopened = try HealthStore.openSelected(under: box.folder)
    #expect(try await reopened.currentToken() == selected)
    #expect(try await reopened.activeSource() == first)
    #expect(try await reopened.requiresReconnect())
    #expect(try await reopened.blob(namespace: "journal", id: "a", source: first.id) == Data([4]))
    #expect(try await reopened.blob(namespace: "journal", id: "a", source: second.id) == Data([5]))
    await #expect(throws: StorageError.staleSource) { try await reopened.allowReconnect(for: b) }
    let back = try await reopened.openOffline(second, replacing: selected)
    #expect(try await reopened.activeSource() == second)
    #expect(try await reopened.requiresReconnect())
    try await reopened.allowReconnect(for: back)
    #expect(try await !reopened.requiresReconnect())
    await reopened.close()
}

@Test func movedReferenceStopsLiveWrites() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed()
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    let saved = box.folder.appending(path: "retired.sqlite")
    try FileManager.default.moveItem(at: box.legacy, to: saved)
    await #expect(throws: StorageError.legacyMismatch) { try await store.currentToken() }
    await #expect(throws: StorageError.legacyMismatch) { try await store.deactivate(token) }
    await store.close()
}

@Test func migrationMarkerDoesNotMaskMissingColumnsOrSensorTables() throws {
    for sql in ["ALTER TABLE rrInterval RENAME COLUMN sourceOrdinal TO broken", "DROP TABLE gravitySample",
                "ALTER TABLE sleepSession RENAME COLUMN startTsAdjusted TO broken"] {
        let box = try Sandbox()
        defer { box.destroy() }
        try box.seed(sql)
        #expect(throws: StorageError.legacyMismatch) { try HealthStore(url: box.db, legacyURL: box.legacy) }
    }
}

@Test func restoredCopyRetainsUserEditsButNeverAuthorizationOrJobs() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(.init(id: "A", model: "5"))
    let keys = ["settings","health.export","coach-consent","finished","unknown.grant"]
    for name in keys { try await store.putBlob(Data([9]), namespace: name, id: "switch", for: token) }
    let night = StoredSleep(start: at(100), end: at(300), userEdited: true)
    try await store.save(night, for: token)
    let backup = box.folder.appending(path: "backup")
    try await store.backup(to: backup)
    let restored = try await HealthStore.restoreBackup(from: backup, to: box.folder.appending(path: "copy"))
    let copy = try HealthStore(url: restored.database)
    let newToken = try #require(await copy.currentToken())
    #expect(newToken != token)
    for name in keys {
        #expect(try await copy.blob(namespace: name, id: "switch", source: "A") == nil)
        #expect(try await store.blob(namespace: name, id: "switch", source: "A") == Data([9]))
    }
    #expect(try await !copy.blobIDs(namespace: "analysis.edit", source: "A").isEmpty)
    #expect(try await copy.sleep(from: at(0), to: at(500), source: "A") == [night])
    await #expect(throws: StorageError.staleSource) { try await copy.deactivate(token) }
    await copy.close()
    await store.close()
}

@Test func validManifestCannotAuthorizeAnUnexpectedSchemaOrActiveDevice() async throws {
    for sql in [
        "CREATE TRIGGER extra AFTER UPDATE ON state BEGIN SELECT 1; END",
        "UPDATE state SET generation=-1",
        "UPDATE source SET body=X'7B7D'",
        "DROP TABLE journal"
    ] {
        let box = try Sandbox()
        defer { box.destroy() }
        let store = try HealthStore.openSelected(under: box.folder)
        let token = try await store.activate(.init(id: "first", model: "4"))
        let archive = box.folder.appending(path: "backup")
        try await store.backup(to: archive)
        let file = archive.appending(path: "noop.sqlite")
        let writer = try Database(file)
        try writer.exec(sql)
        writer.close()
        let manifest = archive.appending(path: "manifest.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String:Any])
        json["hash"] = Data(SHA256.hash(data: try Data(contentsOf: file))).base64EncodedString()
        try JSONSerialization.data(withJSONObject: json).write(to: manifest)
        await #expect(throws: StorageError.invalidDatabase) { try await store.restoreOnRestart(from: archive, for: token) }
        #expect(try await store.libraries().count == 1)
        #expect(try await store.currentToken() == token)
        await store.close()
    }
}

@Test func native204BackupBecomesSeparateLibraryWithoutActivation() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("INSERT INTO dailyMetric(deviceId,day,recovery) VALUES('my-whoop','2026-12-01',92)")
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(.init(id: "original", model: "4"))
    await #expect(throws: (any Error).self) { try await store.restoreLegacyOnRestart(from: box.legacy, for: token) }
    let snapshot = try Database(box.legacy)
    try snapshot.exec("PRAGMA journal_mode=DELETE")
    snapshot.close()
    let bytes = try Data(contentsOf: box.legacy)
    let exported = box.folder.appending(path: "noop-backup.sqlite")
    try bytes.write(to: exported)
    try await store.restoreLegacyOnRestart(from: exported, for: token)
    #expect(try await store.currentToken() == token)
    await store.close()
    let restored = try HealthStore.openSelected(under: box.folder)
    #expect(try await restored.requiresReconnect())
    #expect(try await restored.activeSource()?.id == "my-whoop")
    #expect(try await restored.latestDay(source: "my-whoop")?.recovery == 92)
    let restoredToken = try #require(await restored.currentToken())
    try await restored.selectOnRestart("original", for: restoredToken)
    await restored.close()
    let original = try HealthStore.openSelected(under: box.folder)
    #expect(try await original.currentToken() == token)
    #expect(try Data(contentsOf: box.legacy) == bytes)
    await original.close()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["NOOP_OPEN_TIMING"] == "1"))
func syntheticRegistryOpenTiming() async throws {
    var first = [Double](), reopen = [Double]()
    for _ in 0..<11 {
        let box = try Sandbox()
        defer { box.destroy() }
        try box.seed("""
            WITH RECURSIVE n(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM n WHERE x<2000)
            INSERT INTO hrSample(deviceId,ts,bpm) SELECT 'my-whoop',x,60+x%40 FROM n;
            """)
        let dir = box.folder.appending(path: "OpenWhoop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: box.legacy, to: dir.appending(path: "whoop.sqlite"))
        let start = ProcessInfo.processInfo.systemUptime
        let store = try HealthStore.openSelected(under: box.folder)
        first.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        #expect(try await store.activeSource()?.id == "my-whoop")
        await store.close()
        let next = ProcessInfo.processInfo.systemUptime
        let again = try HealthStore.openSelected(under: box.folder)
        reopen.append((ProcessInfo.processInfo.systemUptime - next) * 1000)
        #expect(try await again.latestSamples(.heartRate, source: "my-whoop", limit: 1).first?.value == 60)
        await again.close()
    }
    print("11 synthetic v62 opens, median wall ms. First \(first.sorted()[5]), reopen \(reopen.sorted()[5])")
}

@Test(arguments: [false, true])
func restoredLegacyReceiptsCannotRestartLift(legacyOnly: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let receipt = Data("""
        {"schemaVersion":2,"routines":[{"name":"Routine"}],"sessions":[{"title":"Completed"}],
         "activeSession":{"id":"742082D1-75F1-49F0-9B3A-27194CD6EB89"},"restTimerEndDate":"2026-12-17T18:00:00Z",
         "completedExerciseIDs":[],"workoutRestOverrideSeconds":60,"activeExerciseIDsOverride":[],
         "activePlanOverrides":[],"activeSupersetGroups":[],"settings":{"defaultRestSeconds":90}}
        """.utf8)
    try box.seed()
    let db = try Database(box.legacy)
    try db.run("UPDATE pairedDevice SET historyLineage='owner'")
    try db.run("INSERT INTO liftReceiptState VALUES('my-whoop',?)", [.blob(receipt)])
    try db.exec("PRAGMA journal_mode=DELETE")
    db.close()
    let folder = box.folder.appending(path: "OpenWhoop")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    try FileManager.default.copyItem(at: box.legacy, to: folder.appending(path: "whoop.sqlite"))
    let original = try HealthStore.openSelected(under: box.folder)
    let token = try #require(await original.currentToken())
    #expect(try await original.legacyLiftState(source: token.id) == receipt)
    #expect(try await original.ownsLegacyDefaults(token.id))
    #expect(try await original.legacyCoachScope(source: token.id) != nil)
    #expect(try await !original.ownsLegacyDefaults("other"))
    if legacyOnly {
        let backup = box.folder.appending(path: "export.sqlite")
        try Data(contentsOf: box.legacy).write(to: backup)
        try await original.restoreLegacyOnRestart(from: backup, for: token)
    } else {
        let archive = box.folder.appending(path: "backup")
        try await original.backup(to: archive)
        try await original.restoreOnRestart(from: archive, for: token)
    }
    await original.close()
    for launch in 0..<2 {
        let restored = try HealthStore.openSelected(under: box.folder)
        #expect(try await restored.ownsSharedLegacy(token.id))
        #expect(try await !restored.ownsLegacyDefaults(token.id))
        #expect(try await restored.legacyCoachScope(source: token.id) == nil)
        let data = try #require(await restored.legacyLiftState(source: token.id))
        let envelope = try #require(JSONSerialization.jsonObject(with: data) as? [String:Any])
        #expect(Set(envelope.keys) == ["schemaVersion","routines","sessions","settings"])
        #expect(envelope["routines"] as? [[String:String]] == [["name":"Routine"]])
        #expect(envelope["sessions"] as? [[String:String]] == [["title":"Completed"]])
        #expect(try await restored.legacyLiftState(source: "other") == nil)
        let current = try #require(await restored.currentToken())
        if launch == 0 { try await restored.allowReconnect(for: current) }
        else { try await restored.selectOnRestart("original", for: current) }
        await restored.close()
    }
    let reopened = try HealthStore.openSelected(under: box.folder)
    #expect(try await reopened.legacyLiftState(source: token.id) == receipt)
    await reopened.close()
}

@Test(arguments: [false, true])
func missingSelectionKeepsOriginalHistoryOfflineUntilExplicitReconnect(upgrade: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    if upgrade {
        try box.seed()
        let folder = box.folder.appending(path: "OpenWhoop")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: box.legacy, to: folder.appending(path: "whoop.sqlite"))
    }
    let first = try HealthStore.openSelected(under: box.folder)
    #expect(try await !first.requiresReconnect())
    let saved: Source
    if upgrade {
        saved = try #require(await first.activeSource())
        #expect(saved.id == "my-whoop" && saved.peripheralID != nil)
    } else {
        saved = Source(id: "saved", model: "4", peripheralID: UUID())
        _ = try await first.activate(saved)
    }
    let other = try await first.activate(Source(id: "other", model: "5", peripheralID: UUID()))
    let token = try await first.openOffline(saved, replacing: other)
    #expect(try await first.requiresReconnect())
    await first.close()
    let pointer = box.folder.appending(path: "NOOP3/selection.json")
    try FileManager.default.moveItem(at: pointer, to: box.folder.appending(path: "held-pointer"))
    let recovered = try HealthStore.openSelected(under: box.folder)
    #expect(try await recovered.activeSource() == saved)
    #expect(try await recovered.currentToken() == token)
    #expect(try await recovered.requiresReconnect())
    #expect(try await recovered.libraryBinding(for: token).requiresReconnect)
    await recovered.close()
    let again = try HealthStore.openSelected(under: box.folder)
    #expect(try await again.requiresReconnect())
    await #expect(throws: StorageError.staleSource) { try await again.allowReconnect(for: other) }
    try await again.allowReconnect(for: token)
    #expect(try await !again.requiresReconnect())
    await again.close()
}

@Test func missingSelectionWithRestoredLibraryNeverFallsBackToOriginal() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let first = try HealthStore.openSelected(under: box.folder)
    let token = try await first.activate(.init(id: "original", model: "5"))
    let initial = try await first.libraryBinding(for: token)
    #expect(initial.library == LibraryChoice(id: "original", restoredAt: nil, open: true, next: true))
    #expect(!initial.requiresReconnect)
    let backup = box.folder.appending(path: "backup")
    try await first.backup(to: backup)
    try await first.restoreOnRestart(from: backup, for: token)
    let switching = try await first.libraryBinding(for: token)
    #expect(switching.library.id == "original" && !switching.library.next)
    #expect(switching.requiresReconnect)
    let pointer = box.folder.appending(path: "NOOP3/selection.json")
    let safe = box.folder.appending(path: "safe-pointer")
    try FileManager.default.moveItem(at: pointer, to: safe)
    await #expect(throws: StorageError.invalidDatabase) { try await first.allowReconnect(for: token) }
    await first.close()
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.openSelected(under: box.folder) }
    #expect(!FileManager.default.fileExists(atPath: pointer.path))
    try FileManager.default.moveItem(at: safe, to: pointer)
    let restored = try HealthStore.openSelected(under: box.folder)
    #expect(try await restored.requiresReconnect())
    let selected = try #require(await restored.currentToken())
    #expect(selected != token)
    let binding = try await restored.libraryBinding(for: selected)
    #expect(binding.requiresReconnect)
    #expect(binding.library.restoredAt != nil)
    let open = try await restored.libraries().first { $0.open }
    #expect(binding.library == open)
    // Losing the pointer while the restored sibling is actually open must
    // leave both the direct reconnect and the switch-back paths closed.
    try FileManager.default.moveItem(at: pointer, to: safe)
    await #expect(throws: StorageError.invalidDatabase) { try await restored.libraryBinding(for: selected) }
    await #expect(throws: StorageError.invalidDatabase) { try await restored.allowReconnect(for: selected) }
    await #expect(throws: StorageError.invalidDatabase) {
        try await restored.selectOnRestart("original", for: selected)
    }
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.openSelected(under: box.folder) }
    #expect(!FileManager.default.fileExists(atPath: pointer.path))
    try FileManager.default.moveItem(at: safe, to: pointer)
    try await restored.selectOnRestart("original", for: selected)
    await restored.close()
    let again = try HealthStore.openSelected(under: box.folder)
    #expect(try await again.currentToken() == token)
    #expect(try await again.requiresReconnect())
    await again.close()
}

@Test(arguments: [false, true])
func changedIdentityBetweenPrivatePreflightAndFirstOpenCannotBindStore(replaceDatabase: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed()
    let preflight = try HealthStore.preflightLegacy(at: box.legacy)
    let writer = try Database(box.legacy)
    try writer.exec(replaceDatabase
        ? "UPDATE todayHealthSnapshotDatabase SET id='E657B21B-921C-47E8-9BCC-658CC85009C0'"
        : "UPDATE pairedDevice SET historyCursorEpoch=historyCursorEpoch+1")
    writer.close()
    let changed = try Data(contentsOf: box.legacy)
    #expect(throws: StorageError.concurrentChange) {
        try HealthStore(url: box.db, legacyURL: box.legacy, expectedStoreID: nil,
                        restoredLibrary: false, preflight: preflight)
    }
    // A checkpointed WAL sidecar needs a writable handle to recreate its empty log.
    try #require(FileManager.default.fileExists(atPath: box.db.path))
    let empty = try Database(box.db)
    #expect(try empty.scalar("SELECT name FROM sqlite_schema LIMIT 1") == nil)
    empty.close()
    let retry = try HealthStore(url: box.db, legacyURL: box.legacy)
    #expect(try await retry.activeSource()?.id == "my-whoop")
    await retry.close()
    #expect(try Data(contentsOf: box.legacy) == changed)
}

@Test func openStoreCannotClearReconnectOnAnotherLibraryPointer() async throws {
    let a = try Sandbox(), b = try Sandbox()
    defer { a.destroy(); b.destroy() }
    let first = try HealthStore.openSelected(under: a.folder)
    let token = try await first.activate(.init(id: "whoop", model: "5"))
    let second = try HealthStore.openSelected(under: b.folder)
    let other = try await second.activate(.init(id: "whoop", model: "5"))
    try await second.selectOnRestart("original", for: other)
    let replacement = try Data(contentsOf: b.folder.appending(path: "NOOP3/selection.json"))
    let pointer = a.folder.appending(path: "NOOP3/selection.json")
    try replacement.write(to: pointer, options: .atomic)
    await #expect(throws: StorageError.invalidDatabase) { try await first.libraryBinding(for: token) }
    await #expect(throws: StorageError.invalidDatabase) { try await first.requiresReconnect() }
    await #expect(throws: StorageError.invalidDatabase) { try await first.allowReconnect(for: token) }
    #expect(try Data(contentsOf: pointer) == replacement)
    await first.close()
    await second.close()
}

@Test func schemaValidationAllowsFormattingChangesButRejectsOtherIndexColumns() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let original = try HealthStore.openSelected(under: box.folder)
    await original.close()
    let db = try Database(box.db)
    try db.exec("DROP INDEX workoutStart; CREATE INDEX workoutStart  ON workout(source,start)")
    let same = try HealthStore.openSelected(under: box.folder)
    await same.close()
    try db.exec("DROP INDEX workoutStart; CREATE INDEX workoutStart  ON workout(source,end)")
    db.close()
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.openSelected(under: box.folder) }
}

@Test(arguments: ["empty", "other store", "missing source", "corrupt"])
func librarySwitchVerifiesTheTargetBeforeChangingThePointer(damage: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let first = try HealthStore.openSelected(under: box.folder)
    let token = try await first.activate(.init(id: "original", model: "5"))
    let snapshot = box.folder.appending(path: "backup")
    try await first.backup(to: snapshot)
    try await first.restoreOnRestart(from: snapshot, for: token)
    await first.close()
    let restored = try HealthStore.openSelected(under: box.folder)
    let selected = try #require(await restored.currentToken())
    let pointer = box.folder.appending(path: "NOOP3/selection.json")
    let before = try Data(contentsOf: pointer)
    switch damage {
    case "empty": try Data().write(to: box.db, options: .atomic)
    case "corrupt": try Data(repeating: 17, count: 8192).write(to: box.db, options: .atomic)
    default:
        let db = try Database(box.db)
        try db.exec(damage == "other store" ? "UPDATE state SET storeID='8AFB277A-0D32-4B24-9575-F3F5CB6CAD18'"
                                          : "UPDATE state SET active=NULL")
        db.close()
    }
    await #expect(throws: StorageError.self) { try await restored.selectOnRestart("original", for: selected) }
    #expect(try Data(contentsOf: pointer) == before)
    await restored.close()
    let reopened = try HealthStore.openSelected(under: box.folder)
    #expect(try await reopened.currentToken() == selected)
    await reopened.close()
}
