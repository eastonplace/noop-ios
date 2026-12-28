import Darwin
import Foundation

public struct FolderBackup: Sendable {
    public let name: String
    public let lastSaved: Date?
    public let lastAttempt: Date?
    public let saving: Bool
    public let failed: Bool
}

private struct Destination: Codable {
    var id = UUID()
    let store: String
    let name: String
    let bookmark: Data
    var attempted: Date?
    var saved: Date?
    var previous: UUID?
    var legacyHash: Data?
    var sourceStamp: [Int64]?
    var legacyStamp: [Int64]?
    var verifiedMembers: [Int64]?

    static func folderTitle(_ id: UUID) -> String { "NOOP Backup \(id.uuidString)" }

    static func validate(_ folder: URL) throws {
        let attrs = try folder.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey,.isUbiquitousItemKey,
                                                         .volumeIsLocalKey,.isWritableKey])
        guard folder.isFileURL, attrs.isDirectory == true, attrs.isSymbolicLink != true,
              attrs.isUbiquitousItem != true, attrs.volumeIsLocal == true, attrs.isWritable == true
        else { throw StorageError.backupFailed }
    }

    /// Conservatively detect physical changes including WAL-only commits and checkpoints.
    static func stamp(_ file: URL) throws -> [Int64] {
        var result: [Int64] = []
        for suffix in ["", "-wal"] {
            var info = stat()
            guard lstat(file.path + suffix, &info) == 0 else {
                if suffix == "-wal", errno == ENOENT { continue }
                throw StorageError.backupFailed
            }
            guard info.st_mode & S_IFMT == S_IFREG else { throw StorageError.backupFailed }
            result += [Int64(bitPattern: info.st_ino), info.st_size, Int64(info.st_mtimespec.tv_sec),
                       Int64(info.st_mtimespec.tv_nsec)]
        }
        return result
    }
}

extension HealthStore {
    private var preferencesFile: URL {
        file.deletingLastPathComponent().appending(path: "local-folder-\(storeID).json")
    }

    private func destination() throws -> Destination? {
        do {
            let bytes = try Data(contentsOf: preferencesFile)
            let config = try JSONDecoder().decode(Destination.self, from: bytes)
            guard config.store == storeID else { throw StorageError.backupFailed }
            return config
        } catch let error as CocoaError where [.fileReadNoSuchFile,.fileNoSuchFile].contains(error.code) {
            return nil
        }
    }

    private func saveDestination(_ value: Destination) throws {
        let bytes = try encoded(value)
        #if os(iOS)
        var url = preferencesFile
        try bytes.write(to: url, options: [.atomic,.completeFileProtection])
        var flags = URLResourceValues()
        flags.isExcludedFromBackup = true
        try url.setResourceValues(flags)
        #else
        try bytes.write(to: preferencesFile, options: .atomic)
        #endif
    }

    public func folderBackup() throws -> FolderBackup? {
        guard let config = try destination() else { return nil }
        return FolderBackup(name: config.name, lastSaved: config.saved, lastAttempt: config.attempted,
                            saving: automaticSave != nil, failed: automaticSave == nil && config.attempted != config.saved)
    }

    /// Only a folder explicitly selected by the user. Never persist permissions in the backed-up DB.
    public func setBackupFolder(_ url: URL?, for token: SourceToken) throws {
        guard try currentToken() == token else { throw StorageError.staleSource }
        guard let url else {
            automaticSave?.cancel()
            if FileManager.default.fileExists(atPath: preferencesFile.path) {
                try FileManager.default.removeItem(at: preferencesFile)
            }
            return
        }
        guard automaticSave == nil else { throw StorageError.concurrentChange }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        try Destination.validate(url)
        let data = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        try saveDestination(Destination(store: storeID, name: url.lastPathComponent, bookmark: data))
    }

    /// An opportunity in an existing maintenance window. No timer or background task registration.
    @discardableResult
    public func backUpIfDue(for token: SourceToken, now: Date = Date()) async throws -> Bool {
        guard automaticSave == nil, var config = try destination() else { return false }
        if let saved = config.saved, now.timeIntervalSince(saved) < 86_400 { return false }
        if let attempted = config.attempted, now.timeIntervalSince(attempted) < 21_600 { return false }
        guard try currentToken() == token, try !requiresReconnect() else { return false }
        try Task.checkCancellation()
        let native = try Destination.stamp(file)
        let original = try legacy.map(Destination.stamp)
        // No writes on unchanged days. Persist failure eligibility if bookmark resolution or
        // access fails, and persist the attempt before starting the cancellable SQLite copy.
        var preflightPassed = false
        defer {
            if !preflightPassed {
                config.attempted = now
                try? saveDestination(config)
            }
        }
        var stale = false
        let folder = try URL(resolvingBookmarkData: config.bookmark, options: [.withoutUI],
                             relativeTo: nil, bookmarkDataIsStale: &stale)
        guard !stale else { throw StorageError.backupFailed }
        let access = folder.startAccessingSecurityScopedResource()
        defer { if access { folder.stopAccessingSecurityScopedResource() } }
        try Destination.validate(folder)
        var reuse: (URL, Data)?
        if let previous = config.previous {
            let prior = folder.appending(path: Destination.folderTitle(previous))
            let attrs = try? prior.resourceValues(forKeys: [.isDirectoryKey,.isSymbolicLinkKey])
            if attrs?.isDirectory == true, attrs?.isSymbolicLink != true, original == config.legacyStamp,
               let verified = config.verifiedMembers,
               (try? BackupEvidence.stamp(prior, legacy: original != nil)) == verified {
                if native == config.sourceStamp {
                    preflightPassed = true
                    if config.attempted != config.saved {
                        config.attempted = config.saved
                        try saveDestination(config)
                    }
                    return false
                }
                if let digest = config.legacyHash { reuse = (prior.appending(path: "whoop.sqlite"), digest) }
            }
        }
        config.attempted = now
        try saveDestination(config)
        preflightPassed = true
        let id = UUID()
        let target = folder.appending(path: Destination.folderTitle(id))
        let operation = Task { try await self.snapshot(to: target, reuse: reuse, automatic: true) }
        automaticSave = operation
        defer { automaticSave = nil }
        let evidence = try await withTaskCancellationHandler { try await operation.value } onCancel: { operation.cancel() }
        guard try destination()?.id == config.id else { throw CancellationError() }
        config.previous = id
        config.saved = now
        config.sourceStamp = native
        config.legacyStamp = original
        config.legacyHash = evidence.legacyHash
        config.verifiedMembers = evidence.members
        try saveDestination(config)
        return true
    }
}
