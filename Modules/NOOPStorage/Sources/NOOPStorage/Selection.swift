import Darwin
import Foundation

public struct LibraryChoice: Identifiable, Equatable, Sendable {
    public let id: String
    public let restoredAt: Date?
    public let open: Bool
    public let next: Bool
}

/// A small atomic pointer changes the next launch only. SQLite stores never replace one another.
private struct Selection: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let id: UUID
        let restored: Date
        let legacy: Bool
        var storeID: String?
    }

    var originalLegacy = false
    var originalID: String?
    var next = "original"
    var needsConnection = false
    var acknowledgedTransition: UUID?
    var restored: [Entry] = []

    static func url(_ root: URL) -> URL {
        root.appending(path: "NOOP3/selection.json")
    }

    static func exists(_ file: URL) throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw StorageError.invalidDatabase }
            return true
        } catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) {
            return false
        }
    }

    static func load(_ root: URL, bootstrap: Bool = false) throws -> Self {
        let url = url(root)
        guard try exists(url) else {
            guard bootstrap else { throw StorageError.invalidDatabase }
            // The first migration can be interrupted after committing a page but
            // before saving this pointer. A restored sibling proves this isn't
            // a first migration. Never infer an active library or sharing grant.
            let names: [String]
            do { names = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path) }
            catch let error as CocoaError where [.fileReadNoSuchFile, .fileNoSuchFile].contains(error.code) { names = [] }
            guard !names.contains(where: { UUID(uuidString: $0) != nil }) else {
                throw StorageError.invalidDatabase
            }
            // An interrupted first migration and an established offline library
            // with a lost pointer are indistinguishable. Reopen either without
            // sharing. A first 2.0.4 upgrade has no 3.0 database yet.
            let recovering = names.contains { $0.lowercased().hasPrefix("noop.sqlite") }
            return try Selection(originalLegacy: exists(root.appending(path: "OpenWhoop/whoop.sqlite")),
                                 needsConnection: recovering)
        }
        guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 256 << 10 else {
            throw StorageError.invalidDatabase
        }
        let state = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        guard state.next == "original" || state.restored.contains(where: { $0.id.uuidString == state.next }) else {
            throw StorageError.invalidDatabase
        }
        return state
    }

    func validateIsolation() throws {
        guard originalID != nil, !originalLegacy, restored.isEmpty, next == "original",
              acknowledgedTransition == nil else { throw StorageError.invalidDatabase }
    }

    func save(_ root: URL) throws {
        let data = try encoded(self)
        guard data.count <= 256 << 10 else { throw StorageError.invalidDatabase }
        try data.write(to: Self.url(root), options: .atomic)
    }

    func files(_ id: String, _ root: URL) throws -> ArchiveFiles {
        if id == "original" {
            return ArchiveFiles(database: root.appending(path: "NOOP3/noop.sqlite"),
                                legacy: originalLegacy ? root.appending(path: "OpenWhoop/whoop.sqlite") : nil)
        }
        guard let entry = restored.first(where: { $0.id.uuidString == id }) else { throw StorageError.invalidDatabase }
        let parent = root.appending(path: "NOOP3/\(entry.id.uuidString)")
        return ArchiveFiles(database: parent.appending(path: "noop.sqlite"),
                            legacy: entry.legacy ? parent.appending(path: "whoop.sqlite") : nil)
    }
}

extension HealthStore {
    // Publish an entire independent root with one exclusive same-volume rename. Its presence
    // is the fence: a missing/corrupt selection inside it must never fall back to OpenWhoop.
    private static let isolatedName = "NOOP3-Isolated"

    static func isolatedPath(_ file: URL) -> Bool {
        file.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent == Self.isolatedName
    }

    public static func isolatedLibraryExists(under root: URL) throws -> Bool {
        guard root.isFileURL, root.query == nil, root.fragment == nil else { throw StorageError.invalidDatabase }
        var info = stat()
        guard lstat(root.appending(path: isolatedName).path, &info) == 0 else {
            if errno == ENOENT { return false }
            throw StorageError.invalidDatabase
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { throw StorageError.invalidDatabase }
        return true
    }

    /// Only after explicit confirmation. Never resolves or acknowledges old privacy work.
    public static func startIsolated(under root: URL, confirming issue: LegacyUpgradeIssue) throws {
        guard issue.canStartIsolated, try !isolatedLibraryExists(under: root),
              try !Selection.exists(Selection.url(root)) else { throw StorageError.invalidDatabase }
        let original = root.appending(path: "NOOP3/noop.sqlite")
        for suffix in ["", "-wal", "-shm", "-journal"] {
            guard try !Selection.exists(URL(fileURLWithPath: original.path + suffix)) else {
                throw StorageError.invalidDatabase
            }
        }
        let pin = try isolationPin(under: root, confirming: issue)
        try Task.checkCancellation()
        let fm = FileManager.default
        let staging = root.appending(path: ".noop-empty-" + UUID().uuidString)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        try stageEmptyLibrary(under: staging, pin: pin)
        try Task.checkCancellation()
        guard try !Selection.exists(Selection.url(root)),
              renamex_np(staging.path, root.appending(path: isolatedName).path, UInt32(RENAME_EXCL)) == 0 else {
            throw StorageError.concurrentChange
        }
    }

    private static func stageEmptyLibrary(under root: URL, pin: LegacyCleanupPin?) throws {
        let blank = try HealthStore(url: root.appending(path: "NOOP3/noop.sqlite"))
        try? pin?.persist(in: root, storeID: blank.storeID)
        try Selection(originalID: blank.storeID, needsConnection: true).save(root)
    }

    public static func openSelected(under applicationRoot: URL) throws -> HealthStore {
        let isolated = try isolatedLibraryExists(under: applicationRoot)
        let root = isolated ? applicationRoot.appending(path: isolatedName) : applicationRoot

        var state = try Selection.load(root, bootstrap: !isolated)
        if isolated { try state.validateIsolation() }
        let files = try state.files(state.next, root)
        let index = state.restored.firstIndex { $0.id.uuidString == state.next }
        let expected = index.map { state.restored[$0].storeID } ?? state.originalID
        var preflight: Preflight?
        if try Selection.exists(Selection.url(root)) {
            guard try Selection.exists(files.database),
                  (try files.database.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
                throw StorageError.invalidDatabase
            }
            if let legacy = files.legacy, try !Selection.exists(legacy) { throw StorageError.legacyMismatch }
        } else if let legacy = files.legacy {
            // Resolve privacy failures on a private APFS clone before SQLite can create
            // any sidecar or WAL at the original path. Only first migration pays this cost.
            preflight = try preflightLegacy(at: legacy)
        }
        let store = try HealthStore(url: files.database, legacyURL: files.legacy, expectedStoreID: expected,
                                    restoredLibrary: index != nil, preflight: preflight)
        if expected == nil {
            // A successful first open binds the pointer even before the first manual backup.
            // A missing or replaced database must never silently create another local profile.
            if let index { state.restored[index].storeID = store.storeID }
            else { state.originalID = store.storeID }
            try state.save(root)
        }
        return store
    }

    private func currentLibrary() throws -> (URL, String, Selection) {
        _ = try db.raw()
        let dir = file.deletingLastPathComponent()
        let id = dir.lastPathComponent == "NOOP3" ? "original" : dir.lastPathComponent
        let root = id == "original" ? dir.deletingLastPathComponent() : dir.deletingLastPathComponent().deletingLastPathComponent()
        let state = try Selection.load(root)
        if isIsolated { try state.validateIsolation() }
        let expectedID = id == "original" ? state.originalID : state.restored.first { $0.id.uuidString == id }?.storeID
        guard expectedID == storeID else { throw StorageError.invalidDatabase }
        let expected = try state.files(id, root)
        guard expected.database.standardizedFileURL.path == file.path,
              expected.legacy?.standardizedFileURL.path == legacy?.standardizedFileURL.path
        else { throw StorageError.invalidDatabase }
        return (root, id, state)
    }

    /// Explicit diagnostic only. Never hold the recording actor while checking an old snapshot.
    public func originalCleanupStatus(for token: SourceToken) async throws -> OriginalCleanupStatus {
        guard isIsolated else { throw StorageError.protectedRecord }
        guard try currentToken() == token else { throw StorageError.staleSource }
        let (root, _, _) = try currentLibrary()
        let id = storeID
        let work = Task.detached(priority: .utility) {
            try LegacyCleanupPin.status(in: root, storeID: id)
        }
        let result = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        try Task.checkCancellation()
        guard try currentToken() == token else { throw StorageError.staleSource }
        _ = try currentLibrary()
        return result
    }

    public func libraries() throws -> [LibraryChoice] {
        let (_, id, state) = try currentLibrary()
        func choice(_ key: String, _ date: Date?) -> LibraryChoice {
            .init(id: key, restoredAt: date, open: key == id, next: key == state.next)
        }
        return [choice("original", nil)] + state.restored.map { choice($0.id.uuidString, $0.restored) }
    }

    /// Read the open library and its connection policy from the same validated
    /// pointer. This is a binding snapshot, never a grant for a later action.
    public func libraryBinding(for token: SourceToken) throws -> (library: LibraryChoice, requiresReconnect: Bool) {
        try Task.checkCancellation()
        guard try currentToken() == token else { throw StorageError.staleSource }
        let (_, id, state) = try currentLibrary()
        let restored = id == "original" ? nil : state.restored.first { $0.id.uuidString == id }?.restored
        let library = LibraryChoice(id: id, restoredAt: restored, open: true, next: state.next == id)
        return (library, requiresReconnect(id, state: state))
    }

    public func requiresReconnect() throws -> Bool {
        let (_, id, state) = try currentLibrary()
        return requiresReconnect(id, state: state)
    }

    private func requiresReconnect(_ id: String, state: Selection) -> Bool {
        if let transition = legacyUpgrade?.transitionID, state.acknowledgedTransition != transition { return true }
        return state.needsConnection || state.next != id
    }

    /// Pause sharing before selecting a saved strap. After interruption either
    /// history may be current, but neither can reconnect without a new request.
    public func openOffline(_ saved: Source, replacing token: SourceToken) throws -> SourceToken {
        guard try currentToken() == token, saved.id != token.id,
              !saved.archived, try sources().contains(saved) else { throw StorageError.staleSource }
        var (root, id, state) = try currentLibrary()
        guard state.next == id else { throw StorageError.staleSource }
        state.needsConnection = true
        try state.save(root)
        return try activate(saved)
    }

    /// Only after the user explicitly requests a connection in the newly selected library.
    public func allowReconnect(for token: SourceToken) throws {
        guard try currentToken() == token else { throw StorageError.staleSource }
        var (root, id, state) = try currentLibrary()
        guard state.next == id else { throw StorageError.staleSource }
        guard state.needsConnection || state.acknowledgedTransition != legacyUpgrade?.transitionID else { return }
        state.acknowledgedTransition = legacyUpgrade?.transitionID
        state.needsConnection = false
        try state.save(root)
    }

    public func selectOnRestart(_ id: String, for token: SourceToken) async throws {
        guard !isIsolated else { throw StorageError.invalid("isolated library") }
        guard try currentToken() == token else { throw StorageError.staleSource }
        let (root, _, snapshot) = try currentLibrary()
        let files = try snapshot.files(id, root)
        let expected = id == "original" ? snapshot.originalID : snapshot.restored.first { $0.id.uuidString == id }?.storeID
        guard let expected, try Selection.exists(files.database),
              (try files.database.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0
        else { throw StorageError.invalidDatabase }
        if let old = files.legacy, try !Selection.exists(old) { throw StorageError.legacyMismatch }

        // Scan only on an explicit switch. Keep the recording actor available
        // and never advance the pointer on cancellation, a bad file or a race.
        let check = Task.detached(priority: .userInitiated) {
            try files.verifyContents(expected: expected, requireActiveSource: true)
        }
        try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
        try Task.checkCancellation()
        guard try currentToken() == token else { throw StorageError.staleSource }
        var (_, _, state) = try currentLibrary()
        guard state == snapshot else { throw StorageError.concurrentChange }
        state.next = id
        state.needsConnection = true
        try state.save(root)
    }

    /// Keep user data, never a consent grant, pending publication, live session or other side effect.
    static func prepareRestoredLibrary(_ db: Database, selecting: Bool) throws {
        // The staged copy has its own SQLite connection, outside HealthStore.open.
        // Scrub deleted cells before any later backup can copy its free pages.
        try db.exec("PRAGMA secure_delete=ON")
        try db.transaction {
            try db.run("UPDATE state SET storeID=?,generation=generation+1", [.text(UUID().uuidString)])
            try db.run("""
                DELETE FROM blob WHERE namespace NOT IN (
                    'training','health','import.audit','import.questions','sleep.dismissed','breathe','review','habits','insights.body','spot.hrv',
                    'analysis.edit','analysis.cursor','analysis.history','analysis.day','import.removed','prefs'
                ) AND NOT (namespace='coach' AND id='library')
                  AND NOT (namespace='journal' AND id='catalog.v3')
                """)
            // Low-level extraction preserves opaque preferences. The app never adopts them.
            if selecting { try db.run("DELETE FROM blob WHERE namespace='prefs'") }
            // Route blocks belong only to unfinished drafts. Completed tracks live
            // inside training.workout receipts. Apply to the restored copy only.
            try db.run("DELETE FROM blob WHERE namespace='training' AND id GLOB 'training.route.*'")
            let emptyDraft = try PropertyListEncoder().encode([String:String]())
            try db.run("UPDATE blob SET body=? WHERE namespace='training' AND id='training.draft.v1'", [.blob(emptyDraft)])
        }
    }

    /// With explicit confirmation only. The live session keeps writing to its original database.
    public func restoreOnRestart(from directory: URL, for token: SourceToken,
                                 validate: @Sendable (HealthStore) async throws -> Void = { _ in }) async throws {
        try await restoreOnRestart(from: directory, legacyOnly: false, for: token, validate: validate)
    }

    public func restoreLegacyOnRestart(from snapshot: URL, for token: SourceToken,
                                       validate: @Sendable (HealthStore) async throws -> Void = { _ in }) async throws {
        try await restoreOnRestart(from: snapshot, legacyOnly: true, for: token, validate: validate)
    }

    private func restoreOnRestart(from directory: URL, legacyOnly: Bool, for token: SourceToken,
                                  validate: @Sendable (HealthStore) async throws -> Void) async throws {
        guard !isIsolated else { throw StorageError.invalid("isolated library") }
        guard try currentToken() == token else { throw StorageError.staleSource }
        let (root, _, snapshot) = try currentLibrary()
        let id = UUID()
        let target = root.appending(path: "NOOP3/\(id.uuidString)")
        let files: ArchiveFiles
        if legacyOnly { files = try await Self.stageLegacySnapshot(from: directory, to: target) }
        else { files = try await Self.restoreBackup(from: directory, to: target, selecting: true) }
        do {
            try Task.checkCancellation()
            let check = try Self(url: files.database, legacyURL: files.legacy)
            do {
                guard let source = try await check.activeSource(), !source.archived, source.brand.uppercased() == "WHOOP" else {
                    throw StorageError.invalid("no active WHOOP in backup")
                }
                try await validate(check)
            } catch {
                await check.close()
                throw error
            }
            await check.close()
            guard try currentToken() == token else { throw StorageError.staleSource }
            var (_, _, state) = try currentLibrary()
            guard state == snapshot else { throw StorageError.concurrentChange }
            try Task.checkCancellation()
            state.restored.append(.init(id: id, restored: Date(), legacy: files.legacy != nil, storeID: check.storeID))
            state.next = id.uuidString
            state.needsConnection = true
            try state.save(root)
        } catch {
            // The target was allocated above solely for this failed restoration.
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }
}
