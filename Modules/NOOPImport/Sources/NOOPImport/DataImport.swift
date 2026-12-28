import CryptoKit
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining

public enum ImportIssue: Error, Equatable, LocalizedError {
    case unsupported, malformed, bounds, noRows, checksum, duplicate, tooMany, encrypted, noDestination
    case trainingArchive
    public var errorDescription: String? {
        switch self {
        case .unsupported: "Choose WHOOP CSV or ZIP, Hevy CSV, Liftosaur JSON, FIT, GPX, TCX or Apple Health export.xml."
        case .malformed: "The file is incomplete or has invalid dates, records or units."
        case .bounds: "The file exceeds the import limits. Choose a smaller file."
        case .noRows: "No supported historical records were found."
        case .checksum: "The file failed its integrity check."
        case .duplicate: "Several records have the same key with conflicting values."
        case .tooMany: "Too many records. Choose a smaller date range."
        case .encrypted: "Encrypted ZIP files are unsupported. Choose a CSV instead."
        case .noDestination: "Choose a writable folder in Files."
        case .trainingArchive: "NOOP couldn’t read the saved training history. Your library is unchanged. Try another backup."
        }
    }
}

enum RestoreCheck {
    static func training(_ store: HealthStore) async throws {
        guard let session = try await SourceSession.current(in: store) else { throw StorageError.staleSource }
        do {
            try await TrainingArchive.validateRestore(
                load: { try await session.data(in: "training", for: $0) },
                legacy: { try await store.legacyLiftState(source: session.id) }
            )
        } catch is CancellationError { throw CancellationError() }
        catch { throw ImportIssue.trainingArchive }
    }
}

public enum ImportCategory: String, CaseIterable, Hashable, Sendable {
    case scores = "Daily scores", sleep = "Sleep", workouts = "Workouts", journal = "Journal", health = "Apple Health totals"
}

public struct ImportPreview: Sendable {
    public let origin: String
    public let skipped: Int
    public let dateSpan: ClosedRange<String>?
    public let source: SourceToken
    let digest: String
    var history: ImportedHistory

    public func count(_ scope: ImportCategory) -> Int {
        switch scope {
        case .scores: history.summaries.count
        case .sleep: history.sleep.count
        case .workouts: history.workouts.count
        case .journal: history.journal.count
        case .health: history.healthTotals.count
        }
    }

    public var available: Set<ImportCategory> { Set(ImportCategory.allCases.filter { count($0) > 0 }) }

    /// The preview retains the exact parsed records. Confirmation never reopens a changed provider URL.
    public func apply(_ selected: Set<ImportCategory>, in session: SourceSession) async throws -> ImportReceipt {
        guard !session.store.isIsolated, source == session.token else { throw StorageError.staleSource }
        let scopes = selected.intersection(available)
        guard !scopes.isEmpty else { throw ImportIssue.noRows }
        var rows = history
        if !scopes.contains(.scores) { rows.summaries = [] }
        if !scopes.contains(.sleep) { rows.sleep = [] }
        if !scopes.contains(.workouts) { rows.workouts = [] }
        if !scopes.contains(.journal) { rows.journal = [] }
        if !scopes.contains(.health) { rows.healthTotals = [:] }
        let key = digest + "-" + scopes.map(\.rawValue).sorted().joined(separator: "-")
        return try await session.store.importHistory(rows, origin: origin, fingerprint: key, for: source)
    }
}

struct Parsed {
    let origin: String
    var skipped = 0
    var history = ImportedHistory()
}

public enum DataImport {
    public static func preview(_ file: URL, for session: SourceSession, asOf now: Date = Date()) async throws -> ImportPreview {
        guard !session.store.isIsolated else { throw StorageError.staleSource }
        try await session.check()
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        let kind = file.pathExtension.lowercased()
        let maximum = kind == "xml" ? 8 << 30 : kind == "zip" ? 48 << 20 : 24 << 20
        guard file.isFileURL, attributes.isRegularFile == true, attributes.isSymbolicLink != true,
              let size = attributes.fileSize, (1...maximum).contains(size) else { throw ImportIssue.bounds }
        let parsed: Parsed
        let digest: String
        if kind == "xml" {
            (parsed, digest) = try HealthXML.read(file, size: size, now: now)
        } else {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            guard let bytes = try handle.read(upToCount: size + 1), bytes.count == size else { throw ImportIssue.malformed }
            digest = bytes.contentID
            switch kind {
            case "csv":
                do { parsed = try WhoopCSV.parse([bytes], now: now) }
                catch ImportIssue.unsupported { parsed = try LiftHistory.hevy(bytes, now: now) }
            case "json": parsed = try LiftHistory.liftosaur(bytes, now: now)
            case "zip": parsed = try WhoopCSV.parse(WhoopZIP.files(bytes), now: now)
            case "gpx", "tcx": parsed = try TrackXML.read(bytes, kind: kind, now: now)
            case "fit": parsed = try FIT.read(bytes, now: now)
            default: throw ImportIssue.unsupported
            }
        }
        guard parsed.history.count > 0 else { throw ImportIssue.noRows }
        guard parsed.history.count <= 60_000 else { throw ImportIssue.tooMany }
        try await session.check()
        let history = parsed.history
        let clock = DayClock()
        var dates = history.summaries.map(\.day)
        dates.append(contentsOf: history.sleep.map(\.day))
        dates.append(contentsOf: history.workouts.map { clock.key($0.start) })
        dates.append(contentsOf: history.journal.map(\.day))
        dates.append(contentsOf: history.healthTotals.keys)
        let span = dates.min().flatMap { first in dates.max().map { first...$0 } }
        return ImportPreview(origin: parsed.origin, skipped: parsed.skipped, dateSpan: span, source: session.token,
                             digest: digest, history: parsed.history)
    }
}

func workoutID(_ sport: String, _ start: Date) -> UUID {
    let hash = SHA256.hash(data: Data("NOOP.import:\(start.timeIntervalSince1970.rounded()):\(sport.lowercased())".utf8))
    var bytes = Array(hash.prefix(16))
    bytes[6] = bytes[6] & 0x0f | 0x80
    bytes[8] = bytes[8] & 0x3f | 0x80
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
}
