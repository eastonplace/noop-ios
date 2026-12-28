import Foundation
import Testing
@testable import NOOPStorage

@Test func optionalFolderBackupsThrottleAndPreserveAllSnapshots() async throws {
    let fixture = try Sandbox()
    defer { fixture.destroy() }
    try fixture.seed()
    let original = fixture.folder.appending(path: "OpenWhoop")
    try FileManager.default.createDirectory(at: original, withIntermediateDirectories: false)
    try FileManager.default.moveItem(at: fixture.legacy, to: original.appending(path: "whoop.sqlite"))
    let folder = fixture.folder.appending(path: "chosen")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try HealthStore.openSelected(under: fixture.folder)
    let token = try #require(await store.currentToken())
    #expect(try await store.folderBackup() == nil)
    #expect(try await !store.backUpIfDue(for: token))
    try await store.setBackupFolder(folder, for: token)
    let saved = at(1_000_000)
    #expect(try await store.backUpIfDue(for: token, now: saved))
    #expect(try await store.folderBackup()?.lastSaved == saved)
    #expect(try await !store.backUpIfDue(for: token, now: saved.addingTimeInterval(100_000)))
    try await store.save(JournalEntry(day: "2026-12-24", note: "new"), for: token)
    #expect(try await !store.backUpIfDue(for: token, now: saved.addingTimeInterval(86_399)))
    #expect(try await store.backUpIfDue(for: token, now: saved.addingTimeInterval(100_001)))
    let archives = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    #expect(archives.count == 2)
    for archive in archives {
        try await HealthStore.verifyBackup(at: archive)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: archive.path)) ==
                Set(["noop.sqlite","whoop.sqlite","manifest.json"]))
    }
    try await store.restoreOnRestart(from: archives[0], for: token)
    await store.close()
    let restored = try HealthStore.openSelected(under: fixture.folder)
    let restoredToken = try #require(await restored.currentToken())
    #expect(try await restored.folderBackup() == nil)
    try await restored.selectOnRestart("original", for: restoredToken)
    await restored.close()
    let back = try HealthStore.openSelected(under: fixture.folder)
    #expect(try await back.folderBackup()?.name == "chosen")
    try await back.setBackupFolder(nil, for: token)
    #expect(try await back.folderBackup() == nil)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    await back.close()
}

@Test func missingFolderFailsVisiblyAndBacksOff() async throws {
    let fixture = try Sandbox()
    defer { fixture.destroy() }
    let folder = fixture.folder.appending(path: "chosen")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try HealthStore.openSelected(under: fixture.folder)
    let token = try await store.activate(.init(id: "test", model: "4"))
    try await store.setBackupFolder(folder, for: token)
    try FileManager.default.removeItem(at: folder)
    await #expect(throws: (any Error).self) { try await store.backUpIfDue(for: token, now: at(1000)) }
    #expect(try await store.folderBackup()?.failed == true)
    #expect(try await !store.backUpIfDue(for: token, now: at(1100)))
    try await store.setBackupFolder(nil, for: token)
    await store.close()
}

@Test func undoRemovesOnlyUnchangedInsertedRowsAndNoUnderlyingScores() async throws {
    let fixture = try Sandbox()
    defer { fixture.destroy() }
    try fixture.seed("INSERT INTO dailyMetric(deviceId,day,recovery) VALUES('my-whoop','2026-12-23',78)")
    let store = try HealthStore(url: fixture.db, legacyURL: fixture.legacy)
    let token = try #require(await store.currentToken())
    try await store.save(DaySummary(day: "2026-12-24", model: "computed", recovery: 80), for: token)
    var input = ImportedHistory()
    input.summaries = [23,24,25].map { .init(day: "2026-12-\($0)", model: "import.whoop", recovery: 55) }
    input.sleep = [("2026-12-25", .init(start: at(200), end: at(400), origin: "import.whoop"))]
    input.workouts = [1000,1500].map {
        .init(id: UUID(), start: at($0), end: at($0 + 300), sport: "Run", origin: "import.gpx", payload: Data([1]))
    }
    input.journal = [JournalEntry(day: "2026-12-25", answers: ["Removed": .init(yes: false), "Keep": .init(yes: true)]),
                     JournalEntry(day: "2026-12-26", answers: ["Keep": .init(yes: false)])]
    input.healthTotals = ["2026-12-25": Data([8]), "2026-12-26": Data([9])]
    let receipt = try await store.importHistory(input, origin: "WHOOP", fingerprint: "hash", for: token)
    #expect(receipt.inserted == 8 && receipt.skipped == 2)
    let batch = try #require(await store.reversibleImports(source: token.id).first)
    let range = DateInterval(start: at(0), end: at(2000))
    #expect(try await store.provenance(source: token.id, from: "2026-12-23", through: "2026-12-26",
                                       instants: range).count == 8)
    var edited = input.workouts[0]
    edited.payload = Data([2])
    try await store.save(edited, for: token)
    try await store.setAnswer(true, question: "Keep", day: "2026-12-26", for: token)
    try await store.putBlob(Data([11]), namespace: "health", id: "2026-12-26", for: token)
    #expect(try await store.undoImport(batch, for: token) == 5)
    #expect(try await store.removedImportWorkouts(for: token) == [input.workouts[1].id])
    let days = try await store.days(from: "2026-12-23", through: "2026-12-26", source: token.id)
    #expect(days.compactMap(\.recovery).sorted() == [78,80])
    #expect(try await store.workouts(from: at(0), to: at(2500), source: token.id) == [edited])
    #expect(try await store.sleep(from: at(0), to: at(2500), source: token.id).isEmpty)
    #expect(try await store.journalQuestions(source: token.id) == ["Keep"])
    #expect(try await store.blob(namespace: "health", id: "2026-12-26", source: token.id) == Data([11]))
    #expect(try await store.reversibleImports(source: token.id).isEmpty)
    await #expect(throws: StorageError.concurrentChange) { try await store.undoImport(batch, for: token) }
    await store.close()
}

@Test func archivedWHOOPCannotClaimSharedJournalOrFileWorkouts() async throws {
    let fixture = try Sandbox()
    defer { fixture.destroy() }
    try fixture.seed("""
        UPDATE pairedDevice SET status='archived';
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
            VALUES('active-new','WHOOP','5.0','liveBLE','hr','active',0,0);
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES('my-whoop-noop','2026-12-23',63);
        INSERT INTO workout(deviceId,startTs,endTs,sport,source) VALUES ('lifting',100,300,'Lift','manual');
        INSERT INTO journal VALUES('noop-journal','2026-12-23','global',1,NULL,NULL),
            ('my-whoop','2026-12-23','archived',1,NULL,NULL);
        """)
    let store = try HealthStore(url: fixture.db, legacyURL: fixture.legacy)
    #expect(try await store.latestDay(source: "active-new") == nil)
    #expect(try await store.latestDay(source: "my-whoop")?.recovery == 63)
    #expect(try await store.journalQuestions(source: "my-whoop") == ["archived"])
    #expect(try await store.journalQuestions(source: "active-new") == ["global"])
    #expect(try await store.journals(from: "2026-12-23", through: "2026-12-23", source: "my-whoop")
        .first?.answers["global"] == nil)
    #expect(try await store.workouts(from: at(0), to: at(400), source: "my-whoop").isEmpty)
    #expect(try await store.workouts(from: at(0), to: at(400), source: "active-new").count == 1)
    await store.close()
}

@Test(arguments: ["manifest.json", "noop.sqlite", "whoop.sqlite"], [false, true])
func damagedBackupMemberTriggersFreshSnapshot(member: String, changed: Bool) async throws {
    let fixture = try Sandbox()
    defer { fixture.destroy() }
    try fixture.seed()
    let fm = FileManager.default
    let original = fixture.folder.appending(path: "OpenWhoop")
    try fm.createDirectory(at: original, withIntermediateDirectories: false)
    try fm.moveItem(at: fixture.legacy, to: original.appending(path: "whoop.sqlite"))
    let folder = fixture.folder.appending(path: "chosen")
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = try HealthStore.openSelected(under: fixture.folder)
    let token = try #require(await store.currentToken())
    try await store.setBackupFolder(folder, for: token)
    let saved = at(1_000_000)
    #expect(try await store.backUpIfDue(for: token, now: saved))
    let before = try #require(try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first)
    let path = before.appending(path: member)
    if changed {
        // Truncate a previous member, then advance the live database.
        try Data().write(to: path)
        try await store.save(JournalEntry(day: "2026-12-24", note: "new"), for: token)
    } else {
        // Even a same-size in-place change invalidates the unchanged-source shortcut.
        let file = try FileHandle(forWritingTo: path)
        try file.write(contentsOf: Data([0]))
        try file.close()
    }
    let damaged = try Data(contentsOf: path)
    #expect(try await store.backUpIfDue(for: token, now: saved.addingTimeInterval(90_000)))
    let archives = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    #expect(archives.count == 2)
    #expect(try Data(contentsOf: path) == damaged)
    let replacement = try #require(archives.first { $0.lastPathComponent != before.lastPathComponent })
    try await HealthStore.verifyBackup(at: replacement)
    let fresh = try Database(replacement.appending(path: "noop.sqlite"), readOnly: true)
    #expect(try fresh.scalar("SELECT count(*) FROM journal") == (changed ? "1" : "0"))
    fresh.close()
    #expect(try await !store.backUpIfDue(for: token, now: saved.addingTimeInterval(180_000)))
    await store.close()
}

@Test func damagedLegacyCloneFallsBackToOriginal() async throws {
    let fixture = try Sandbox()
    defer { fixture.destroy() }
    try fixture.seed()
    let fm = FileManager.default
    let original = fixture.folder.appending(path: "OpenWhoop")
    try fm.createDirectory(at: original, withIntermediateDirectories: false)
    try fm.moveItem(at: fixture.legacy, to: original.appending(path: "whoop.sqlite"))
    let store = try HealthStore.openSelected(under: fixture.folder)
    let prior = fixture.folder.appending(path: "prior")
    let first = try await store.snapshot(to: prior, reuse: nil, automatic: true)
    let hash = try #require(first.legacyHash)
    // Model damage after preflight but before the clone operation.
    let path = prior.appending(path: "whoop.sqlite")
    try Data().write(to: path)
    let next = fixture.folder.appending(path: "replacement")
    let second = try await store.snapshot(to: next, reuse: (path, hash), automatic: true)
    #expect(second.legacyHash == hash)
    try await HealthStore.verifyBackup(at: next)
    #expect(try Data(contentsOf: path).isEmpty)
    #expect(try !fm.contentsOfDirectory(atPath: fixture.folder.path).contains { $0.hasPrefix(".noop-") })
    await store.close()
}
