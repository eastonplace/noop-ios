import CryptoKit
import Foundation
import SQLite3

/// Keep this opaque comparison value in protected local state, separate from
/// backups. It is neither a signature nor permission to accept an external file.
public struct LegacyCleanupPin: Codable, Sendable, Equatable {
    fileprivate let fingerprint: Data
}

public enum OriginalCleanupStatus: Equatable, Sendable {
    case unbound
    case mismatch
    case pending(LegacyUpgradeIssue)
    case recordedComplete
}

extension HealthStore {
    /// Narrow case: v2 committed the local deletion, but its Health coordinator
    /// still had work. A planned/prepared intent has no committed envelope to pin.
    public static func pinLegacyCleanup(under root: URL, confirming issue: LegacyUpgradeIssue) throws -> LegacyCleanupPin {
        guard issue.reason != .unfinishedDeletion,
              let pin = try isolationPin(under: root, confirming: issue)
        else { throw LegacyUpgradeIssue(.inconsistentTransition) }
        return pin
    }

    /// Always recheck the exact issue before creating an independent library,
    /// even when its original cannot safely be identified for a later check.
    static func isolationPin(under root: URL, confirming issue: LegacyUpgradeIssue) throws -> LegacyCleanupPin? {
        try withLegacySnapshot(at: LegacyCleanup.original(root)) { db, identity in
            do {
                _ = try reviewLegacy(db)
                throw StorageError.concurrentChange
            } catch let current as LegacyUpgradeIssue {
                guard current == issue else { throw StorageError.concurrentChange }
            }
            guard [.healthCleanup, .healthAuthorization, .quarantined].contains(issue.reason) else { return nil }
            return try? LegacyCleanup.pin(db, identity: identity, final: false)
        }
    }

    /// Verify v2's own durable completion evidence only. No Health access,
    /// activation, sidecar creation at the source or release of isolation.
    public static func verifyLegacyCleanup(under root: URL, matching pin: LegacyCleanupPin) throws -> LegacyUpgradeReport {
        try withLegacySnapshot(at: LegacyCleanup.original(root)) { db, identity in
            let report = try reviewLegacy(db)
            guard report.resolution == .unchanged,
                  try LegacyCleanup.pin(db, identity: identity, final: true) == pin else {
                throw LegacyUpgradeIssue(.inconsistentTransition)
            }
            return report
        }
    }
}

private enum LegacyCleanup {
    private static let invalid = LegacyUpgradeIssue(.inconsistentTransition)

    static func original(_ root: URL) throws -> URL {
        let directory = root.appending(path: "OpenWhoop")
        guard root.isFileURL, root.query == nil, root.fragment == nil,
              try FileManager.default.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
        else { throw StorageError.legacyMismatch }
        return directory.appending(path: "whoop.sqlite")
    }

    private struct Commit: Decodable {
        struct Scope: Decodable {
            let deviceId, lineage, trimScope: String
            let cursorEpoch: Int64
        }
        let deviceId: String
        let activeDeviceId: String?
        let previousScope, nextScope: Scope
    }

    // Preserve identity and immutable scope, never cursors, lease state or
    // retry timestamps. The compat worker legitimately changes those fields.
    static func pin(_ db: Database, identity: String, final: Bool) throws -> LegacyCleanupPin {
        try Task.checkCancellation()
        let journal = try db.rows("""
            SELECT transitionId,cleanupWorkId,sourceDeviceId,targetDeviceId,previousActiveDeviceId,
                   previousSinkContextId,previousSinkEpoch,transitionScope,historicalEpoch,externalEpoch,sinkEpoch,
                   createdAt,CASE WHEN length(commitJSON)<=8192 THEN commitJSON END,
                   CASE WHEN length(contributorIdsJSON)<=65536 THEN contributorIdsJSON END,stage,version
              FROM legacy.sourceTransitionJournal
             WHERE (mutationKind='deleteData' AND stage!='aborted') OR stage NOT IN ('complete','aborted')
             LIMIT 2
            """)
        guard try journal.next(), journal.int(15) == 2,
              let transition = journal.string(0), UUID(uuidString: transition)?.uuidString == transition,
              let group = journal.string(1), UUID(uuidString: group)?.uuidString == group,
              let source = journal.string(2), !source.hasSuffix("-noop"),
              let stage = journal.string(14), ["storeCommitted","sinkActivated","workersResumed","complete"].contains(stage),
              !final || stage == "complete", (8...10).allSatisfy({ journal.int($0) > 0 }),
              let commit = try? journal.decoded(12, as: Commit.self),
              let members = try? journal.decoded(13, as: [String].self),
              Set(members).count == members.count, members.count <= 512,
              members.allSatisfy({ !$0.isEmpty && $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        else { throw invalid }
        var fields: [[String?]] = [[identity], (0...13).map { journal.string(Int32($0)) }]
        let old = commit.previousScope, next = commit.nextScope
        guard commit.deviceId == source, old.deviceId == source, next.deviceId == source,
              commit.activeDeviceId == journal.string(4), old.trimScope == "historical", next.trimScope == "historical",
              !old.lineage.isEmpty, UUID(uuidString: next.lineage) != nil, old.lineage != next.lineage,
              next.cursorEpoch > 0, old.cursorEpoch == next.cursorEpoch - 1, try !journal.next()
        else { throw invalid }
        let registry = try db.rows("""
            SELECT id,brand,model,sourceKind,status,peripheralId,historyLineage,historyCursorEpoch
              FROM legacy.pairedDevice ORDER BY id LIMIT 513
            """)
        var found = false, active: String?
        while try registry.next() {
            guard fields.count < 514, let name = registry.string(0), name != source + "-noop" else { throw invalid }
            if name == source {
                guard !found, registry.string(1)?.uppercased() == "WHOOP", registry.string(3) == "liveBLE",
                      registry.string(5).flatMap(UUID.init(uuidString:)) != nil,
                      registry.string(6) == next.lineage, registry.int(7) == next.cursorEpoch else { throw invalid }
                found = true
            }
            if registry.string(4) == "active" { active = name }
            fields.append((0...7).map { registry.string(Int32($0)) })
        }
        guard found, active == commit.activeDeviceId,
              try db.scalar("""
                SELECT count(*) FROM legacy.historicalReceiptScopeLifecycle
                WHERE databaseInstanceId=? AND deviceId=? AND lineage=? AND cursorEpoch=?
                  AND trimScope='historical' AND state='discarded' AND reason='source_deleted'
                """, [.text(identity), .text(source), .text(old.lineage), .integer(old.cursorEpoch)]) == "1"
        else { throw invalid }
        let others = Set(members).subtracting([source, source + "-noop"])
        let rows = try db.rows("""
            SELECT category,firstDay,throughDay,recordedTimeZoneIdentifier,createdAt,
                   CASE WHEN length(remainingImportedIdsJSON)<=65536 THEN remainingImportedIdsJSON END,
                   CASE WHEN length(remainingComputedIdsJSON)<=65536 THEN remainingComputedIdsJSON END,
                   state,leaseOwner,leaseExpiresAt,authorizationBlockedAt,nextAttemptAt,lastErrorCode,
                   scanCursorJSON,cleanupCursorJSON
              FROM legacy.sourcePrivacyCleanupWork
             WHERE transitionId=? AND cleanupWorkId=? AND sourceDeviceId=?
               AND attemptCount>=0 AND rearmCount>=0 AND createdAt>=0 AND updatedAt>=0
               AND (scanCursorJSON IS NULL OR length(scanCursorJSON)<=65536)
               AND (cleanupCursorJSON IS NULL OR length(cleanupCursorJSON)<=65536)
             ORDER BY category LIMIT 5
            """, [.text(transition), .text(group), .text(source)])
        var categories = Set<LegacyUpgradeIssue.Category>()
        var envelope: [String]?
        while try rows.next() {
            guard let category = rows.string(0).flatMap(LegacyUpgradeIssue.Category.init(rawValue:)),
                  categories.insert(category).inserted, let first = rows.string(1), let last = rows.string(2),
                  let zone = rows.string(3), TimeZone(identifier: zone) != nil, first <= last,
                  let imported = try? rows.decoded(5, as: [String].self),
                  let computed = try? rows.decoded(6, as: [String].self),
                  imported.allSatisfy({ !$0.hasSuffix("-noop") }), computed.allSatisfy({ $0.hasSuffix("-noop") }),
                  Set(imported + computed) == others, imported.count + computed.count == others.count,
                  let state = rows.string(7), ["pending","running","retryable","quarantined","complete"].contains(state),
                  state != "complete" || (8...14).allSatisfy({ rows.empty($0) }),
                  !final || state == "complete"
            else { throw invalid }
            let span = [first, last, zone]
            guard envelope == nil || envelope == span else { throw invalid }
            try dayKey(first)
            try dayKey(last)
            envelope = span
            fields.append((0...6).map { rows.string(Int32($0)) })
        }
        guard categories == Set(LegacyUpgradeIssue.Category.allCases) else { throw invalid }
        try verifyRemoval(db, source: source)
        try Task.checkCancellation()
        return LegacyCleanupPin(fingerprint: Data(SHA256.hash(data: try encoded(fields))))
    }

    private static func verifyRemoval(_ db: Database, source: String) throws {
        // Even new recordings under these IDs cannot be reliably distinguished
        // from undeleted rows. Ambiguity needs a compatible repair build.
        // Bound work if a compatible table lacks an ownership index.
        let handle = try db.raw()
        sqlite3_progress_handler(handle, 10_000_000, { _ in 1 }, nil)
        defer { sqlite3_progress_handler(handle, 0, nil, nil) }
        let tables = try db.rows("""
            SELECT s.name, p.name FROM legacy.sqlite_schema s JOIN pragma_table_info(s.name,'legacy') p
             WHERE s.type='table' AND s.name!='historicalReceiptScopeLifecycle'
               AND (p.name='deviceId' COLLATE NOCASE OR (s.name='historicalMaintenanceWork' AND p.name='sourceId'))
             LIMIT 256
            """)
        var count = 0
        while try tables.next() {
            try Task.checkCancellation()
            count += 1
            guard count < 256, let name = tables.string(0), let column = tables.string(1),
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }),
                  ["deviceid", "sourceid"].contains(column.lowercased()) else { throw invalid }
            guard try db.scalar("SELECT 1 FROM legacy.\(name) WHERE \(column) IN (?,?) LIMIT 1",
                                [.text(source), .text(source + "-noop")]) == nil else { throw invalid }
        }
        guard count > 0 else { throw invalid }
    }
}

extension LegacyCleanupPin {
    // Bind the evidence to this specific isolated store. Neither identifier,
    // Health metadata nor the reusable pin itself enters the marker.
    private func binding(_ storeID: String) -> Data {
        Data(SHA256.hash(data: Data(("NOOP.OriginalCleanup.v1." + storeID).utf8) + fingerprint))
    }

    private static func directory(_ root: URL) -> URL { root.appending(path: "OriginalCheck") }

    /// Called only in exclusive staging, before its atomic publication. Failure
    /// may omit this optional diagnostic but cannot stop separate recording.
    func persist(in staging: URL, storeID: String) throws {
        var directory = Self.directory(staging)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                             ofItemAtPath: directory.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try directory.setResourceValues(values)
        try binding(storeID).write(to: directory.appending(path: "proof"), options: [.atomic, .completeFileProtection])
        #else
        try binding(storeID).write(to: directory.appending(path: "proof"), options: .atomic)
        #endif
    }

    static func status(in isolated: URL, storeID: String) throws -> OriginalCleanupStatus {
        try Task.checkCancellation()
        let directory = directory(isolated)
        let marker = directory.appending(path: "proof")
        let expected: Data
        do {
            let fm = FileManager.default
            guard try fm.attributesOfItem(atPath: directory.path)[.type] as? FileAttributeType == .typeDirectory
            else { return .mismatch }
            let metadata = try fm.attributesOfItem(atPath: marker.path)
            guard metadata[.type] as? FileAttributeType == .typeRegular,
                  (metadata[.size] as? NSNumber)?.intValue == SHA256.Digest.byteCount else { return .mismatch }
            expected = try Data(contentsOf: marker)
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            // No retrospective adoption of a file found in an earlier installation.
            return .unbound
        }

        let original = try LegacyCleanup.original(isolated.deletingLastPathComponent())
        return try HealthStore.withLegacySnapshot(at: original) { db, identity in
            let result: OriginalCleanupStatus
            do {
                guard try HealthStore.reviewLegacy(db).resolution == .unchanged else { return .mismatch }
                result = .recordedComplete
            } catch let issue as LegacyUpgradeIssue {
                guard [.healthCleanup, .healthAuthorization, .quarantined].contains(issue.reason) else { return .mismatch }
                result = .pending(issue)
            }
            do {
                let observed = try LegacyCleanup.pin(db, identity: identity, final: result == .recordedComplete)
                return observed.binding(storeID) == expected ? result : .mismatch
            } catch is LegacyUpgradeIssue {
                return .mismatch
            }
        }
    }
}
