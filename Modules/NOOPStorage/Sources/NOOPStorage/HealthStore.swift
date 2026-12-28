import Darwin
import Foundation
import SQLite3

/// One owner per sidecar. All writes are synchronous SQLite transactions on this actor.
/// Capture a token when starting work, not when delayed work finishes.
public actor HealthStore {
    public nonisolated let legacyUpgrade: LegacyUpgradeReport?
    public nonisolated let isIsolated: Bool
    /// A selected archive is a new library even if its profiles came from this phone.
    /// Stable across relaunch and profile changes, unique for each restore.
    public nonisolated var restoredLibraryID: String? { restoredLibrary ? storeID : nil }
    let db: Database
    let file: URL
    let legacy: URL?
    let restoredLibrary: Bool
    let storeID: String
    var automaticSave: Task<BackupEvidence, Error>?
    var historicalMinutes: PulseCache?
    var pulseStatements: (scan: Rows?, put: Rows?) = (nil, nil)
    var projection: ProjectionCache?
    private let legacyVersion: String?
    static let appID = 0x4E4F4F33

    public init(url: URL, legacyURL: URL? = nil, expectedStoreID: String? = nil) throws {
        try self.init(url: url, legacyURL: legacyURL, expectedStoreID: expectedStoreID, restoredLibrary: false)
    }

    init(url: URL, legacyURL: URL?, expectedStoreID: String?, restoredLibrary: Bool,
         preflight: Preflight? = nil) throws {
        self.restoredLibrary = restoredLibrary
        let url = url.standardizedFileURL
        guard url.isFileURL, url.resolvingSymlinksInPath() != legacyURL?.resolvingSymlinksInPath() else {
            throw StorageError.invalid("separate sidecar required")
        }
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
        if directory.lastPathComponent == "NOOP3" {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                 ofItemAtPath: directory.path)
        }
        #endif
        let db = try Database(url)
        let app = try db.scalar("PRAGMA application_id")
        let version = try db.scalar("PRAGMA user_version")
        let fresh = app == "0" && version == "0"
        if fresh {
            guard expectedStoreID == nil, try db.scalar("SELECT 1 FROM sqlite_schema LIMIT 1") == nil else {
                throw StorageError.invalidDatabase
            }
        } else {
            try Self.validateSidecar(db, expected: expectedStoreID)
        }

        guard try db.scalar("PRAGMA journal_mode=WAL") == "wal" else { throw StorageError.invalidDatabase }
        try db.exec("PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA cache_size=-4096;")
        let legacyID = try legacyURL.map { try Self.attach($0, to: db) }
        let legacyVersion = try legacyURL == nil ? nil : db.scalar("PRAGMA legacy.data_version")
        let upgrade = try legacyURL == nil ? nil : Self.reviewLegacy(db)
        // An external replacement after the clone was reviewed must never bind
        // a different library or device to this first migration.
        if let preflight {
            guard preflight.databaseID == legacyID, preflight.report == upgrade else {
                throw StorageError.concurrentChange
            }
        }
        if fresh {
            try db.transaction {
                if let legacyVersion, try db.scalar("PRAGMA legacy.data_version") != legacyVersion {
                    throw StorageError.legacyMismatch
                }
                try db.exec(Self.schema)
                try db.exec("PRAGMA application_id=\(Self.appID); PRAGMA user_version=1")
                try db.run("INSERT INTO state(id,storeID,generation,legacyID) VALUES(1,?,0,?)",
                           [.text(UUID().uuidString), .optional(legacyID)])
                if let upgrade {
                    try db.exec(Self.registrySchema)
                    try db.run("INSERT INTO legacyRegistry VALUES(1,?)", [.blob(upgrade.registry)])
                }
            }
        }
        guard let id = try db.scalar("SELECT storeID FROM state WHERE id=1"), UUID(uuidString: id) != nil,
              try db.scalar("SELECT legacyID FROM state WHERE id=1") == legacyID else {
            throw StorageError.legacyMismatch
        }
        if let upgrade {
            if !fresh, try db.scalar("SELECT 1 FROM main.sqlite_schema WHERE name='legacyRegistry'") == nil {
                try db.exec(Self.registrySchema)
            }
            if !fresh, try db.bytes("SELECT digest FROM legacyRegistry") == nil {
                try db.run("INSERT OR IGNORE INTO legacyRegistry VALUES(1,?)", [.blob(upgrade.registry)])
            }
            guard try db.bytes("SELECT digest FROM legacyRegistry") == upgrade.registry else {
                throw LegacyUpgradeIssue(.changedRegistry)
            }
            try Self.migrateSources(db, expectedVersion: legacyVersion)
            guard try db.scalar("PRAGMA legacy.data_version") == legacyVersion else { throw StorageError.legacyMismatch }
        }
        self.legacyUpgrade = upgrade
        #if os(iOS)
        for suffix in ["", "-wal", "-shm"] where FileManager.default.fileExists(atPath: url.path + suffix) {
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                                 ofItemAtPath: url.path + suffix)
        }
        #endif
        self.db = db
        self.file = url
        self.isIsolated = Self.isolatedPath(url)
        self.legacy = legacyURL
        self.storeID = id
        self.legacyVersion = legacyVersion
    }

    public func close() {
        automaticSave?.cancel()
        projection = nil
        historicalMinutes = nil
        pulseStatements = (nil, nil)
        db.close()
    }

    func checkReference() throws {
        if let legacyVersion {
            var moved: Int32 = 0
            let result = sqlite3_file_control(try db.raw(), "legacy", SQLITE_FCNTL_HAS_MOVED, &moved)
            guard (result == SQLITE_OK || result == SQLITE_NOTFOUND), moved == 0,
                  try db.scalar("PRAGMA legacy.data_version") == legacyVersion else { throw StorageError.legacyMismatch }
        }
    }

    public func currentToken() throws -> SourceToken? {
        try checkReference()
        let row = try db.rows("SELECT active,generation FROM state WHERE id=1")
        guard try row.next() else { throw StorageError.invalidDatabase }
        guard let active = row.string(0) else { return nil }
        return SourceToken(id: active, generation: row.int(1), storeID: storeID)
    }

    public func activeSource() throws -> Source? {
        try checkReference()
        let row = try db.rows("SELECT body FROM source WHERE id=(SELECT active FROM state)")
        return try row.next() ? row.decoded(0) : nil
    }

    public func sources() throws -> [Source] {
        try checkReference()
        let rows = try db.rows("SELECT body FROM source ORDER BY id")
        var sources: [Source] = []
        while try rows.next() { sources.append(try rows.decoded(0)) }
        return sources
    }

    public func activate(_ source: Source) throws -> SourceToken {
        try key(source.id)
        guard !source.archived else { throw StorageError.archivedSource }
        guard source.brand.uppercased() == "WHOOP", ["liveBLE", "historyBLE"].contains(source.kind)
        else { throw StorageError.invalid("expected a WHOOP") }
        projection = nil
        pulseStatements = (nil, nil)
        return try db.transaction {
            try checkReference()
            let row = try db.rows("SELECT body FROM source WHERE id=?", [.text(source.id)])
            if try row.next() {
                let old: Source = try row.decoded(0)
                guard !old.archived else { throw StorageError.archivedSource }
                guard old.brand.uppercased() == source.brand.uppercased(),
                      old.kind == source.kind,
                      old.peripheralID == nil || source.peripheralID == old.peripheralID else {
                    throw StorageError.invalid("source identity")
                }
            }
            if let peripheral = source.peripheralID {
                for existing in try sources() where existing.id != source.id && existing.peripheralID == peripheral {
                    throw StorageError.invalid("duplicate peripheral")
                }
            }
            try db.run("INSERT INTO source(id,body) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET body=excluded.body",
                       [.text(source.id), .blob(try encoded(source))])
            try db.run("UPDATE state SET active=?,generation=generation+1", [.text(source.id)])
            guard let token = try currentToken() else { throw StorageError.invalidDatabase }
            return token
        }
    }

    public func deactivate(_ token: SourceToken) throws {
        projection = nil
        pulseStatements = (nil, nil)
        try write(token) { try db.run("UPDATE state SET active=NULL,generation=generation+1") }
    }

    func write<T>(_ token: SourceToken, _ action: () throws -> T) throws -> T {
        do {
            return try db.transaction {
                guard try currentToken() == token else { throw StorageError.staleSource }
                return try action()
            }
        } catch StorageError.sqlite(let code) {
            // BEGIN can fail before currentToken when an attached file has been moved.
            try checkReference()
            throw StorageError.sqlite(code)
        }
    }

    /// Only user-facing edits and completed sessions advance this fence. Continuous live
    /// samples carry their own receipt sequence and cannot starve a running analysis pass.
    public func editRevision(source: String) throws -> Int64 {
        guard let n = try db.scalar("SELECT revision FROM source WHERE id=?", [.text(source)]),
              let revision = Int64(n) else { throw StorageError.staleSource }
        return revision
    }

    func bump(_ token: SourceToken) throws {
        try db.run("UPDATE source SET revision=revision+1 WHERE id=?", [.text(token.id)])
    }

    /// Deliberately refuses to claim a per-device erasure while a shared, read-only v62 archive still exists.
    public func deleteSource(_ token: SourceToken) throws {
        pulseStatements = (nil, nil)
        try write(token) {
            if legacy != nil, try db.scalar("SELECT 1 FROM legacy.pairedDevice WHERE id=?", [.text(token.id)]) != nil {
                throw StorageError.protectedRecord
            }
            try db.run("UPDATE state SET active=NULL,generation=generation+1")
            try db.run("DELETE FROM source WHERE id=?", [.text(token.id)])
        }
        projection = nil
        historicalMinutes = nil
        try db.exec("PRAGMA wal_checkpoint(TRUNCATE)")
    }

    /// Apple SQLite may return CANTOPEN for a fully checkpointed WAL database with no
    /// sidecars when its read-only descriptor cannot create the empty log. Supply only
    /// that missing, zero-length log. SQLite still reads any real WAL and manages all
    /// locking and SHM recovery. An existing log is never opened for writing or removed.
    private static func prepareDetachedWAL(_ url: URL) throws {
        let wal = url.path + "-wal"
        if FileManager.default.fileExists(atPath: wal) { return }
        guard let reader = try? FileHandle(forReadingFrom: url) else { throw StorageError.sqlite(SQLITE_CANTOPEN) }
        defer { try? reader.close() }
        guard let header = try reader.read(upToCount: 100), header.count == 100,
              header.starts(with: "SQLite format 3\0".utf8), header[18] == 2, header[19] == 2 else { return }
        guard !FileManager.default.fileExists(atPath: url.path + "-journal") else {
            throw StorageError.legacyMismatch
        }
        let fd = Darwin.open(wal, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, mode_t(0o600))
        if fd < 0 {
            guard errno == EEXIST else { throw StorageError.sqlite(SQLITE_CANTOPEN) }
        } else {
            guard Darwin.close(fd) == 0 else { throw StorageError.sqlite(SQLITE_IOERR) }
        }
    }

    static func attach(_ url: URL, to db: Database, prepareLog: Bool = true) throws -> String {
        guard url.isFileURL, url.query == nil, url.fragment == nil else { throw StorageError.legacyMismatch }
        if prepareLog { try prepareDetachedWAL(url.standardizedFileURL) }
        try db.run("ATTACH DATABASE ? AS legacy", [.text(url.standardizedFileURL.absoluteString + "?mode=ro")])
        guard sqlite3_db_readonly(try db.raw(), "legacy") == 1,
              try db.scalar("SELECT count(*) FROM legacy.grdb_migrations WHERE identifier='v62-native-journal-day-note'") == "1",
              try db.scalar("SELECT 1 FROM legacy.grdb_migrations WHERE CAST(substr(identifier,2) AS INTEGER)>62 AND substr(identifier,1,1)='v' LIMIT 1") == nil,
              try db.scalar("SELECT count(*) FROM legacy.todayHealthSnapshotDatabase") == "1",
              let id = try db.scalar("SELECT id FROM legacy.todayHealthSnapshotDatabase"), UUID(uuidString: id) != nil
        else { throw StorageError.legacyMismatch }
        try validateLegacyTables(db)
        return id
    }

    /// History stays in its original B-trees. Only the small source registry needs materialization.
    /// Each page and its continuation commit together, including the last active-source assignment.
    static func migrateSources(_ db: Database, pageSize: Int = 64, expectedVersion: String? = nil, afterPage: () throws -> Void = {}) throws {
        guard pageSize > 0 else { throw StorageError.invalid("page size") }
        while try db.scalar("SELECT imported FROM state") == "0" {
            try Task.checkCancellation()
            try db.transaction {
                guard try db.scalar("SELECT imported FROM state") == "0" else { return }
                if let expectedVersion, try db.scalar("PRAGMA legacy.data_version") != expectedVersion {
                    throw StorageError.legacyMismatch
                }
                let cursor = try db.scalar("SELECT lastID FROM state") ?? ""
                let row = try db.rows("""
                    SELECT id,model,nickname,peripheralId,brand,sourceKind,status
                    FROM legacy.pairedDevice WHERE id>? ORDER BY id LIMIT ?
                    """, [.text(cursor), .integer(Int64(pageSize))])
                var next = cursor
                var count = 0
                while try row.next() {
                    count += 1
                    guard let id = row.string(0), let model = row.string(1), let brand = row.string(4),
                          let kind = row.string(5), let status = row.string(6),
                          ["active","paired","archived"].contains(status) else { throw StorageError.legacyMismatch }
                    try key(id)
                    let peripheral = row.string(3).flatMap(UUID.init(uuidString:))
                    guard peripheral != nil || row.empty(3) else { throw StorageError.legacyMismatch }
                    let source = Source(id: id, model: model, nickname: row.string(2), peripheralID: peripheral,
                                        brand: brand, kind: kind, archived: status == "archived")
                    try db.run("INSERT INTO source(id,body) VALUES(?,?)", [.text(id), .blob(try encoded(source))])
                    next = id
                }
                if count < pageSize {
                    guard try db.scalar("SELECT count(*) FROM legacy.pairedDevice") == db.scalar("SELECT count(*) FROM source"),
                          try db.scalar("SELECT 1 FROM legacy.pairedDevice WHERE status='active' LIMIT 1 OFFSET 1") == nil
                    else { throw StorageError.legacyMismatch }
                    try db.run("""
                        UPDATE state SET imported=1,generation=1,active=(
                            SELECT id FROM legacy.pairedDevice WHERE status='active'
                            AND upper(brand)='WHOOP' AND sourceKind IN ('liveBLE','historyBLE')
                        )
                        """)
                } else {
                    try db.run("UPDATE state SET lastID=?", [.text(next)])
                }
            }
            try afterPage()
        }
    }

    static let schema = """
        CREATE TABLE source(id TEXT PRIMARY KEY, body BLOB NOT NULL, revision INTEGER NOT NULL DEFAULT 0) WITHOUT ROWID;
        CREATE TABLE state(
          id INTEGER PRIMARY KEY CHECK(id=1),storeID TEXT NOT NULL,active TEXT REFERENCES source(id),
          generation INTEGER NOT NULL,legacyID TEXT,lastID TEXT,imported INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE sample(
          source TEXT REFERENCES source ON DELETE CASCADE, kind INTEGER, ts REAL, ordinal INTEGER, transport TEXT,
          value REAL NOT NULL, second REAL, third REAL, suspect INTEGER, payload BLOB, beatValue REAL,
          PRIMARY KEY(source,kind,ts,ordinal,transport,beatValue)
        ) WITHOUT ROWID;
        CREATE TABLE pulseMinute(
          source TEXT REFERENCES source ON DELETE CASCADE, ts INTEGER, lo REAL, hi REAL, total REAL, n INTEGER,
          PRIMARY KEY(source,ts)
        ) WITHOUT ROWID;
        CREATE TABLE event(
          source TEXT REFERENCES source ON DELETE CASCADE, ts REAL, kind TEXT, body BLOB NOT NULL,
          PRIMARY KEY(source,ts,kind)
        ) WITHOUT ROWID;
        CREATE TABLE receipt(
          seq INTEGER PRIMARY KEY AUTOINCREMENT, source TEXT NOT NULL REFERENCES source ON DELETE CASCADE,
          id TEXT NOT NULL, digest BLOB NOT NULL, cursor BLOB, raw BLOB, firstTs REAL, lastTs REAL, scanned INTEGER NOT NULL DEFAULT 0,
          UNIQUE(source,id)
        );
        CREATE INDEX cursorIndex ON receipt(source,seq) WHERE cursor IS NOT NULL;
        CREATE INDEX unscanned ON receipt(source,seq,firstTs,lastTs) WHERE scanned=0;
        CREATE TABLE day(
          source TEXT REFERENCES source ON DELETE CASCADE, day TEXT, body BLOB NOT NULL, sealed INTEGER NOT NULL,
          PRIMARY KEY(source,day)
        ) WITHOUT ROWID;
        CREATE TABLE sleep(
          source TEXT REFERENCES source ON DELETE CASCADE, start REAL, end REAL, effective REAL, edited INTEGER, body BLOB,
          PRIMARY KEY(source,start)
        ) WITHOUT ROWID;
        CREATE INDEX sleepEnd ON sleep(source,end,effective);
        CREATE TABLE workout(
          source TEXT REFERENCES source ON DELETE CASCADE, id TEXT, start REAL, end REAL, body BLOB,
          PRIMARY KEY(source,id)
        ) WITHOUT ROWID;
        CREATE INDEX workoutStart ON workout(source,start);
        CREATE TABLE attachment(
          source TEXT, id TEXT, data BLOB NOT NULL, PRIMARY KEY(source,id),
          FOREIGN KEY(source,id) REFERENCES workout(source,id) ON DELETE CASCADE
        ) WITHOUT ROWID;
        CREATE TABLE journal(
          source TEXT REFERENCES source ON DELETE CASCADE, day TEXT, body BLOB NOT NULL,
          PRIMARY KEY(source,day)
        ) WITHOUT ROWID;
        CREATE TABLE blob(
          source TEXT REFERENCES source ON DELETE CASCADE, namespace TEXT, id TEXT, body BLOB NOT NULL,
          PRIMARY KEY(source,namespace,id)
        ) WITHOUT ROWID;
        """
}
