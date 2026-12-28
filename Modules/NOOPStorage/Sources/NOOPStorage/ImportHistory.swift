import Foundation

/// Preparsed, source-neutral archive. No pairing state, side effects, notification jobs or sensor receipts.
public struct ImportedHistory: Sendable {
    public var summaries: [DaySummary] = []
    public var sleep: [(day: String, night: StoredSleep)] = []
    public var workouts: [StoredWorkout] = []
    public var journal: [JournalEntry] = []
    public var healthTotals: [String: Data] = [:]
    public init() {}
    public var count: Int { summaries.count + sleep.count + workouts.count + journal.count + healthTotals.count }
}

public struct ImportReceipt: Codable, Sendable, Equatable {
    public let origin: String
    public let date: Date
    public let inserted: Int
    public let skipped: Int
    public let replay: Bool
}

extension HealthStore {
    /// A single transaction inserts gaps only. Replaying a file never resurrects deleted sessions.
    public func importHistory(_ history: ImportedHistory, origin: String, fingerprint: String,
                              for token: SourceToken) throws -> ImportReceipt {
        guard !isIsolated else { throw StorageError.protectedRecord }
        try key(origin)
        try key(fingerprint)
        guard (1...60_000).contains(history.count) else { throw StorageError.invalid("import count") }
        return try write(token) {
            if try blob(namespace: "import.audit", id: fingerprint, source: token.id) != nil {
                return ImportReceipt(origin: origin, date: Date(), inserted: 0, skipped: history.count, replay: true)
            }
            let source = Value.text(token.id)
            try startLedger()
            var added = 0
            for item in history.summaries {
                try Task.checkCancellation()
                guard item.model.hasPrefix("import.") else { throw StorageError.invalid("import model") }
                do {
                    guard try db.scalar("SELECT 1 FROM day WHERE source=? AND day=?", [source,.text(item.day)]) == nil else { continue }
                    try writeDay(item, token, true)
                    try enqueueDay(item.day, history: true, token)
                    try remember(.init(.score, item.day), fingerprint, token.id)
                    added += 1
                } catch StorageError.protectedRecord { continue }
            }
            for (day, night) in history.sleep {
                try Task.checkCancellation()
                try dayKey(day)
                guard !night.userEdited, night.origin == "nap" || night.origin.hasPrefix("import.") else {
                    throw StorageError.invalid("import sleep")
                }
                guard try blob(namespace: "sleep.dismissed", id: day, source: token.id) == nil,
                      try db.scalar("SELECT 1 FROM sleep WHERE source=? AND start=?",
                                    [source,.number(night.start.unix)]) == nil,
                      try sleep(from: night.start, to: night.end, source: token.id, limit: 1).isEmpty else { continue }
                try writeNight(night, token)
                try enqueueEdit(night.start, night.end, token)
                try remember(.init(.sleep, String(night.start.unix)), fingerprint, token.id, timestamp: night.end)
                added += 1
            }
            let beforeWorkouts = added
            for workout in history.workouts {
                try Task.checkCancellation()
                guard workout.origin.hasPrefix("import.") else { throw StorageError.invalid("import workout") }
                guard try db.scalar("SELECT 1 FROM workout WHERE source=? AND id=?",
                                    [source,.text(workout.id.uuidString)]) == nil,
                      try workouts(from: workout.start.addingTimeInterval(-1), to: workout.start.addingTimeInterval(1),
                                   source: token.id, includePayload: false, limit: 1).isEmpty else { continue }
                try writeWorkout(workout, token)
                try enqueueEdit(workout.start, workout.end, token)
                try remember(.init(.workout, workout.id.uuidString), fingerprint, token.id, timestamp: workout.start)
                added += 1
            }
            if added > beforeWorkouts {
                // A single source-bound nonce covers all unindexed imports, including
                // a crash between this commit and the app's Train refresh callback.
                try update([.init(namespace: "training", id: Self.pendingImportKey,
                                  data: Data(UUID().uuidString.utf8))], token)
            }
            var questions = Set<String>()
            for entry in history.journal {
                try Task.checkCancellation()
                guard try db.scalar("SELECT 1 FROM journal WHERE source=? AND day=?", [source,.text(entry.day)]) == nil,
                      try journal(day: entry.day, source: token.id) == JournalEntry(day: entry.day) else { continue }
                try writeEntry(entry, token)
                try remember(.init(.journal, entry.day), fingerprint, token.id)
                questions.formUnion(entry.answers.keys)
                added += 1
            }
            try update(questions.map { .init(namespace: "import.questions", id: $0, data: Data()) }, token)
            for (day, bytes) in history.healthTotals {
                try Task.checkCancellation()
                try dayKey(day)
                guard try blob(namespace: "health", id: day, source: token.id) == nil else { continue }
                try update([.init(namespace: "health", id: day, data: bytes)], token)
                try enqueueDay(day, history: false, token)
                try remember(.init(.health, day), fingerprint, token.id)
                added += 1
            }
            try Task.checkCancellation()
            let receipt = ImportReceipt(origin: origin, date: Date(), inserted: added, skipped: history.count - added, replay: false)
            try update([.init(namespace: "import.audit", id: fingerprint, data: try encoded(receipt))], token)
            if added > 0 { try bump(token) }
            return receipt
        }
    }
}
