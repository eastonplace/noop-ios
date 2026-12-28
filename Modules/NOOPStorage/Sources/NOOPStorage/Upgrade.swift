import CryptoKit
import Darwin
import Foundation

/// Public diagnostics contain no strap identifiers, device names, readings or cleanup payloads.
public struct LegacyUpgradeIssue: LocalizedError, Equatable, Sendable {
    public enum Reason: Sendable {
        case unfinishedDeletion, healthAuthorization, healthCleanup, quarantined
        case inconsistentTransition, ambiguousPairing, changedRegistry
    }
    public enum Category: String, Sendable, Hashable, CaseIterable {
        case vitals, sleep, workouts, heartRate
    }
    public let reason: Reason
    public let categories: Set<Category>
    /// Earliest recorded eligibility in the previous app. No automatic retry is scheduled in 3.0.
    public let retryAt: Date?

    init(_ reason: Reason, categories: Set<Category> = [], retryAt: Date? = nil) {
        self.reason = reason
        self.categories = categories
        self.retryAt = retryAt
    }

    /// Only unfinished privacy work qualifies. Identity and schema failures stay blocked.
    public var canStartIsolated: Bool {
        switch reason {
        case .unfinishedDeletion, .healthAuthorization, .healthCleanup, .quarantined: true
        case .inconsistentTransition, .ambiguousPairing, .changedRegistry: false
        }
    }

    /// Local diagnostic only. Never include identifiers, sample values, or an
    /// implied retry time because this app cannot run the previous cleanup.
    public var pendingHealthWork: String? {
        let names = Category.allCases.filter(categories.contains).map { item in
            switch item {
            case .vitals: "vitals"
            case .sleep: "sleep"
            case .workouts: "workouts"
            case .heartRate: "heart rate"
            }
        }
        guard !names.isEmpty else { return nil }
        return "Apple Health cleanup is pending for " + names.formatted(.list(type: .and)) +
            ". Checking again only reads the cleanup status."
    }

    public var title: String {
        switch reason {
        case .unfinishedDeletion: "A deletion was interrupted"
        case .healthAuthorization: "Apple Health access needs review"
        case .healthCleanup: "Apple Health cleanup is unfinished"
        case .quarantined: "Apple Health cleanup paused after repeated attempts"
        case .inconsistentTransition: "Your last device change needs review"
        case .ambiguousPairing: "Two profiles identify the same strap"
        case .changedRegistry: "Your previous device list changed after migration"
        }
    }

    public var guidance: String {
        let step = switch reason {
        case .unfinishedDeletion:
            "If 2.0.4 is still available, reopen it and review the deletion before upgrading."
        case .healthAuthorization:
            "Review NOOP’s Apple Health permissions. If 2.0.4 is still available, reopen it to finish cleanup."
        case .healthCleanup, .quarantined:
            "If 2.0.4 is still available, open it with your iPhone unlocked and no workout running to resume cleanup."
        case .inconsistentTransition, .ambiguousPairing, .changedRegistry:
            "NOOP can’t safely choose a device history. Keep both libraries intact."
        }
        return step + " If this persists, request migration help. Don’t delete or reinstall NOOP."
    }

    public var errorDescription: String? { title }
    public var recoverySuggestion: String? { guidance }
}

public struct LegacyUpgradeReport: Equatable, Sendable {
    public enum Resolution: Sendable { case unchanged, keptPrevious, usedCommitted }
    public enum ActiveWHOOP: Sendable { case none, unbound, remembered }
    public let resolution: Resolution
    public let pairing: ActiveWHOOP
    let transitionID: UUID?
    let registry: Data
}

extension HealthStore {
    /// Standalone preflight never creates a WAL or shared memory file beside the original.
    /// Copy-on-write clones allow SQLite to reconstruct a live WAL index in a private directory.
    /// Do not fall back to ignoring the WAL or copying the entire database on unsupported volumes.
    public static func inspectLegacy(at url: URL) throws -> LegacyUpgradeReport {
        try preflightLegacy(at: url).report
    }

    struct Preflight {
        let databaseID: String
        let report: LegacyUpgradeReport
    }

    static func preflightLegacy(at url: URL) throws -> Preflight {
        try withLegacySnapshot(at: url) { db, identity in
            try Preflight(databaseID: identity, report: reviewLegacy(db))
        }
    }

    static func withLegacySnapshot<T>(at url: URL, _ inspect: (Database, String) throws -> T) throws -> T {
        guard url.isFileURL, url.query == nil, url.fragment == nil else { throw StorageError.legacyMismatch }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let snapshot = folder.appending(path: "whoop.sqlite")
        func metadata(_ path: String) throws -> [UInt64]? {
            var info = stat()
            guard lstat(path, &info) == 0 else {
                if errno == ENOENT { return nil }
                throw StorageError.legacyMismatch
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw StorageError.legacyMismatch }
            return [info.st_ino, UInt64(info.st_size), UInt64(bitPattern: Int64(info.st_ctimespec.tv_sec)),
                    UInt64(info.st_ctimespec.tv_nsec)]
        }
        let suffixes = ["", "-wal", "-journal"]
        let before = try suffixes.map { try metadata(url.path + $0) }
        guard before[0] != nil, before[2] == nil else { throw StorageError.legacyMismatch }
        for (suffix, stamp) in zip(suffixes, before) where stamp != nil {
            guard clonefile(url.path + suffix, snapshot.path + suffix, UInt32(CLONE_NOFOLLOW)) == 0 else {
                throw StorageError.legacyMismatch
            }
        }
        guard try suffixes.map({ try metadata(url.path + $0) }) == before else { throw StorageError.concurrentChange }
        let db = try Database()
        defer { db.close() }
        return try inspect(db, attach(snapshot, to: db))
    }

    static func reviewLegacy(_ db: Database) throws -> LegacyUpgradeReport {
        let rows = try db.rows("""
            SELECT id,brand,sourceKind,status,peripheralId,historyLineage,historyCursorEpoch
            FROM legacy.pairedDevice ORDER BY id
            """)
        var active: String?
        var pairing = LegacyUpgradeReport.ActiveWHOOP.none
        var ids = Set<UUID>()
        var signature = SHA256()
        while try rows.next() {
            guard let id = rows.string(0), let status = rows.string(3),
                  ["active", "paired", "archived"].contains(status) else { throw StorageError.legacyMismatch }
            try key(id)
            if let value = rows.string(4) {
                guard let uuid = UUID(uuidString: value) else { throw StorageError.legacyMismatch }
                guard ids.insert(uuid).inserted else { throw LegacyUpgradeIssue(.ambiguousPairing) }
            }
            if status == "active" {
                guard active == nil else { throw StorageError.legacyMismatch }
                active = id
                if rows.string(1)?.uppercased() == "WHOOP", ["liveBLE","historyBLE"].contains(rows.string(2)) {
                    pairing = rows.empty(4) ? .unbound : .remembered
                }
            }
            signature.update(data: try encoded((0...6).map { rows.string(Int32($0)) }))
        }
        let (resolution, id) = try reviewTransition(db, active: active)
        try reviewPrivacy(db)
        return LegacyUpgradeReport(resolution: resolution, pairing: pairing, transitionID: id,
                                  registry: Data(signature.finalize()))
    }

    /// A completed transition can still have independent deferred Apple Health cleanup.
    /// Never consume the old work, assume authorization, or restart external publication.
    private static func reviewPrivacy(_ db: Database) throws {
        let invalid = LegacyUpgradeIssue(.inconsistentTransition)
        let unfinished = try db.scalar("""
            SELECT 1 FROM legacy.sourceTransitionJournal WHERE mutationKind='deleteData'
            AND stage IN ('planned','prepared') LIMIT 1
            """) != nil
        guard try db.scalar("""
            SELECT 1 FROM legacy.sourcePrivacyCleanupWork w
            LEFT JOIN legacy.sourceTransitionJournal j USING(transitionId)
            WHERE j.mutationKind IS NOT 'deleteData' OR w.sourceDeviceId IS NOT j.sourceDeviceId
            OR w.cleanupWorkId IS NOT j.cleanupWorkId OR j.stage IN ('aborted','planned','prepared')
            OR w.category NOT IN ('vitals','sleep','workouts','heartRate') LIMIT 1
            """) == nil,
            try db.scalar("""
            SELECT 1 FROM legacy.sourceTransitionJournal j
            WHERE j.mutationKind='deleteData' AND j.version>=2 AND j.stage NOT IN ('aborted','planned','prepared') AND
              (SELECT count(*) FROM legacy.sourcePrivacyCleanupWork w WHERE j.transitionId=w.transitionId) != 4 LIMIT 1
            """) == nil else { throw invalid }
        // Completed transitions retain their durable commit. Verify its historical scope,
        // independent of any later legal re-pair or deletion that changed today's registry.
        let completed = try db.rows("""
            SELECT sourceDeviceId,CASE WHEN length(commitJSON)<=8192 THEN commitJSON END
            FROM legacy.sourceTransitionJournal
            WHERE mutationKind='deleteData' AND version>=2 AND stage='complete'
            """)
        while try completed.next() {
            guard let old = try? completed.decoded(1, as: Commit.self),
                  old.deviceId == completed.string(0), old.previousScope.deviceId == old.deviceId,
                  old.nextScope.deviceId == old.deviceId,
                  old.nextScope.cursorEpoch > 0, old.nextScope.cursorEpoch - 1 == old.previousScope.cursorEpoch,
                  !old.nextScope.lineage.isEmpty, old.nextScope.lineage != old.previousScope.lineage
            else { throw invalid }
        }
        let rows = try db.rows("""
            SELECT category,state,authorizationBlockedAt IS NOT NULL,
                min(CASE state WHEN 'running' THEN leaseExpiresAt WHEN 'quarantined'
                    THEN lastRearmedAt+86400 ELSE nextAttemptAt END)
            FROM legacy.sourcePrivacyCleanupWork WHERE state!='complete' GROUP BY 1,2,3
            """)
        var categories = Set<LegacyUpgradeIssue.Category>()
        var auth = false, quarantined = false
        var retry: Double?
        while try rows.next() {
            guard let name = rows.string(0), let category = LegacyUpgradeIssue.Category(rawValue: name),
                  let state = rows.string(1), ["pending","running","retryable","quarantined"].contains(state)
            else { throw invalid }
            categories.insert(category)
            auth = auth || rows.int(2) != 0
            quarantined = quarantined || state == "quarantined"
            if let value = rows.number(3) { retry = min(retry ?? value, value) }
        }
        if unfinished { throw LegacyUpgradeIssue(.unfinishedDeletion) }
        if !categories.isEmpty {
            throw LegacyUpgradeIssue(auth ? .healthAuthorization : quarantined ? .quarantined : .healthCleanup,
                                     categories: categories, retryAt: retry.map(Date.init(timeIntervalSince1970:)))
        }
    }

    private struct Commit: Decodable {
        struct Scope: Decodable, Equatable {
            let deviceId, lineage, trimScope: String
            let cursorEpoch: Int64
        }
        let deviceId: String
        let activeDeviceId: String?
        let previousScope, nextScope: Scope
    }

    /// Match v2's durable boundary. No old workers, sink defaults, or BLE actions are replayed.
    private static func reviewTransition(_ db: Database, active: String?) throws -> (LegacyUpgradeReport.Resolution, UUID?) {
        let row = try db.rows("""
            SELECT transitionId,version,mutationKind,sourceDeviceId,targetDeviceId,previousActiveDeviceId,
                stage,cleanupWorkId,historicalEpoch,externalEpoch,sinkEpoch,
                CASE WHEN length(commitJSON)>8192 THEN X'00' ELSE commitJSON END
            FROM legacy.sourceTransitionJournal WHERE stage NOT IN ('complete','aborted') LIMIT 2
            """)
        guard try row.next() else { return (.unchanged, nil) }
        let invalid = LegacyUpgradeIssue(.inconsistentTransition)
        guard let id = row.string(0).flatMap(UUID.init(uuidString:)), row.int(1) == 2,
              let kind = row.string(2), ["archive","replacePeripheral","selectExisting","deleteData"].contains(kind),
              let source = row.string(3), let stage = row.string(6),
              (kind == "deleteData" ? row.string(7).flatMap(UUID.init(uuidString:)) != nil : row.empty(7)),
              (8...10).allSatisfy({ stage == "planned" ? row.empty($0) : row.int($0) > 0 })
        else { throw invalid }
        let target = row.string(4), previous = row.string(5)
        let changed = kind == "selectExisting" ? target : source
        guard let changed, try db.scalar("SELECT 1 FROM legacy.pairedDevice WHERE id=?", [.text(source)]) != nil
        else { throw invalid }
        let device = try db.rows("SELECT status,historyLineage,historyCursorEpoch FROM legacy.pairedDevice WHERE id=?",
                                 [.text(changed)])
        guard try device.next() else { throw invalid }
        if stage == "planned" || stage == "prepared" {
            guard previous == active, row.empty(11), try !row.next() else { throw invalid }
            return (.keptPrevious, id)
        }
        guard ["storeCommitted","sinkActivated","workersResumed"].contains(stage),
              let commit = try? row.decoded(11, as: Commit.self),
              commit.deviceId == changed, commit.activeDeviceId == active,
              commit.previousScope.deviceId == changed, commit.nextScope.deviceId == changed,
              commit.previousScope.trimScope == "historical", commit.nextScope.trimScope == "historical",
              !commit.previousScope.lineage.isEmpty, !commit.nextScope.lineage.isEmpty,
              commit.nextScope.lineage == device.string(1), commit.nextScope.cursorEpoch == device.int(2),
              commit.previousScope.cursorEpoch >= 0, try !row.next() else { throw invalid }
        switch kind {
        case "archive":
            guard device.string(0) == "archived", commit.previousScope == commit.nextScope,
                  active == (target ?? (previous == changed ? nil : previous)) else { throw invalid }
        case "selectExisting":
            guard active == target, commit.previousScope == commit.nextScope else { throw invalid }
        default:
            guard active == previous, commit.nextScope.lineage != commit.previousScope.lineage,
                  commit.nextScope.cursorEpoch > 0,
                  commit.nextScope.cursorEpoch - 1 == commit.previousScope.cursorEpoch else { throw invalid }
        }
        return (.usedCommitted, id)
    }
}
