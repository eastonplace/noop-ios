import CryptoKit
import Foundation
import Testing
@_spi(Scoring) @testable import NOOPStorage

private let transitionID = "36AAFA41-A352-45B3-987F-3CC030285A41"
private let cleanupID = "6F987A1E-2EDF-4906-9080-A8DC0B0C045A"
private let newPin = "200028CD-DE61-4A2C-BC1F-00152343693D"

/// Match 2.0.4's DurableSourceLifecycleStore transaction and JSON keys.
private func transition(_ stage: String, _ kind: String = "selectExisting") -> String {
    let committed = !["planned", "prepared", "aborted"].contains(stage)
    let changed = kind == "selectExisting" ? "second" : "my-whoop"
    let rotates = ["deleteData", "replacePeripheral"].contains(kind)
    let active = rotates ? "my-whoop" : "second"
    let epochs = stage == "planned" ? "NULL,NULL,NULL" : "5,6,7"
    let group = kind == "deleteData" ? "'\(cleanupID)'" : "NULL"
    let scope = #"{"deviceId":"\#(changed)","lineage":"original","cursorEpoch":3,"trimScope":"historical"}"#
    let next = rotates ? scope.replacingOccurrences(of: "original", with: "new")
        .replacingOccurrences(of: ":3", with: ":4") : scope
    let commit = #"{"deviceId":"\#(changed)","activeDeviceId":"\#(active)","previousScope":\#(scope),"nextScope":\#(next)}"#
    var sql = """
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt,peripheralId)
            VALUES('second','WHOOP','5','liveBLE','hr','paired',1,1,'\(newPin)');
        UPDATE pairedDevice SET historyLineage='original',historyCursorEpoch=3;
        INSERT INTO sourceTransitionJournal(transitionId,version,mutationKind,sourceDeviceId,targetDeviceId,
            previousActiveDeviceId,contributorIdsJSON,transitionScope,cleanupWorkId,historicalEpoch,externalEpoch,
            sinkEpoch,stage,commitJSON,createdAt,updatedAt)
        VALUES('\(transitionID)',2,'\(kind)','\(changed)','\(active)','my-whoop',X'5B5D','activeProjection',
            \(group),\(epochs),'\(stage)',\(committed ? "CAST('\(commit)' AS BLOB)" : "NULL"),0,0);
        """
    guard committed else { return sql }
    if rotates {
        sql += "UPDATE pairedDevice SET historyLineage='new',historyCursorEpoch=4 WHERE id='my-whoop';"
    } else {
        let status = kind == "archive" ? "archived" : "paired"
        sql += "UPDATE pairedDevice SET status=CASE WHEN id='second' THEN 'active' ELSE '\(status)' END;"
    }
    if kind == "replacePeripheral" {
        sql += "UPDATE pairedDevice SET peripheralId='42B727DD-7372-406B-8A5F-E9C02913F599' WHERE id='my-whoop';"
    }
    if kind == "deleteData" {
        for category in ["vitals","sleep","workouts","heartRate"] {
            sql += """
                INSERT INTO sourcePrivacyCleanupWork(cleanupWorkId,transitionId,sourceDeviceId,category,
                    remainingImportedIdsJSON,remainingComputedIdsJSON,firstDay,throughDay,
                    recordedTimeZoneIdentifier,state,createdAt,updatedAt)
                VALUES('\(cleanupID)','\(transitionID)','my-whoop','\(category)',X'5B5D',X'5B5D',
                    '2026-01-01','2026-01-02','America/New_York','complete',0,0);
                """
        }
    }
    return sql
}

@Test(arguments: ["planned","prepared","storeCommitted","sinkActivated","workersResumed"])
func interruptedSelectionKeepsDurableOwnerAndRequiresExplicitConnection(stage: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(transition(stage))
    let root = box.folder.appending(path: "OpenWhoop")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    let original = root.appending(path: "whoop.sqlite")
    try FileManager.default.moveItem(at: box.legacy, to: original)
    let before = try Data(contentsOf: original)
    let report = try HealthStore.inspectLegacy(at: original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["whoop.sqlite"])
    #expect(!FileManager.default.fileExists(atPath: box.db.path))
    let pre = ["planned","prepared"].contains(stage)
    #expect(report.resolution == (pre ? .keptPrevious : .usedCommitted))
    #expect(report.pairing == .remembered)
    let store = try HealthStore.openSelected(under: box.folder)
    #expect(store.legacyUpgrade == report)
    #expect(try await store.requiresReconnect())
    let source = try #require(try await store.activeSource())
    #expect(source.id == (pre ? "my-whoop" : "second"))
    #expect(source.peripheralID?.uuidString == (pre ? "598155EE-7159-42D4-8114-A4252F34A99D" : newPin))
    let token = try #require(await store.currentToken())
    #expect(try await store.libraryBinding(for: token).requiresReconnect)
    try await store.allowReconnect(for: token)
    #expect(try await !store.libraryBinding(for: token).requiresReconnect)
    await store.close()
    let again = try HealthStore.openSelected(under: box.folder)
    #expect(try await !again.requiresReconnect())
    await again.close()
    #expect(try Data(contentsOf: original) == before)
}

@Test(arguments: ["archive","replacePeripheral","deleteData"])
func committedMutationUsesVerifiedNextScope(kind: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(transition("storeCommitted", kind))
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    #expect(store.legacyUpgrade?.resolution == .usedCommitted)
    let source = try #require(await store.activeSource())
    #expect(source.id == (kind == "archive" ? "second" : "my-whoop"))
    if kind == "archive" {
        #expect(try await store.sources().first { $0.id == "my-whoop" }?.archived == true)
    }
    if kind == "replacePeripheral" {
        #expect(source.peripheralID?.uuidString == "42B727DD-7372-406B-8A5F-E9C02913F599")
    }
    await store.close()
}

@Test func deferredCleanupSurvivesCompletedJournalAndCommittedWAL() throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(transition("complete","deleteData"))
    let writer = try Database(box.legacy)
    defer { writer.close() }
    try writer.exec("""
        UPDATE sourcePrivacyCleanupWork SET state='retryable',authorizationBlockedAt=400,nextAttemptAt=1300
            WHERE category='heartRate';
        UPDATE sourcePrivacyCleanupWork SET state='running',leaseOwner='known',leaseExpiresAt=1500 WHERE category='sleep';
        """)
    let expected = LegacyUpgradeIssue(.healthAuthorization, categories: [.heartRate,.sleep], retryAt: at(1300))
    let wal = URL(fileURLWithPath: box.legacy.path + "-wal")
    let data = try Data(contentsOf: wal)
    #expect(!data.isEmpty)
    #expect(throws: expected) { try HealthStore.inspectLegacy(at: box.legacy) }
    #expect(try Data(contentsOf: wal) == data)
    #expect(throws: expected) { try HealthStore(url: box.db, legacyURL: box.legacy) }
    #expect(try writer.scalar("SELECT count(*) FROM sourcePrivacyCleanupWork WHERE state!='complete'") == "2")
    try writer.exec("UPDATE sourcePrivacyCleanupWork SET state='complete',leaseOwner=NULL,leaseExpiresAt=NULL")
    #expect(try HealthStore.inspectLegacy(at: box.legacy).resolution == .unchanged)
}

@Test func deniedUpgradesNeverExhibitRetiredDataOrMutatePrivacyIntent() throws {
    typealias Issue = LegacyUpgradeIssue
    let deleted = transition("workersResumed", "deleteData")
    let cleanup = "UPDATE sourcePrivacyCleanupWork SET "
    let inputs: [(String, Issue)] = [
        (transition("prepared","deleteData"), Issue(.unfinishedDeletion)),
        (deleted + cleanup + "state='pending' WHERE category='vitals'", Issue(.healthCleanup, categories: [.vitals])),
        (deleted + cleanup + "state='quarantined',lastRearmedAt=100 WHERE category='workouts'",
         Issue(.quarantined, categories: [.workouts], retryAt: at(86500))),
        (transition("complete", "deleteData") + "UPDATE sourceTransitionJournal SET commitJSON=NULL", Issue(.inconsistentTransition)),
        (deleted + "DELETE FROM sourcePrivacyCleanupWork WHERE category='sleep'", Issue(.inconsistentTransition)),
        (deleted + cleanup + "sourceDeviceId='second'", Issue(.inconsistentTransition)),
        // Simulate damaged category evidence even though a healthy v62 CHECK rejects it.
        (deleted + "PRAGMA ignore_check_constraints=ON;" + cleanup + "category='extra' WHERE category='sleep';" +
            "PRAGMA ignore_check_constraints=OFF;", Issue(.inconsistentTransition)),
        (transition("prepared") + "UPDATE sourceTransitionJournal SET previousActiveDeviceId='second'", Issue(.inconsistentTransition)),
        (transition("prepared") + "UPDATE sourceTransitionJournal SET version=1", Issue(.inconsistentTransition)),
        (transition("sinkActivated") + "UPDATE sourceTransitionJournal SET commitJSON=X'00'", Issue(.inconsistentTransition)),
        (transition("storeCommitted") + "UPDATE pairedDevice SET historyCursorEpoch=0", Issue(.inconsistentTransition)),
        (transition("planned") + "UPDATE pairedDevice SET peripheralId=lower('\(newPin)')", Issue(.ambiguousPairing))
    ]
    for (sql, expected) in inputs {
        let box = try Sandbox()
        defer { box.destroy() }
        try box.seed(sql)
        let original = try Data(contentsOf: box.legacy)
        #expect(throws: expected) { try HealthStore.inspectLegacy(at: box.legacy) }
        #expect(throws: expected) { try HealthStore(url: box.db, legacyURL: box.legacy) }
        #expect(try Data(contentsOf: box.legacy) == original)
        #expect(FileManager.default.fileExists(atPath: box.db.path))
        let db = try Database(box.db)
        #expect(try db.scalar("SELECT 1 FROM sqlite_schema WHERE name='source'") == nil)
        db.close()
    }
}

@Test func explicitBindingOfUnpinnedHistorySurvivesReopenButLegacyRotationDoesNot() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("UPDATE pairedDevice SET peripheralId=NULL")
    #expect(try HealthStore.inspectLegacy(at: box.legacy).pairing == .unbound)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    var source = try #require(await store.activeSource())
    #expect(source.peripheralID == nil)
    source.peripheralID = UUID()
    _ = try await store.activate(source)
    await store.close()
    let again = try HealthStore(url: box.db, legacyURL: box.legacy)
    #expect(try await again.activeSource() == source)
    await again.close()
    let writer = try Database(box.legacy)
    try writer.exec("UPDATE pairedDevice SET historyLineage='rotated',historyCursorEpoch=1")
    writer.close()
    #expect(throws: LegacyUpgradeIssue(.changedRegistry)) { try HealthStore(url: box.db, legacyURL: box.legacy) }
}

@Test func validChecksumCannotConcealDeferredPrivacyCleanupFromRestore() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(transition("complete", "deleteData"))
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let archive = box.folder.appending(path: "snapshot")
    try await store.backup(to: archive)
    await store.close()
    // Simulate a structurally valid snapshot made while v2 was still finishing Health cleanup.
    let copy = archive.appending(path: "whoop.sqlite")
    let writer = try Database(copy)
    try writer.exec("UPDATE sourcePrivacyCleanupWork SET state='pending' WHERE category='sleep'")
    writer.close()
    let manifest = archive.appending(path: "manifest.json")
    var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String:Any])
    json["legacyHash"] = Data(SHA256.hash(data: try Data(contentsOf: copy))).base64EncodedString()
    try JSONSerialization.data(withJSONObject: json).write(to: manifest)
    let issue = LegacyUpgradeIssue(.healthCleanup, categories: [.sleep])
    await #expect(throws: issue) { try await HealthStore.verifyBackup(at: archive) }
    let destination = box.folder.appending(path: "result")
    await #expect(throws: issue) { try await HealthStore.restoreBackup(from: archive, to: destination) }
    #expect(!FileManager.default.fileExists(atPath: destination.path))
}

private func unresolvedFixture(_ box: Sandbox, _ sql: String) throws -> URL {
    try box.seed(sql)
    let dir = box.folder.appending(path: "OpenWhoop")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    let file = dir.appending(path: "whoop.sqlite")
    try FileManager.default.moveItem(at: box.legacy, to: file)
    return file
}

@Test(arguments: ["planned","prepared","storeCommitted","complete"])
func isolatedRecoveryLeavesV62AndCommittedWALUntouched(stage: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let old = try unresolvedFixture(box, transition(stage, "deleteData"))
    let writer = try Database(old)
    defer { writer.close() }
    let localPending = ["planned", "prepared"].contains(stage)
    if !localPending {
        try writer.exec("UPDATE sourcePrivacyCleanupWork SET state='pending' WHERE category='heartRate'")
    }
    try writer.exec("""
        INSERT INTO sleepSession(deviceId,startTs,endTs,userEdited,startTsAdjusted)
            VALUES('second',1000,5000,1,900);
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES('second','2026-12-01',87);
        INSERT INTO liftReceiptState VALUES('second',CAST('{"current":{"title":"Synthetic session"}}' AS BLOB));
        """)
    let issue = localPending ? LegacyUpgradeIssue(.unfinishedDeletion)
        : LegacyUpgradeIssue(.healthCleanup, categories: [.heartRate])
    let originals = ["","-wal","-shm"].map { URL(fileURLWithPath: old.path + $0) }
    let originalBytes = try originals.map { try Data(contentsOf: $0) }
    #expect(!originalBytes[1].isEmpty)
    #expect(throws: issue) { try HealthStore.openSelected(under: box.folder) }
    #expect(!FileManager.default.fileExists(atPath: box.db.path))
    #expect(try !HealthStore.isolatedLibraryExists(under: box.folder))
    try HealthStore.startIsolated(under: box.folder, confirming: issue)
    #expect(try HealthStore.isolatedLibraryExists(under: box.folder))
    #expect(throws: StorageError.invalidDatabase) {
        try HealthStore.startIsolated(under: box.folder, confirming: issue)
    }
    let isolated = try HealthStore.openSelected(under: box.folder)
    #expect(isolated.isIsolated)
    #expect(isolated.legacyUpgrade == nil)
    #expect(try await isolated.activeSource() == nil)
    #expect(try await isolated.sources().isEmpty)
    #expect(try await isolated.libraries().count == 1)
    #expect(try await isolated.requiresReconnect())
    #expect(try await isolated.folderBackup() == nil)
    #expect(try await isolated.latestDay(source: "second") == nil)
    #expect(try await isolated.sleep(from: at(1), to: at(6000), source: "second").isEmpty)
    #expect(try await isolated.legacyLiftState(source: "second") == nil)
    let token = try await isolated.activate(Source(id: "local", model: "WHOOP"))
    #expect(try await isolated.requiresReconnect())
    await #expect(throws: StorageError.invalid("isolated library")) {
        try await isolated.restoreLegacyOnRestart(from: old, for: token)
    }
    await #expect(throws: StorageError.invalid("isolated library")) {
        try await isolated.restoreOnRestart(from: box.folder, for: token)
    }
    await #expect(throws: StorageError.invalid("isolated library")) {
        try await isolated.selectOnRestart("original", for: token)
    }
    await isolated.close()
    #expect(try originals.map { try Data(contentsOf: $0) } == originalBytes)
    // Opening the new library is independent of whether the old archive is available.
    writer.close()
    let moved = box.folder.appending(path: "offline.sqlite")
    try FileManager.default.moveItem(at: old, to: moved)
    let reopened = try HealthStore.openSelected(under: box.folder)
    #expect(try await reopened.currentToken() == token)
    #expect(try await reopened.requiresReconnect())
    try await reopened.allowReconnect(for: token)
    #expect(try await !reopened.requiresReconnect())
    await reopened.close()
    try FileManager.default.moveItem(at: moved, to: old)
    let again = try HealthStore.openSelected(under: box.folder)
    #expect(again.isIsolated)
    #expect(try await again.currentToken() == token)
    #expect(try await !again.requiresReconnect())
    #expect(try await again.latestDay(source: "second") == nil)
    await again.close()
}

@Test func isolatedRecoveryNeverFallsBackOrPublishesAbandonedStage() throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let original = try unresolvedFixture(box, transition("prepared", "deleteData"))
    let issue = LegacyUpgradeIssue(.unfinishedDeletion)
    let abandoned = box.folder.appending(path: ".noop-empty-abandoned")
    try FileManager.default.createDirectory(at: abandoned, withIntermediateDirectories: false)
    #expect(throws: issue) { try HealthStore.openSelected(under: box.folder) }
    #expect(try FileManager.default.contentsOfDirectory(atPath: original.deletingLastPathComponent().path) == ["whoop.sqlite"])
    try HealthStore.startIsolated(under: box.folder, confirming: issue)
    let pointer = box.folder.appending(path: "NOOP3-Isolated/NOOP3/selection.json")
    try FileManager.default.moveItem(at: pointer, to: abandoned.appending(path: "selection.json"))
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.openSelected(under: box.folder) }
    #expect(throws: StorageError.invalidDatabase) { try HealthStore.startIsolated(under: box.folder, confirming: issue) }
    #expect(!FileManager.default.fileExists(atPath: box.db.path))
}

@Test func isolatedRecoveryRejectsChangedIntentAndOtherFailures() throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let old = try unresolvedFixture(box, transition("prepared", "deleteData"))
    let issue = LegacyUpgradeIssue(.unfinishedDeletion)
    #expect(throws: issue) { try HealthStore.openSelected(under: box.folder) }
    let writer = try Database(old)
    defer { writer.close() }
    try writer.exec("UPDATE sourceTransitionJournal SET previousActiveDeviceId='second'")
    #expect(throws: LegacyUpgradeIssue(.inconsistentTransition)) { try HealthStore.openSelected(under: box.folder) }
    #expect(throws: StorageError.concurrentChange) { try HealthStore.startIsolated(under: box.folder, confirming: issue) }
    try writer.exec("UPDATE sourceTransitionJournal SET stage='aborted'")
    #expect(throws: StorageError.concurrentChange) { try HealthStore.startIsolated(under: box.folder, confirming: issue) }
    try writer.exec("DROP TABLE sleepSession")
    #expect(throws: StorageError.legacyMismatch) { try HealthStore.startIsolated(under: box.folder, confirming: issue) }
    #expect(try !HealthStore.isolatedLibraryExists(under: box.folder))
}

@Test func v62PreflightReadsCommittedWALAcrossSelectionWithoutAlteringCorrectionsOrDraft() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let old = try unresolvedFixture(box, "")
    let writer = try Database(old)
    defer { writer.close() }
    let draft = #"{"current":{"title":"Synthetic draft"}}"#
    try writer.exec(transition("storeCommitted") + """
        INSERT INTO sleepSession(deviceId,startTs,endTs,userEdited,startTsAdjusted)
            VALUES('second',1000,5000,1,900);
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES
            ('my-whoop','2026-12-01',67), ('second','2026-12-01',83);
        INSERT INTO liftReceiptState VALUES('second',CAST('\(draft)' AS BLOB));
        """)
    let wal = URL(fileURLWithPath: old.path + "-wal")
    let bytes = try Data(contentsOf: wal)
    let report = try HealthStore.inspectLegacy(at: old)
    #expect(report.resolution == .usedCommitted)
    #expect(!bytes.isEmpty)
    #expect(try Data(contentsOf: wal) == bytes)
    let store = try HealthStore.openSelected(under: box.folder)
    #expect(!store.isIsolated)
    #expect(try await store.activeSource()?.id == "second")
    #expect(try await store.requiresReconnect())
    #expect(try await store.latestDay(source: "second")?.recovery == 83)
    #expect(try await store.latestDay(source: "my-whoop")?.recovery == 67)
    #expect(try await store.legacyLiftState(source: "second") == Data(draft.utf8))
    #expect(try await store.legacyLiftState(source: "my-whoop") == nil)
    let night = try #require(try await store.sleep(from: at(910), to: at(920), source: "second").first)
    #expect(night.adjustedStart == at(900) && night.userEdited)
    await store.close()
    #expect(try Data(contentsOf: wal) == bytes)
}

@Test(arguments: ["retryable", "running", "quarantined", "authorization"])
func isolatedRecoverySupportsDeferredWorkWithoutReplayingStrapHistory(_ state: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let old = try unresolvedFixture(box, transition("complete", "deleteData"))
    let writer = try Database(old)
    defer { writer.close() }
    let change: String
    let reason: LegacyUpgradeIssue.Reason
    switch state {
    case "running":
        change = "state='running',leaseOwner='test',leaseExpiresAt=86400"
        reason = .healthCleanup
    case "quarantined":
        change = "state='quarantined',lastRearmedAt=0"
        reason = .quarantined
    case "authorization":
        change = "state='retryable',authorizationBlockedAt=85500,nextAttemptAt=86400"
        reason = .healthAuthorization
    default:
        change = "state='retryable',nextAttemptAt=86400"
        reason = .healthCleanup
    }
    try writer.exec("UPDATE sourcePrivacyCleanupWork SET \(change) WHERE category='workouts'")
    let files = ["", "-wal", "-shm"].map { URL(fileURLWithPath: old.path + $0) }
    let original = try files.map { try Data(contentsOf: $0) }
    let issue = LegacyUpgradeIssue(reason, categories: [.workouts], retryAt: at(86400))
    #expect(throws: issue) { try HealthStore.openSelected(under: box.folder) }
    try HealthStore.startIsolated(under: box.folder, confirming: issue)
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(Source(id: "my-whoop", model: "5"))
    #expect(try await store.requiresReconnect())
    try await store.allowReconnect(for: token)
    await store.close()
    let reopened = try HealthStore.openSelected(under: box.folder)
    func sample(_ transport: String) -> SensorSample {
        .init(.heartRate, at: at(1000), value: 67, transport: transport)
    }
    let forbidden: [SensorBatch] = [
        .init(id: "history.frame", samples: [sample("realtime")], raw: Data([1])),
        .init(id: "live.mixed", samples: [sample("standard"), sample("historical")]),
        .init(id: "live.raw", samples: [sample("raw")]),
        .init(id: "live.opaque", samples: [], raw: Data([1])),
        .init(id: "live.cursor", samples: [sample("realtime")], cursor: Data([1])),
        .init(id: "live.unknown", samples: [sample("future")])
    ]
    for packet in forbidden {
        await #expect(throws: StorageError.protectedRecord) { try await reopened.ingest(packet, for: token) }
        #expect(try await reopened.rawBatch(id: packet.id, source: token.id) == nil)
    }
    #expect(try await reopened.latestCursor(source: token.id) == nil)
    #expect(try await reopened.pendingBounds(source: token.id) == nil)
    #expect(try await reopened.latestSamples(.heartRate, source: token.id, limit: 1).isEmpty)
    await #expect(throws: StorageError.protectedRecord) {
        try await reopened.historyFence(for: token, from: at(1), to: at(1000))
    }
    await #expect(throws: StorageError.protectedRecord) {
        try await reopened.importHistory(ImportedHistory(), origin: "whoop", fingerprint: "old", for: token)
    }
    try await reopened.ingest(.init(id: "live.new", samples: [sample("realtime"), sample("standard")]), for: token)
    try await reopened.ingest(.init(id: "battery.new", samples: [
        .init(.battery, at: at(1000), value: 88, transport: "event")
    ]), for: token)
    #expect(try await reopened.latestSamples(.heartRate, source: token.id, limit: 1).first?.value == 67)
    await reopened.close()
    #expect(try files.map { try Data(contentsOf: $0) } == original)
}

@Test func cleanupDiagnosisNamesOnlyTheOutstandingCategories() {
    let issue = LegacyUpgradeIssue(.healthAuthorization, categories: [.workouts, .heartRate], retryAt: at(1300))
    let text = issue.pendingHealthWork ?? ""
    #expect(text.contains("heart rate"))
    #expect(text.contains("workouts"))
    #expect(!text.contains("sleep"))
    #expect(!text.contains("1300"))
    #expect(LegacyUpgradeIssue(.unfinishedDeletion).pendingHealthWork == nil)
}
