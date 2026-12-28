import Foundation
import Testing
@_spi(Scoring) @testable import NOOPStorage

private func reviewed(_ day: String) -> DaySummary {
    DaySummary(day: day, model: "noop3.0-candidate.3", timeZoneID: "GMT", recovery: 61,
               metrics: ["reviewedHistory": 1])
}

private let start = Date(timeIntervalSince1970: 1_767_225_600) // 2026-01-01 UTC
private let lower = start.addingTimeInterval(-18 * 3600)
private let upper = start.addingTimeInterval(2 * 86400)

@Test func reviewedDaysAreSealedWithoutTouchingReceiptQueue() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(Source(id: "a", model: "5"))
    let fence = try await store.historyFence(for: token, from: lower, to: upper)
    try await store.ingest(.init(id: "live.pulse", samples: [
        .init(.heartRate, at: upper, value: 65, transport: "realtime")
    ]), for: token)
    let days = [reviewed("2026-01-01"), reviewed("2026-01-02")]
    try await store.insertMissingHistory(days, before: "2026-01-03", expecting: fence, for: token)
    for summary in days { #expect(try await store.isSealed(summary.day, source: token.id)) }
    #expect(try await store.pendingBounds(source: token.id) == upper...upper)
    #expect(try await store.editRevision(source: token.id) == fence.revision)
    #expect(try await store.reversibleImports(source: token.id).isEmpty)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.insertMissingHistory(days, before: "2026-01-03", expecting: fence, for: token)
    }
    await store.close()
}

@Test(arguments: ["edited", "receipt", "pruned", "adoption", "duplicate", "stale", "v62", "imported", "unconfirmed"])
func reviewedDaysFailAsAUnit(reason: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(reason == "v62" ? "INSERT INTO dailyMetric(deviceId,day,recovery) VALUES ('my-whoop','2026-01-02',75)" : "")
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    if reason == "imported" {
        var history = ImportedHistory()
        history.summaries = [DaySummary(day: "2026-01-02", model: "import.whoop", recovery: 75)]
        _ = try await store.importHistory(history, origin: "whoop", fingerprint: "original", for: token)
    }
    let before = try await store.reversibleImports(source: token.id)
    let fence = try await store.historyFence(for: token, from: lower, to: upper)
    if reason == "receipt" || reason == "pruned" {
        let row = try await store.ingest(.init(id: "late", samples: [
            .init(.heartRate, at: lower, value: 70, transport: "historical")
        ]), for: token)
        if reason == "pruned" {
            try await store.markAnalyzed([row], for: token)
            #expect(try await store.pruneLiveReceipts(before: upper, for: token) == 1)
        }
    }
    if reason == "edited" {
        try await store.save(StoredWorkout(id: UUID(), start: lower, end: start, sport: "Run", origin: "manual"), for: token)
    }
    if reason == "stale" { _ = try await store.activate(.init(id: "other", model: "4")) }
    var second = reviewed(reason == "duplicate" ? "2026-01-01" : "2026-01-02")
    if reason == "unconfirmed" { second.metrics = [:] }
    let days = [reviewed("2026-01-01"), second]
    let adoption = reason == "adoption" ? "2026-01-02" : "2026-01-03"
    await #expect(throws: StorageError.self) {
        try await store.insertMissingHistory(days, before: adoption, expecting: fence, for: token)
    }
    let result = try await store.days(from: "2026-01-01", through: "2026-01-02", source: token.id)
    #expect(result.compactMap(\.recovery) == (["v62","imported"].contains(reason) ? [75] : []))
    #expect(try await store.reversibleImports(source: token.id) == before)
    await store.close()
}

@Test func independentReviewCannotCommitWithNewlyChangedBaseline() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(Source(id: "a", model: "5"))
    let first = try await store.historyFence(for: token, from: lower, to: upper)
    let second = try await store.historyFence(for: token, from: lower, to: upper)
    try await store.insertMissingHistory([reviewed("2026-01-01")], before: "2026-01-03", expecting: first, for: token)
    await #expect(throws: StorageError.concurrentChange) {
        try await store.insertMissingHistory([reviewed("2026-01-02")], before: "2026-01-03", expecting: second, for: token)
    }
    let days = try await store.days(from: "2026-01-01", through: "2026-01-02", source: token.id)
    #expect(days.map(\.day) == ["2026-01-01"])
    await store.close()
}

@Test(arguments: ["recovery", "strain", "sleep_performance", "noop_sleep_performance_v2", "sleep_score"])
func standaloneLegacyScoreBlocksTheWholeReview(_ key: String) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let owner = key == "noop_sleep_performance_v2" ? "my-whoop-noop" : "my-whoop"
    try box.seed("""
        INSERT INTO metricSeries VALUES ('\(owner)','2026-01-02','\(key)',0);
        INSERT INTO metricSeries VALUES ('another','2026-01-01','\(key)',71);
        INSERT INTO metricSeries VALUES ('my-whoop','2026-01-01','steps',5000);
        """)
    let original = try Data(contentsOf: box.legacy)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    #expect(try await !store.hasLegacyScore("2026-01-01", for: token))
    #expect(try await store.hasLegacyScore("2026-01-02", for: token))
    let fence = try await store.historyFence(for: token, from: lower, to: upper)
    let days = [reviewed("2026-01-01"), reviewed("2026-01-02")]
    await #expect(throws: StorageError.protectedRecord) {
        try await store.insertMissingHistory(days, before: "2026-01-03", expecting: fence, for: token)
    }
    let visible = try await store.days(from: "2026-01-01", through: "2026-01-02", source: token.id)
    let originalDay = DaySummary(day: "2026-01-02", model: "2.0.4", recovery: key == "recovery" ? 0 : nil,
                                 strain: key == "strain" ? 0 : nil,
                                 sleepScore: key == "recovery" || key == "strain" ? nil : 0, metrics: [key: 0])
    var expected = originalDay
    expected.sourceID = owner
    #expect(visible == [expected])
    #expect(try await store.latestDay(source: token.id) == expected)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(days[1], for: token)
    }
    var importFile = ImportedHistory()
    importFile.summaries = [DaySummary(day: expected.day, model: "import.whoop", recovery: 76)]
    let receipt = try await store.importHistory(importFile, origin: "whoop", fingerprint: "batch", for: token)
    #expect(receipt.inserted == 0 && receipt.skipped == 1)
    #expect(try await store.latestDay(source: token.id) == expected)
    _ = try await store.activate(.init(id: "other", model: "4"))
    await #expect(throws: StorageError.staleSource) { try await store.hasLegacyScore("2026-01-02", for: token) }
    await store.close()
    #expect(try Data(contentsOf: box.legacy) == original)
}

@Test func sparseScoresRemainOrderedAndOnlyFillMissingLegacyValues() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO dailyMetric(deviceId,day,recovery,strain) VALUES
          ('my-whoop','2026-01-02',0,NULL), ('my-whoop','2026-01-04',NULL,0);
        INSERT INTO metricSeries VALUES
          ('my-whoop','2026-01-01','avg_hr',80), ('my-whoop','2026-01-01','strain',42),
          ('my-whoop','2026-01-02','recovery',77), ('my-whoop','2026-01-02','strain',15),
          ('my-whoop','2026-01-03','sleep_score',70), ('my-whoop','2026-01-03','sleep_performance',72),
          ('my-whoop','2026-01-04','recovery',61), ('my-whoop','2026-01-04','strain',17),
          ('my-whoop-noop','2026-01-04','noop_sleep_performance_v2',83),
          ('my-whoop','2026-01-05','steps',3000), ('unrelated','2026-01-06','recovery',99);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let source = try #require(await store.currentToken()).id
    let rows = try await store.days(from: "2026-01-01", through: "2026-01-06", source: source)
    try #require(rows.map(\.day) == ["2026-01-01","2026-01-02","2026-01-03","2026-01-04"])
    #expect(rows[0].metrics["avg_hr"] == 80 && rows[0].strain == 42)
    #expect(rows[1].recovery == 0 && rows[1].strain == 15)
    #expect(rows[2].sleepScore == 72)
    #expect(rows[3].recovery == 61 && rows[3].strain == 0 && rows[3].sleepScore == 83)
    #expect(try await store.latestDay(source: source) == rows[3])
    #expect(try await store.latestDay(source: "unrelated")?.recovery == 99)
    await store.close()
}

@Test func olderSidecarCannotCoverAStandaloneOriginalScore() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("INSERT INTO metricSeries VALUES('my-whoop-noop','2026-01-02','sleep_score',82)")
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    await store.close()
    // A prior build could have imported a conflicting summary into a sidecar.
    var row = DaySummary(day: "2026-01-02", model: "import.whoop", recovery: 64, sleepScore: 95)
    row.sourceID = token.id
    let db = try Database(box.db)
    let bytes = try encoded(row)
    try db.run("INSERT INTO day VALUES(?,?,?,1)", [.text(token.id), .text(row.day), .blob(bytes)])
    db.close()
    let opened = try HealthStore(url: box.db, legacyURL: box.legacy)
    let value = try #require(await opened.latestDay(source: token.id))
    #expect(value.model == "2.0.4" && value.sleepScore == 82 && value.recovery == 64)
    await opened.close()
    let checked = try Database(box.db)
    defer { checked.close() }
    #expect(try checked.bytes("SELECT body FROM day WHERE sealed=1") == bytes)
}
