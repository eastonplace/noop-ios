import Darwin
import Foundation
import SQLite3
import CryptoKit

public struct ArchiveFiles: Sendable, Equatable {
    public let database: URL
    public let legacy: URL?

    /// A backup proves its identity with a manifest. A library on disk is
    /// already bound to its selection entry. Both must be safe to reopen.
    func verifyContents(expected storeID: String, requireActiveSource: Bool) throws {
        let primary = try Database(database, readOnly: true)
        try HealthStore.validateSidecar(primary, expected: storeID)
        if requireActiveSource, try primary.scalar("SELECT active FROM state WHERE id=1") == nil {
            throw StorageError.invalidDatabase
        }
        try Task.checkCancellation()
        guard try primary.scalar("PRAGMA quick_check(1)") == "ok",
              try primary.scalar("SELECT storeID FROM state WHERE id=1") == storeID,
              try primary.scalar("PRAGMA foreign_key_check") == nil else { throw StorageError.backupFailed }
        let legacyID = try primary.scalar("SELECT legacyID FROM state WHERE id=1")
        if let legacy {
            // A concurrent 2.0.4 writer may have committed privacy work since
            // the initiating actor last checked the original reference.
            guard try HealthStore.attach(legacy, to: primary, prepareLog: false) == legacyID,
                  try primary.scalar("PRAGMA legacy.quick_check(1)") == "ok" else {
                throw StorageError.backupFailed
            }
            try Task.checkCancellation()
            let report = try HealthStore.reviewLegacy(primary)
            if try primary.scalar("SELECT 1 FROM main.sqlite_schema WHERE name='legacyRegistry'") != nil,
               try primary.bytes("SELECT digest FROM main.legacyRegistry") != report.registry {
                throw LegacyUpgradeIssue(.changedRegistry)
            }
        } else if legacyID != nil { throw StorageError.backupFailed }
    }
}

/// Private evidence from a verified automatic backup. Only compare file
/// metadata when deciding to skip a save. Never use it to authorize a restore.
struct BackupEvidence: Sendable {
    let legacyHash: Data?
    let members: [Int64]

    static func stamp(_ directory: URL, legacy: Bool) throws -> [Int64] {
        var result = [Int64]()
        for name in ["manifest.json", "noop.sqlite"] + (legacy ? ["whoop.sqlite"] : []) {
            let file = directory.appending(path: name)
            try Archive.checkFile(file)
            var info = stat()
            guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                throw StorageError.backupFailed
            }
            result += [Int64(bitPattern: info.st_ino), info.st_size, Int64(info.st_mtimespec.tv_sec),
                       Int64(info.st_mtimespec.tv_nsec), Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec)]
        }
        return result
    }
}

private struct DamagedClone: Error {}

extension HealthStore {
    /// Explicit user backup/export only. Never called automatically by migration or on launch.
    /// Uses the SQLite online backup API, so committed WAL rows are included.
    public func backup(to directory: URL) async throws {
        _ = try await snapshot(to: directory, reuse: nil, automatic: false)
    }

    func snapshot(to directory: URL, reuse: (url: URL, digest: Data)?, automatic: Bool) async throws -> BackupEvidence {
        try checkReference()
        _ = try db.raw()
        let sources = ArchiveFiles(database: file, legacy: legacy)
        let id = storeID
        let work = Task.detached(priority: .utility) {
            func publish(reusing reuse: (url: URL, digest: Data)?) throws -> BackupEvidence {
                try Archive.stage(directory) { temp in
                    var digest: Data?
                    #if os(iOS)
                    if automatic {
                        // An automatic backup is local-only and inherits complete file protection.
                        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: temp.path)
                        var temp = temp
                        var values = URLResourceValues()
                        values.isExcludedFromBackup = true
                        try temp.setResourceValues(values)
                    }
                    #endif
                    let files = Archive.files(temp, legacy: sources.legacy != nil)
                    try Archive.copyDatabase(from: sources.database, to: files.database)
                    if let legacy = sources.legacy, let target = files.legacy {
                        if let reuse, clonefile(reuse.url.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0 {
                            // Authenticate the clone against the digest kept privately in this library,
                            // never against a manifest from the destination chosen in Files.
                            digest = reuse.digest
                        } else {
                            try Archive.copyDatabase(from: legacy, to: target)
                        }
                    }
                    let manifest = try Archive(id: id, files: files, priorLegacyHash: digest)
                    let encodedManifest = try encoded(manifest)
                    let file = temp.appendingPathComponent("manifest.json")
                    try encodedManifest.write(to: file, options: .withoutOverwriting)
                    let members = automatic ? try BackupEvidence.stamp(temp, legacy: files.legacy != nil) : []
                    try manifest.validate(files, reusedLegacy: digest != nil)
                    if automatic, try BackupEvidence.stamp(temp, legacy: files.legacy != nil) != members {
                        throw StorageError.backupFailed
                    }
                    try Archive.checkFile(file)
                    guard try file.resourceValues(forKeys: [.fileSizeKey]).fileSize == encodedManifest.count,
                          try Data(contentsOf: file) == encodedManifest else { throw StorageError.backupFailed }
                    return BackupEvidence(legacyHash: manifest.legacyHash, members: members)
                }
            }
            do { return try publish(reusing: reuse) }
            catch is DamagedClone {
                // A damaged or concurrently replaced prior file cannot poison
                // future backups. Only the unpublished staging directory was removed.
                try Task.checkCancellation()
                return try publish(reusing: nil)
            }
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// Always restore to an entirely new location. The caller controls selection of the verified pair.
    public static func restoreBackup(from directory: URL, to destination: URL) async throws -> ArchiveFiles {
        try await restoreBackup(from: directory, to: destination, selecting: false)
    }

    static func restoreBackup(from directory: URL, to destination: URL, selecting: Bool) async throws -> ArchiveFiles {
        let work = Task.detached(priority: .utility) {
            let manifest = try Archive.load(directory)
            let files = Archive.files(directory, legacy: manifest.legacyHash != nil)
            try Archive.stage(destination) { temp in
                let target = Archive.files(temp, legacy: files.legacy != nil)
                for pair in [(files.database, target.database), (files.legacy, target.legacy)] {
                    guard let source = pair.0, let url = pair.1 else { continue }
                    try Archive.checkFile(source)
                    try FileManager.default.copyItem(at: source, to: url)
                }
                try manifest.validate(target)
                // A pre-restore asynchronous callback must not be accepted by the restored generation.
                let restored = try Database(target.database)
                try Self.prepareRestoredLibrary(restored, selecting: selecting)
                restored.close()
            }
            return Archive.files(destination, legacy: files.legacy != nil)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    /// A 2.0.4 online backup is a self-contained rollback-journal SQLite snapshot.
    /// Refuse detached live databases, WAL sidecars, and partially extracted files.
    static func stageLegacySnapshot(from original: URL, to destination: URL) async throws -> ArchiveFiles {
        let work = Task.detached(priority: .utility) {
            try Archive.checkFile(original)
            try Archive.stage(destination) { temp in
                let copy = temp.appending(path: "whoop.sqlite")
                try FileManager.default.copyItem(at: original, to: copy)
                try Archive.checkFile(copy)
                let db = try Database(copy, readOnly: true)
                guard try db.scalar("PRAGMA journal_mode") == "delete",
                      try db.scalar("PRAGMA quick_check(1)") == "ok" else { throw StorageError.backupFailed }
            }
            return Archive.files(destination, legacy: true)
        }
        return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
    }

    public static func verifyBackup(at directory: URL) async throws {
        let manifest = try Archive.load(directory)
        try manifest.validate(Archive.files(directory, legacy: manifest.legacyHash != nil))
    }
}

private struct Archive: Codable {
    let version: Int
    let storeID: String
    let hash: Data
    let legacyHash: Data?

    init(id: String, files: ArchiveFiles, priorLegacyHash: Data?) throws {
        version = 1
        storeID = id
        hash = try Self.digest(files.database)
        legacyHash = try priorLegacyHash ?? files.legacy.map { try Self.digest($0) }
    }

    static func files(_ folder: URL, legacy: Bool) -> ArchiveFiles {
        ArchiveFiles(database: folder.appendingPathComponent("noop.sqlite"),
                     legacy: legacy ? folder.appendingPathComponent("whoop.sqlite") : nil)
    }

    static func load(_ directory: URL) throws -> Archive {
        let file = directory.appendingPathComponent("manifest.json")
        try checkFile(file)
        guard (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? .max) <= 4_096 else {
            throw StorageError.backupFailed
        }
        return try JSONDecoder().decode(Archive.self, from: Data(contentsOf: file))
    }

    static func checkFile(_ file: URL) throws {
        let attrs = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard file.isFileURL, attrs.isRegularFile == true, attrs.isSymbolicLink == false,
              !["-wal", "-shm", "-journal"].contains(where: { FileManager.default.fileExists(atPath: file.path + $0) })
        else { throw StorageError.backupFailed }
    }

    static func digest(_ file: URL) throws -> Data {
        try checkFile(file)
        var state = SHA256()
        let stream = try FileHandle(forReadingFrom: file)
        defer { try? stream.close() }
        while let bytes = try stream.read(upToCount: 1 << 20), !bytes.isEmpty {
            try Task.checkCancellation()
            state.update(data: bytes)
        }
        return Data(state.finalize())
    }

    func validate(_ files: ArchiveFiles, reusedLegacy: Bool = false) throws {
        guard version == 1, UUID(uuidString: storeID) != nil, try Self.digest(files.database) == hash else {
            throw StorageError.backupFailed
        }
        if reusedLegacy {
            guard let legacy = files.legacy, (try? Self.digest(legacy)) == legacyHash else { throw DamagedClone() }
        } else if try files.legacy.map({ try Self.digest($0) }) != legacyHash {
            throw StorageError.backupFailed
        }
        try files.verifyContents(expected: storeID, requireActiveSource: false)
    }

    static func stage<Result>(_ destination: URL, _ work: (URL) throws -> Result) throws -> Result {
        let fm = FileManager.default
        guard destination.isFileURL, !fm.fileExists(atPath: destination.path) else { throw StorageError.backupFailed }
        let root = destination.deletingLastPathComponent()
        let temp = root.appendingPathComponent(".noop-" + UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temp) }
        let result = try work(temp)
        try Task.checkCancellation()
        try fm.moveItem(at: temp, to: destination)
        return result
    }

    static func copyDatabase(from source: URL, to output: URL) throws {
        let reader = try Database(source, readOnly: true)
        let writer = try Database(output)
        try reader.exec("BEGIN DEFERRED")
        guard let operation = sqlite3_backup_init(try writer.raw(), "main", try reader.raw(), "main") else {
            throw StorageError.backupFailed
        }
        let result: Int32
        do {
            defer { sqlite3_backup_finish(operation) }
            while true {
                try Task.checkCancellation()
                let code = sqlite3_backup_step(operation, 256)
                if code != SQLITE_OK { result = code; break }
            }
        }
        guard result == SQLITE_DONE, sqlite3_errcode(try writer.raw()) == SQLITE_OK,
              try writer.scalar("PRAGMA journal_mode=DELETE") == "delete" else { throw StorageError.backupFailed }
        writer.close()
        // Apple SQLite can leave a stale, data-free WAL index after switching the copy to DELETE.
        let scratch = URL(fileURLWithPath: output.path + "-shm")
        if FileManager.default.fileExists(atPath: scratch.path) { try FileManager.default.removeItem(at: scratch) }
    }
}
