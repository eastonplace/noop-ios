import CryptoKit
import Foundation

public struct ImportBatch: Sendable, Identifiable, Equatable {
    public let id: String
    public let receipt: ImportReceipt
}

public struct ImportProvenance: Sendable {
    public let batch: ImportBatch
    public let category: String
    public let key: String
}

/// Keep the digest of exactly what was inserted, including the route or Lift payload.
/// This makes removing an import independent of any subsequent score calculation.
struct ImportRow {
    enum Kind: String {
        case score, sleep, workout, journal, health
        var table: String {
            switch self {
            case .score: "day"
            case .health: "blob"
            default: rawValue
            }
        }
        var predicate: String {
            switch self {
            case .score, .journal: "day=?"
            case .sleep: "start=?"
            case .workout: "id=?"
            case .health: "namespace='health' AND id=?"
            }
        }
    }

    let kind: Kind
    let key: String

    init(_ kind: Kind, _ key: String) {
        self.kind = kind
        self.key = key
    }

    func bindings(_ source: String) throws -> [Value] {
        if kind == .sleep {
            guard let value = Double(key), value.isFinite else { throw StorageError.invalidDatabase }
            return [.text(source), .number(value)]
        }
        return [.text(source), .text(key)]
    }

    func digest(_ db: Database, source: String) throws -> Data? {
        let args = try bindings(source)
        guard let body = try db.bytes("SELECT body FROM \(kind.table) WHERE source=? AND \(kind.predicate)", args)
        else { return nil }
        var hash = SHA256()
        hash.update(data: Data(SHA256.hash(data: body)))
        if kind == .workout, let data = try db.bytes("SELECT data FROM attachment WHERE source=? AND id=?", args) {
            hash.update(data: data)
        }
        return Data(hash.finalize())
    }
}

extension HealthStore {
    static let importSchema = """
            CREATE TABLE IF NOT EXISTS importRows(
                source TEXT REFERENCES source ON DELETE CASCADE, batch TEXT, kind TEXT, item TEXT,
                day TEXT, instant REAL, digest BLOB NOT NULL,
                PRIMARY KEY(source,batch,kind,item)
            ) WITHOUT ROWID
            """

    func startLedger() throws { try db.exec(Self.importSchema) }

    func remember(_ row: ImportRow, _ batch: String, _ source: String, timestamp: Date? = nil) throws {
        guard let digest = try row.digest(db, source: source) else { throw StorageError.invalidDatabase }
        try db.run("INSERT INTO importRows VALUES(?,?,?,?,?,?,?)",
                   [.text(source), .text(batch), .text(row.kind.rawValue), .text(row.key),
                    timestamp == nil ? .text(row.key) : .null, .optional(timestamp?.unix), .blob(digest)])
    }

    private func ledgerAvailable() throws -> Bool {
        try db.scalar("SELECT 1 FROM sqlite_schema WHERE name='importRows' AND type='table'") != nil
    }

    public func reversibleImports(source: String) throws -> [ImportBatch] {
        try checkReference()
        guard try ledgerAvailable() else { return [] }
        let rows = try db.rows("""
            SELECT id,body FROM blob WHERE source=? AND namespace='import.audit'
            AND EXISTS(SELECT 1 FROM importRows r WHERE r.source=blob.source AND r.batch=blob.id)
            """, [.text(source)])
        var batches = [ImportBatch]()
        while try rows.next() {
            guard let id = rows.string(0) else { throw StorageError.invalidDatabase }
            batches.append(try ImportBatch(id: id, receipt: rows.decoded(1)))
        }
        return batches.sorted { $0.receipt.date > $1.receipt.date }
    }

    /// Includes only records still present in their original form. Range end for instants is exclusive.
    public func provenance(source: String, from: String, through: String,
                           instants: DateInterval) throws -> [ImportProvenance] {
        try checkReference()
        guard try ledgerAvailable() else { return [] }
        let rows = try db.rows("""
            SELECT batch,kind,item,digest FROM importRows WHERE source=?
              AND (day BETWEEN ? AND ? OR (instant>=? AND instant<?)) LIMIT 60001
            """, [.text(source),.text(from),.text(through),.number(instants.start.unix),.number(instants.end.unix)])
        var result = [ImportProvenance]()
        var batch: ImportBatch?
        var count = 0
        while try rows.next() {
            try Task.checkCancellation()
            count += 1
            guard count <= 60_000, let id = rows.string(0), let kind = rows.string(1).flatMap(ImportRow.Kind.init),
                  let key = rows.string(2), let digest = rows.data(3) else { throw StorageError.invalidDatabase }
            guard try ImportRow(kind, key).digest(db, source: source) == digest else { continue }
            if batch?.id != id {
                guard let bytes = try blob(namespace: "import.audit", id: id, source: source) else {
                    throw StorageError.invalidDatabase
                }
                batch = try ImportBatch(id: id, receipt: JSONDecoder().decode(ImportReceipt.self, from: bytes))
            }
            if let batch { result.append(.init(batch: batch, category: kind.rawValue, key: key)) }
        }
        return result
    }

    /// Unchanged imported workouts removed from the authoritative store but
    /// possibly still cached in Train's timeline. Keep these until Train commits.
    public func removedImportWorkouts(for token: SourceToken) throws -> Set<UUID> {
        guard try currentToken() == token else { throw StorageError.staleSource }
        let rows = try db.rows("SELECT id FROM blob WHERE source=? AND namespace='import.removed'", [.text(token.id)])
        var result = Set<UUID>()
        while try rows.next() {
            try Task.checkCancellation()
            guard let id = rows.string(0).flatMap(UUID.init(uuidString:)) else { throw StorageError.invalidDatabase }
            result.insert(id)
        }
        return result
    }

    static let pendingImportKey = "training.import.pending.v1"

    /// Train echoes the nonce read before fetching workouts as an acknowledgement.
    /// Never consume a newer import or commit pages from an obsolete snapshot.
    public func reconcileRemovedWorkouts(_ changes: [BlobChange], expected: Set<UUID>, for token: SourceToken) throws {
        try write(token) {
            guard try removedImportWorkouts(for: token) == expected,
                  changes.allSatisfy({ $0.namespace == "training" }) else { throw StorageError.concurrentChange }
            if let ack = changes.first(where: { $0.id == Self.pendingImportKey }) {
                guard let nonce = ack.data,
                      try blob(namespace: "training", id: Self.pendingImportKey, source: token.id) == nonce,
                      changes.contains(where: { $0.id == "training.timeline.v1" && $0.data != nil })
                else { throw StorageError.concurrentChange }
                try update(changes.filter { $0.id != Self.pendingImportKey }, token)
                try update([.init(namespace: "training", id: Self.pendingImportKey, data: nil)], token)
            } else {
                try update(changes, token)
            }
            try db.run("DELETE FROM blob WHERE source=? AND namespace='import.removed'", [.text(token.id)])
        }
    }

    /// Call only after confirmation. Missing and edited rows (including tombstones) always survive.
    public func undoImport(_ batch: ImportBatch, for token: SourceToken) throws -> Int {
        try write(token) {
            guard try ledgerAvailable(),
                  let audit = try blob(namespace: "import.audit", id: batch.id, source: token.id),
                  try JSONDecoder().decode(ImportReceipt.self, from: audit) == batch.receipt,
                  (1...60_000).contains(batch.receipt.inserted) else { throw StorageError.concurrentChange }
            let args: [Value] = [.text(token.id),.text(batch.id)]
            let rows = try db.rows("SELECT kind,item,digest FROM importRows WHERE source=? AND batch=?", args)
            var count = 0, removed = 0
            var questions = Set<String>()
            while try rows.next() {
                try Task.checkCancellation()
                count += 1
                guard count <= batch.receipt.inserted, let kind = rows.string(0).flatMap(ImportRow.Kind.init),
                      let key = rows.string(1), let digest = rows.data(2) else { throw StorageError.invalidDatabase }
                let item = ImportRow(kind, key)
                guard try item.digest(db, source: token.id) == digest else { continue }
                let bindings = try item.bindings(token.id)
                if kind == .journal {
                    questions.formUnion(try journal(day: key, source: token.id).answers.keys)
                }
                if kind == .sleep || kind == .workout {
                    let times = try db.rows("SELECT start,end FROM \(kind.table) WHERE source=? AND \(kind.predicate)", bindings)
                    if try times.next(), let first = times.number(0), let last = times.number(1) {
                        try enqueueEdit(Date(timeIntervalSince1970: first), Date(timeIntervalSince1970: last), token)
                    }
                }
                switch kind {
                case .workout:
                    guard UUID(uuidString: key) != nil else { throw StorageError.invalidDatabase }
                    try update([.init(namespace: "import.removed", id: key, data: Data([1]))], token)
                case .score:
                    try enqueueDay(key, history: true, token)
                    try enqueueDay(key, history: false, token)
                case .health:
                    try enqueueDay(key, history: false, token)
                case .journal, .sleep: break
                }
                try db.run("DELETE FROM \(kind.table) WHERE source=? AND \(kind.predicate)", bindings)
                removed += 1
            }
            guard count == batch.receipt.inserted else { throw StorageError.concurrentChange }
            if !questions.isEmpty {
                let other = try db.rows("""
                    SELECT DISTINCT a.key FROM journal j, json_each(CAST(j.body AS TEXT),'$.answers') a WHERE j.source=?
                    """, [.text(token.id)])
                while try other.next() { if let name = other.string(0) { questions.remove(name) } }
                try update(questions.map { .init(namespace: "import.questions", id: $0, data: nil) }, token)
            }
            try Task.checkCancellation()
            try db.run("DELETE FROM importRows WHERE source=? AND batch=?", args)
            try update([.init(namespace: "import.audit", id: batch.id, data: nil)], token)
            try bump(token)
            return removed
        }
    }
}
