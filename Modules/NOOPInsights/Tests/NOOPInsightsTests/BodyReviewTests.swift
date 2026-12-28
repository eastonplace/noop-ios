#if os(macOS)
import Foundation
import NOOPPipeline
import NOOPStorage
import SQLite3
import Testing
@testable import NOOPInsights

private func makeBodyHistory(_ root: URL, paired: Bool) throws -> URL {
    let source = root.appending(path: "OpenWhoop/whoop.sqlite")
    try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
    let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../NOOPStorage/Tests/NOOPStorageTests/Schema/v62.sql").standardizedFileURL
    let sql = try String(contentsOf: schema, encoding: .utf8) + """
        INSERT INTO todayHealthSnapshotDatabase VALUES ('\(UUID().uuidString)');
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt,peripheralId)
          VALUES ('original','WHOOP','4.0','liveBLE','hr','active',0,0,\(paired ? "'\(UUID().uuidString)'" : "NULL")),
                 ('other','WHOOP','5.0','liveBLE','hr','paired',0,0,'\(UUID().uuidString)');
        INSERT INTO dayOwnership(day,deviceId,locked) VALUES ('2026-07-11','other',1);
        INSERT INTO metricSeries VALUES
          ('apple-health','2026-07-10','weight',77),('apple-health','2026-07-10','lean_mass',66),
          ('apple-health','2026-07-10','body_fat',14.8),('apple-health','2026-07-10','bmi',23.2),
          ('apple-health','2026-07-10','vo2max',45),('apple-health','2026-07-11','weight',78),
          ('other','2026-07-10','weight',82);
        """
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(source.path, &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
    return source
}

@Test func earlierBodyReviewIsOptInPerDayAndManualWins() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let original = try makeBodyHistory(root, paired: true)
    let before = try Data(contentsOf: original)
    let store = try HealthStore.openSelected(under: root)
    let session = try #require(try await SourceSession.current(in: store))
    let day = "2026-07-10"
    #expect(try await store.canReviewLegacyBody(for: session.token))
    #expect(try await BodyReview.load(session, day: day, requested: false) == nil)
    let saved = try #require(try await BodyReview.load(session, day: day, requested: true))
    #expect(saved.previous == BodyLog(weight: 77, fat: 14.8, lean: 66, bmi: 23.2))
    #expect(saved.reading(.weight)?.manual == false)
    #expect(try await store.reviewLegacyBody(on: day, for: session.token).count == 4)
    await #expect(throws: StorageError.protectedRecord) {
        try await BodyReview.load(session, day: "2026-07-11", requested: true)
    }
    #expect(try await store.days(from: day, through: day, source: session.id).isEmpty)
    for name in ["health", "health.export", "settings", "insights.body"] {
        #expect(try await store.blobIDs(namespace: name, source: session.id).isEmpty)
    }

    let manual = BodyLog(weight: 75)
    try await manual.save(session, day: day, replacing: .init())
    let updated = try #require(try await BodyReview.load(session, day: day, requested: true))
    #expect(updated.reading(.weight)?.manual == true)
    #expect(updated.reading(.weight)?.value == 75)
    #expect(updated.reading(.fat)?.value == 14.8)
    try await BodyLog().save(session, day: day, replacing: manual)
    let cleared = try #require(try await BodyReview.load(session, day: day, requested: true))
    #expect(cleared.reading(.weight)?.value == 77 && cleared.reading(.weight)?.manual == false)

    let other = try #require(try await store.sources().first { $0.id == "other" })
    let switched = try await SourceSession.activate(other, in: store)
    for owner in [session, switched] {
        #expect(try await !store.canReviewLegacyBody(for: owner.token))
        await #expect(throws: StorageError.protectedRecord) {
            try await BodyReview.load(owner, day: day, requested: true)
        }
    }
    await store.close()
    #expect(try Data(contentsOf: original) == before)
}

@Test func restoredOrUnpairedHistoryCannotReadEarlierBodyValues() async throws {
    for paired in [true, false] {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeBodyHistory(root, paired: paired)
        let store = try HealthStore.openSelected(under: root)
        let token = try #require(try await store.currentToken())
        if paired {
            let backup = root.appending(path: "backup")
            try await store.backup(to: backup)
            try await store.restoreOnRestart(from: backup, for: token)
            #expect(try await !store.canReviewLegacyBody(for: token))
        }
        await store.close()
        let opened = try HealthStore.openSelected(under: root)
        let current = try #require(try await opened.currentToken())
        try await opened.allowReconnect(for: current)
        #expect(try await !opened.canReviewLegacyBody(for: current))
        await #expect(throws: StorageError.protectedRecord) {
            try await opened.reviewLegacyBody(on: "2026-07-10", for: current)
        }
        await opened.close()
    }
}
#endif
