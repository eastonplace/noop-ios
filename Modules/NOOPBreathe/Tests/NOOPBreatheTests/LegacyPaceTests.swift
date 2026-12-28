import Foundation
import NOOPPipeline
import NOOPStorage
import SQLite3
import Testing
@testable import NOOPBreathe

@MainActor
struct LegacyPaceTests {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let suite = UUID().uuidString
    let now = Date(timeIntervalSince1970: 1_799_000_000)
    let pace = "biofeedback.resonanceBpm", date = "biofeedback.resonanceLockedAt"
    let defaults: UserDefaults

    init() {
        defaults = UserDefaults(suiteName: suite)!
        defaults.set(5.5, forKey: pace)
        defaults.set(now.timeIntervalSince1970 - 86400, forKey: date)
    }

    private func clean() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }

    /// Exercise the actual selection, migration and source token checks using
    /// the empty v62 schema shipped in NOOPStorage's offline test suite.
    private func original() throws -> HealthStore {
        let dir = root.appending(path: "OpenWhoop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let modules = (0..<4).reduce(URL(fileURLWithPath: #filePath)) { url, _ in url.deletingLastPathComponent() }
        let schema = modules.appending(path: "NOOPStorage/Tests/NOOPStorageTests/Schema/v62.sql")
        let sql = try String(contentsOf: schema, encoding: .utf8) + """

        INSERT INTO todayHealthSnapshotDatabase VALUES('\(UUID().uuidString)');
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt,peripheralId)
        VALUES('first','WHOOP','4.0','liveBLE','hr,hrv','active',0,0,'\(UUID().uuidString)');
        """
        var db: OpaquePointer?
        try #require(sqlite3_open(dir.appending(path: "whoop.sqlite").path, &db) == SQLITE_OK)
        let result = sqlite3_exec(db, sql, nil, nil, nil)
        sqlite3_close(db)
        try #require(result == SQLITE_OK)
        return try HealthStore.openSelected(under: root)
    }

    @Test func rejectsInvalidEvidence() {
        defer { clean() }
        for stamp in [-1, 0, 1, now.timeIntervalSince1970 + 1, .infinity, .nan] {
            defaults.set(stamp, forKey: date)
            #expect(LegacyPaceChoice.read(defaults, now: now) == nil)
        }
        defaults.removeObject(forKey: date)
        #expect(LegacyPaceChoice.read(defaults, now: now) == nil)
        defaults.set(now.timeIntervalSince1970, forKey: date)
        for bpm in [4, 5.4, 8, Double.nan] {
            defaults.set(bpm, forKey: pace)
            #expect(LegacyPaceChoice.read(defaults, now: now) == nil)
        }
    }

    @Test(arguments: [true, false])
    func explicitChoiceCreatesNoSessionAndNewCalibrationWins(use: Bool) async throws {
        defer { clean() }
        let store = try original()
        let owner = try #require(try await SourceSession.current(in: store))
        let ledger = BreathLedger(session: owner)
        let value = try #require(try await ledger.priorPace(defaults: defaults, now: now))
        #expect(value.pace == 5.5 && value.date == now.addingTimeInterval(-86400))
        #expect(try await ledger.pace() == nil)
        try await ledger.review(value, use: use, defaults: defaults, now: now)
        #expect(try await ledger.priorPace(defaults: defaults, now: now) == nil)
        #expect(try await ledger.pace() == (use ? value : nil))
        #expect(try await ledger.read().isEmpty)
        #expect(defaults.double(forKey: pace) == 5.5)
        let next = Calibration(pace: 6, date: now)
        try await owner.save(next, in: "breathe", for: "z.pace")
        #expect(try await ledger.pace() == next)
        let other = try await SourceSession.activate(.init(id: "second", model: "WHOOP 4", peripheralID: UUID()), in: store)
        #expect(try await BreathLedger(session: other).pace() == nil)
        await store.close()
    }

    @Test func newCalibrationDuringReviewTakesPrecedence() async throws {
        defer { clean() }
        let store = try original()
        let owner = try #require(try await SourceSession.current(in: store))
        let ledger = BreathLedger(session: owner)
        let value = try #require(try await ledger.priorPace(defaults: defaults, now: now))
        let measured = Calibration(pace: 6, date: now)
        try await owner.save(measured, in: "breathe", for: "z.pace")
        await #expect(throws: StorageError.staleSource) { @MainActor in
            try await ledger.review(value, use: true, defaults: defaults, now: now)
        }
        #expect(try await ledger.pace() == measured)
        #expect(try await owner.data(in: "breathe", for: LegacyPaceChoice.key) == nil)
        await store.close()
    }

    @Test func changedEvidenceSwitchedSourceAndIsolatedStoreCannotAdopt() async throws {
        defer { clean() }
        let store = try original()
        let owner = try #require(try await SourceSession.current(in: store))
        let ledger = BreathLedger(session: owner)
        let value = try #require(try await ledger.priorPace(defaults: defaults, now: now))
        defaults.set(6.5, forKey: pace)
        await #expect(throws: StorageError.staleSource) { @MainActor in
            try await ledger.review(value, use: true, defaults: defaults, now: now)
        }
        defaults.set(5.5, forKey: pace)
        let other = try await SourceSession.activate(.init(id: "second", model: "WHOOP 4", peripheralID: UUID()), in: store)
        #expect(try await BreathLedger(session: other).priorPace(defaults: defaults, now: now) == nil)
        await #expect(throws: StorageError.staleSource) { @MainActor in
            try await ledger.review(value, use: true, defaults: defaults, now: now)
        }
        let returned = try await SourceSession.activate(owner.source, in: store)
        #expect(try await BreathLedger(session: returned).priorPace(defaults: defaults, now: now) == nil)
        await store.close()
        let isolated = try HealthStore(url: root.appending(path: "NOOP3-Isolated/NOOP3/noop.sqlite"))
        #expect(isolated.isIsolated)
        let fresh = try await SourceSession.activate(owner.source, in: isolated)
        #expect(try await BreathLedger(session: fresh).priorPace(defaults: defaults, now: now) == nil)
        await isolated.close()
    }
}
