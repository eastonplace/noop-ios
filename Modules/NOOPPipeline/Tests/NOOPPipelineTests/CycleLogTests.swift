import Foundation
import NOOPLogic
import NOOPStorage
import Testing
import NOOPPipeline
#if os(macOS)
import SQLite3
#endif

private func cycleFixture(_ run: (Context) async throws -> Void) async throws {
    let c = try await Context()
    do { try await run(c) }
    catch { try? await c.finish(); throw error }
    try await c.finish()
}

struct CycleLogTests {
    @Test func privateEditsRejectInvalidDatesAndStaleViewsAndLeaveScoresAlone() async throws {
        try await cycleFixture { c in
            let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
            let date = try #require(clock.start("2026-04-01"))
            let key = "2026-03-10"
            let source = c.client
            try await c.store.save(DaySummary(day: key, model: "2.0.4", recovery: 92), for: source.token, sealed: true)
            let before = try await c.store.editRevision(source: source.id)
            func apply(_ change: CycleHistory.Change, _ prior: CycleHistory) async throws -> CycleHistory {
                try await source.applyCycleChange(change, reviewing: prior, clock: clock, now: date)
            }
            let off = try await source.cycleLog()
            #expect(!off.enabled && off.starts.isEmpty)
            await #expect(throws: StorageError.protectedRecord) { try await apply(.add(key), off) }
            let empty = try await apply(.enable, off)
            let one = try await apply(.add(key), empty)
            await #expect(throws: StorageError.concurrentChange) { try await apply(.clear, empty) }
            for bad in ["2026-02-29", "2026-3-01", "2026-04-02", key] {
                await #expect(throws: StorageError.self) { try await apply(.add(bad), one) }
            }
            let two = try await apply(.add("2026-02-10"), one)
            #expect(two.starts == ["2026-02-10", key])
            #expect(two.interval(endingAt: 1, clock: clock) == 28)
            await #expect(throws: StorageError.self) { try await apply(.edit(key, "2026-02-10"), two) }
            let edited = try await apply(.edit(key, "2026-03-11"), two)
            #expect(edited.interval(endingAt: 1, clock: clock) == 29)
            let hidden = try await apply(.disable, edited)
            #expect(!hidden.enabled && hidden.starts.isEmpty)
            let reopened = try await apply(.enable, hidden)
            #expect(reopened.starts == edited.starts)
            await #expect(throws: StorageError.concurrentChange) { try await apply(.clear, edited) }
            let remaining = try await apply(.remove("2026-02-10"), reopened)
            #expect(remaining.starts == ["2026-03-11"])
            #expect(try await apply(.clear, remaining).starts.isEmpty)
            #expect(try await source.data(in: "review", for: "cycle.starts.v1") == nil)
            #expect(try await c.store.editRevision(source: source.id) == before)
            #expect(try await c.store.days(from: key, through: key, source: source.id).first?.recovery == 92)
        }
    }

    @Test func sourceAndRestoreDoNotInheritConsent() async throws {
        try await cycleFixture { c in
            let s = c.client
            let prior = try await s.applyCycleChange(.enable, reviewing: s.cycleLog(), clock: c.clock)
            let logged = try await s.applyCycleChange(.add("2025-05-15"), reviewing: prior, clock: c.clock)
            let archive = c.root.appending(path: "copy")
            try await c.store.backup(to: archive)
            let files = try await HealthStore.restoreBackup(from: archive, to: c.root.appending(path: "restored"))
            let db = try HealthStore(url: files.database)
            let restored = try #require(try await SourceSession.current(in: db))
            let off = try await restored.cycleLog()
            #expect(!off.enabled && off.starts.isEmpty)
            #expect(try await restored.applyCycleChange(.enable, reviewing: off, clock: c.clock).starts == logged.starts)
            await db.close()
            let other = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4", peripheralID: UUID()), in: c.store)
            let second = try await other.applyCycleChange(.enable, reviewing: other.cycleLog(), clock: c.clock)
            #expect(second.starts.isEmpty)
            await #expect(throws: StorageError.staleSource) { try await other.applyCycleChange(.clear, reviewing: logged, clock: c.clock) }
            await #expect(throws: StorageError.staleSource) { try await s.cycleLog() }
            let foreign = try await SourceSession.activate(Source(id: "unpaired", model: "WHOOP 5"), in: c.store)
            #expect(!foreign.supportsCycleLog)
            await #expect(throws: StorageError.protectedRecord) { try await foreign.cycleLog() }
        }
    }
}

#if os(macOS)
@Test(arguments: [false, true])
func legacyCycleDatesRequireAnUnambiguousOwnerAndStayDeleted(ambiguous: Bool) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "v62.sqlite")
    let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../NOOPStorage/Tests/NOOPStorageTests/Schema/v62.sql").standardizedFileURL
    var sql = try String(contentsOf: schema, encoding: .utf8) + """
        INSERT INTO todayHealthSnapshotDatabase VALUES ('420DCB00-FFDC-4611-BD50-EDA180094601');
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
          VALUES ('strap','WHOOP','4.0','historyBLE','hr','active',0,0);
        INSERT INTO metricSeries VALUES ('noop-cycle','2025-01-01','period_start',1),
           ('noop-cycle','2025-01-02','other',1), ('noop-cycle','2025-01-03','period_start',0),
           ('strap','2025-01-04','period_start',1);
        """
    if ambiguous {
        sql += """
            INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
              VALUES ('other','WHOOP','5','liveBLE','hr','paired',1,1);
            """
    }
    var db: OpaquePointer?
    try #require(sqlite3_open(original.path, &db) == SQLITE_OK)
    let result = sqlite3_exec(db, sql, nil, nil, nil)
    sqlite3_close(db)
    try #require(result == SQLITE_OK)
    let before = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let s = try #require(try await SourceSession.current(in: store))
    let clock = DayClock(.gmt)
    let off = try await s.cycleLog()
    #expect(off.starts.isEmpty && !off.hasEarlierCopy)
    let shown = try await s.applyCycleChange(.enable, reviewing: off, clock: clock)
    #expect(shown.starts == (ambiguous ? [] : ["2025-01-01"]))
    #expect(shown.hasEarlierCopy == !ambiguous)
    _ = try await s.applyCycleChange(.clear, reviewing: shown, clock: clock)
    #expect(try await s.cycleLog().starts.isEmpty)
    await store.close()
    #expect(try Data(contentsOf: original) == before)
}
#endif
