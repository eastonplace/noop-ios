import Foundation
import SQLite3

/// One per maintenance owner. No task, persisted watermark or retained store.
/// A fixed upper sequence lets each pass finish even while new pulses arrive.
public actor LiveReceiptCleanup {
    private weak var owner: HealthStore?
    private var generation: Int64?
    private var position = ReceiptPosition()
    private var running = false

    public init() {}

    @discardableResult public func run(on store: HealthStore, before cutoff: Date,
                                       for token: SourceToken) async throws -> Int {
        try await sweep(on: store, before: cutoff, for: token, slices: 96)
    }

    func sweep(on store: HealthStore, before cutoff: Date, for token: SourceToken, slices: Int) async throws -> Int {
        try Task.checkCancellation()
        guard !running else { return 0 }
        running = true
        defer { running = false }
        if owner !== store || generation != token.generation {
            owner = store
            generation = token.generation
            position = ReceiptPosition()
        }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(750))
        var deleted = 0
        for _ in 0..<slices {
            let result = try await store.cleanSlice(position, before: cutoff, for: token)
            deleted += result.deleted
            position = result.next
            try Task.checkCancellation()
            if position.after == 0 || ContinuousClock.now >= deadline { break }
            await Task.yield()
        }
        return deleted
    }
}

private struct ReceiptPosition: Sendable {
    var after: Int64 = 0
    var upper: Int64 = 0
}

extension HealthStore {
    /// Neither timestamps nor analysis status define an ordered prefix. Seek by
    /// rowid, skip gaps, and recheck all predicates inside the fenced write.
    fileprivate func cleanSlice(_ position: ReceiptPosition, before cutoff: Date,
                                for token: SourceToken) throws -> (next: ReceiptPosition, deleted: Int) {
        try Task.checkCancellation()
        guard try currentToken() == token else { throw StorageError.staleSource }
        var upper = position.upper
        if upper == 0 { upper = try db.scalar("SELECT max(seq) FROM receipt").flatMap(Int64.init) ?? 0 }
        let head = try db.scalar("SELECT seq FROM receipt WHERE seq>? AND seq<=? ORDER BY seq LIMIT 1",
                                 [.integer(position.after), .integer(upper)])
        guard let start = head.flatMap(Int64.init) else { return (ReceiptPosition(), 0) }
        let end = start + min(8191, upper - start)
        let eligible = """
            seq BETWEEN ? AND ? AND source=? AND scanned=1 AND lastTs<?
            AND raw IS NULL AND cursor IS NULL AND (id GLOB 'live.*' OR id GLOB 'battery.*')
            """
        func bounds(_ low: Int64, _ high: Int64) -> [Value] {
            [.integer(low), .integer(high), .text(token.id), .number(cutoff.unix)]
        }
        // The source/id index orders digests randomly. Force a contiguous
        // primary-key range even when virtually all rows are still retained.
        let first = try db.scalar("SELECT seq FROM receipt NOT INDEXED WHERE \(eligible) ORDER BY seq LIMIT 1",
                                bounds(start, end))
        var through = end
        var deleted = 0
        if let low = first.flatMap(Int64.init) {
            through = low + min(511, end - low)
            deleted = try write(token) {
                try Task.checkCancellation()
                try db.run("DELETE FROM receipt NOT INDEXED WHERE \(eligible)", bounds(low, through))
                return Int(sqlite3_changes(try db.raw()))
            }
        }
        let next = through == upper ? ReceiptPosition() : ReceiptPosition(after: through, upper: upper)
        return (next, deleted)
    }
}
