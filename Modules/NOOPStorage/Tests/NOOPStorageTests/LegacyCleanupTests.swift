import Foundation
import Testing
@testable import NOOPStorage

struct LegacyCleanupTests {
    private let issue = LegacyUpgradeIssue(.healthCleanup, categories: [.sleep])

    private func fixture(_ box: Sandbox) throws -> URL {
        // Synthetic v62 adapter fixture plus the v48 receipt lifecycle table.
        let lineage = UUID().uuidString
        let commit = """
            {"deviceId":"my-whoop","activeDeviceId":"my-whoop",
             "previousScope":{"deviceId":"my-whoop","lineage":"old","cursorEpoch":3,"trimScope":"historical"},
             "nextScope":{"deviceId":"my-whoop","lineage":"\(lineage)","cursorEpoch":4,"trimScope":"historical"}}
            """
        try box.seed("""
            CREATE TABLE historicalReceiptScopeLifecycle(
              databaseInstanceId TEXT NOT NULL,deviceId TEXT NOT NULL,lineage TEXT NOT NULL,cursorEpoch INTEGER NOT NULL,
              trimScope TEXT NOT NULL,state TEXT NOT NULL,closedThroughGeneration INTEGER NOT NULL DEFAULT 0,
              reason TEXT NOT NULL,updatedAt INTEGER NOT NULL,
              PRIMARY KEY(databaseInstanceId,deviceId,lineage,cursorEpoch,trimScope));
            INSERT INTO historicalReceiptScopeLifecycle
              SELECT id,'my-whoop','old',3,'historical','discarded',0,'source_deleted',100 FROM todayHealthSnapshotDatabase;
            UPDATE pairedDevice SET historyLineage='\(lineage)',historyCursorEpoch=4;
            INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
              VALUES('other','WHOOP','5','liveBLE','hr','paired',0,0);
            INSERT INTO dailyMetric(deviceId,day,recovery) VALUES('other','2026-12-01',81);
            INSERT INTO sourceTransitionJournal(transitionId,version,mutationKind,sourceDeviceId,previousActiveDeviceId,
                contributorIdsJSON,transitionScope,cleanupWorkId,historicalEpoch,externalEpoch,sinkEpoch,
                stage,commitJSON,createdAt,updatedAt)
              VALUES('\(UUID().uuidString)',2,'deleteData','my-whoop','my-whoop',
                CAST('["my-whoop","my-whoop-noop","other","other-noop"]' AS BLOB),
                'activeProjection','\(UUID().uuidString)',4,5,6,'storeCommitted',CAST('\(commit)' AS BLOB),100,101);
            INSERT INTO sourcePrivacyCleanupWork(cleanupWorkId,transitionId,sourceDeviceId,category,
                remainingImportedIdsJSON,remainingComputedIdsJSON,firstDay,throughDay,recordedTimeZoneIdentifier,
                state,createdAt,updatedAt)
              SELECT cleanupWorkId,transitionId,sourceDeviceId,category,CAST('["other"]' AS BLOB),
                     CAST('["other-noop"]' AS BLOB),'2026-10-01','2026-11-30','America/New_York',
                     CASE WHEN category='sleep' THEN 'pending' ELSE 'complete' END,100,101
                FROM sourceTransitionJournal CROSS JOIN (
                  SELECT 'vitals' AS category UNION ALL SELECT 'sleep' UNION ALL SELECT 'workouts' UNION ALL SELECT 'heartRate');
            """)
        let directory = box.folder.appending(path: "OpenWhoop")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appending(path: "whoop.sqlite")
        try FileManager.default.moveItem(at: box.legacy, to: file)
        return file
    }

    private func files(_ url: URL) throws -> [Data] {
        try ["", "-wal", "-shm"].map { try Data(contentsOf: URL(fileURLWithPath: url.path + $0)) }
    }

    @Test func independentV2CompletionVerifiesButNeverOpensOrChangesLibraries() async throws {
        let box = try Sandbox()
        defer { box.destroy() }
        let file = try fixture(box)
        let writer = try Database(file)
        defer { writer.close() }
        try writer.exec("UPDATE sourcePrivacyCleanupWork SET updatedAt=110")
        let before = try files(file)
        let pin = try HealthStore.pinLegacyCleanup(under: box.folder, confirming: issue)
        let bytes = try JSONEncoder().encode(pin)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("my-whoop"))
        let saved = try JSONDecoder().decode(LegacyCleanupPin.self, from: bytes)
        #expect(throws: issue) { try HealthStore.verifyLegacyCleanup(under: box.folder, matching: saved) }
        try HealthStore.startIsolated(under: box.folder, confirming: issue)
        #expect(try files(file) == before)
        // Only this synthetic writer simulates 2.0.4. A complete transition alone isn't proof.
        try writer.exec("UPDATE sourceTransitionJournal SET stage='complete',updatedAt=112")
        #expect(throws: issue) { try HealthStore.verifyLegacyCleanup(under: box.folder, matching: saved) }
        try writer.exec("UPDATE sourcePrivacyCleanupWork SET state='complete',updatedAt=115")
        let after = try files(file)
        let report = try HealthStore.verifyLegacyCleanup(under: box.folder, matching: saved)
        #expect(report.resolution == .unchanged && report.pairing == .remembered)
        let active = try HealthStore.openSelected(under: box.folder)
        #expect(active.isIsolated)
        #expect(try await active.sources().isEmpty)
        await active.close()
        #expect(!FileManager.default.fileExists(atPath: box.db.path))
        #expect(try files(file) == after)
    }

    @Test(arguments: [
        "UPDATE todayHealthSnapshotDatabase SET id='3C93FFBA-AC90-4F45-8113-B0A281532D50'",
        "UPDATE pairedDevice SET peripheralId=NULL WHERE id='my-whoop'",
        "UPDATE pairedDevice SET status='archived' WHERE id='other'",
        "UPDATE sourceTransitionJournal SET cleanupWorkId='978643F6-031C-4A39-9A52-B457AD548E30'",
        "UPDATE sourceTransitionJournal SET sinkEpoch=91",
        "UPDATE historicalReceiptScopeLifecycle SET state='draining'",
        "UPDATE sourcePrivacyCleanupWork SET recordedTimeZoneIdentifier='UTC'",
        "UPDATE sourcePrivacyCleanupWork SET firstDay='2026-10-02' WHERE category='vitals'",
        "UPDATE sourcePrivacyCleanupWork SET remainingImportedIdsJSON=X'5B5D'",
        "UPDATE sourcePrivacyCleanupWork SET nextAttemptAt=900",
        "UPDATE sourcePrivacyCleanupWork SET cleanupCursorJSON=X'7B7D' WHERE category='sleep'",
        "UPDATE sourcePrivacyCleanupWork SET authorizationBlockedAt=99 WHERE category='heartRate'",
        "INSERT INTO dailyMetric(deviceId,day,recovery) VALUES('my-whoop-noop','2026-11-05',76)",
        "INSERT INTO liftReceiptState(deviceId,data) VALUES('my-whoop',X'7B7D')"
    ])
    func ambiguousOrChangedEvidenceFailsClosed(_ mutation: String) throws {
        let box = try Sandbox()
        defer { box.destroy() }
        let file = try fixture(box)
        let pin = try HealthStore.pinLegacyCleanup(under: box.folder, confirming: issue)
        let writer = try Database(file)
        defer { writer.close() }
        try writer.exec("PRAGMA foreign_keys=OFF; UPDATE sourcePrivacyCleanupWork SET state='complete'; UPDATE sourceTransitionJournal SET stage='complete'; " + mutation)
        let before = try files(file)
        #expect(throws: (any Error).self) { try HealthStore.verifyLegacyCleanup(under: box.folder, matching: pin) }
        #expect(try files(file) == before)
        #expect(!FileManager.default.fileExists(atPath: box.db.path))
    }

    @Test func noRetrospectiveBindingAfterCompletionOrFromIntentAlone() throws {
        let box = try Sandbox()
        defer { box.destroy() }
        let file = try fixture(box)
        #expect(throws: LegacyUpgradeIssue(.inconsistentTransition)) {
            try HealthStore.pinLegacyCleanup(under: box.folder, confirming: LegacyUpgradeIssue(.unfinishedDeletion))
        }
        let writer = try Database(file)
        defer { writer.close() }
        try writer.exec("UPDATE sourceTransitionJournal SET stage='complete'; UPDATE sourcePrivacyCleanupWork SET state='complete'")
        #expect(throws: StorageError.concurrentChange) {
            try HealthStore.pinLegacyCleanup(under: box.folder, confirming: issue)
        }
    }
}

extension LegacyCleanupTests {
    @Test func explicitCheckTracksOnlyTheBoundDeletionWithoutOpeningOrExportingIt() async throws {
        let box = try Sandbox()
        defer { box.destroy() }
        let file = try fixture(box)
        let writer = try Database(file)
        defer { writer.close() }
        try writer.exec("UPDATE sourcePrivacyCleanupWork SET updatedAt=112")
        let before = try files(file)
        try HealthStore.startIsolated(under: box.folder, confirming: issue)
        let store = try HealthStore.openSelected(under: box.folder)
        let token = try await store.activate(.init(id: "new", model: "5"))
        let root = box.folder.appending(path: "NOOP3-Isolated")
        let marker = root.appending(path: "OriginalCheck/proof")
        let pointer = root.appending(path: "NOOP3/selection.json")
        let binding = try Data(contentsOf: marker)
        let selection = try Data(contentsOf: pointer)
        #expect(binding.count == 32)
        #expect(try await store.originalCleanupStatus(for: token) == .pending(issue))
        #expect(try files(file) == before)

        try writer.exec("""
            UPDATE sourceTransitionJournal SET stage='complete';
            UPDATE sourcePrivacyCleanupWork SET state='retryable',authorizationBlockedAt=90,
              nextAttemptAt=99 WHERE category='sleep'
            """)
        let retry = LegacyUpgradeIssue(.healthAuthorization, categories: [.sleep], retryAt: Date(timeIntervalSince1970: 99))
        #expect(try await store.originalCleanupStatus(for: token) == .pending(retry))
        try writer.exec("UPDATE sourcePrivacyCleanupWork SET state='complete',authorizationBlockedAt=NULL,nextAttemptAt=NULL,updatedAt=115")
        let completed = try files(file)
        #expect(try await store.originalCleanupStatus(for: token) == .recordedComplete)
        #expect(try await store.currentToken() == token)
        let backup = box.folder.appending(path: "backup")
        try await store.backup(to: backup)
        let entries = try FileManager.default.contentsOfDirectory(at: backup, includingPropertiesForKeys: nil)
        #expect(Set(entries.map(\.lastPathComponent)) == ["noop.sqlite", "manifest.json"])
        for entry in entries { #expect(try Data(contentsOf: entry).range(of: binding) == nil) }
        await store.close()
        let reopened = try HealthStore.openSelected(under: box.folder)
        #expect(reopened.isIsolated)
        #expect(try await reopened.currentToken() == token)
        #expect(try await reopened.originalCleanupStatus(for: token) == .recordedComplete)
        #expect(try Data(contentsOf: marker) == binding)
        #expect(try Data(contentsOf: pointer) == selection)
        #expect(try files(file) == completed)
        await reopened.close()
    }

    @Test func lostPinOrChangedScopeDoesNotRebindOrAuthorize() async throws {
        let box = try Sandbox()
        defer { box.destroy() }
        let file = try fixture(box)
        try HealthStore.startIsolated(under: box.folder, confirming: issue)
        let store = try HealthStore.openSelected(under: box.folder)
        let token = try await store.activate(.init(id: "new", model: "5"))
        let marker = box.folder.appending(path: "NOOP3-Isolated/OriginalCheck/proof")
        let writer = try Database(file)
        try writer.exec("UPDATE sourceTransitionJournal SET sinkEpoch=91")
        #expect(try await store.originalCleanupStatus(for: token) == .mismatch)
        try writer.exec("UPDATE sourceTransitionJournal SET sinkEpoch=6")
        writer.close()
        try Data(repeating: 7, count: 32).write(to: marker, options: .atomic)
        #expect(try await store.originalCleanupStatus(for: token) == .mismatch)
        let fm = FileManager.default
        try fm.moveItem(at: marker, to: box.folder.appending(path: "saved"))
        try fm.moveItem(at: file.deletingLastPathComponent(), to: box.folder.appending(path: "offline"))
        #expect(try await store.originalCleanupStatus(for: token) == .unbound)
        #expect(!fm.fileExists(atPath: marker.path))
        _ = try await store.activate(.init(id: "replacement", model: "5"))
        await #expect(throws: StorageError.staleSource) { try await store.originalCleanupStatus(for: token) }
        await store.close()
    }

    @Test func regularLibraryCannotProbeOriginal() async throws {
        let box = try Sandbox()
        defer { box.destroy() }
        let store = try HealthStore.openSelected(under: box.folder)
        let token = try await store.activate(.init(id: "new", model: "5"))
        await #expect(throws: StorageError.protectedRecord) { try await store.originalCleanupStatus(for: token) }
        await store.close()
    }
}
