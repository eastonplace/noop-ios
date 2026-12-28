import Foundation

/// Captured before computing a user-requested historical preview. It grants
/// no authority to advance analysis, edit imports or replace existing scores.
@_spi(Scoring) public struct HistoryFence: Sendable {
    public let revision: Int64
    fileprivate let token: SourceToken
    fileprivate let sequence, dayCount: Int64
    fileprivate let from, to: Date
}

extension HealthStore {
    private func lastReceiptSequence() throws -> Int64 {
        let row = try db.rows("SELECT seq FROM sqlite_sequence WHERE name='receipt'")
        guard try row.next() else { return 0 }
        guard row.int(0) >= 0 else { throw StorageError.invalidDatabase }
        return row.int(0)
    }

    // Another partial review can add a previously missing baseline day without
    // moving editRevision. Bound this indexed count to the 42-day dependency
    // window plus padding for local midnight, clock changes and offset extremes.
    private func historyCount(_ token: SourceToken, from: Date, to: Date) throws -> Int64 {
        let row = try db.rows("""
            SELECT count(*) FROM day WHERE source=?
            AND day BETWEEN date(?,'unixepoch','-46 days') AND date(?,'unixepoch','+2 days')
            """, [.text(token.id), .number(from.unix), .number(to.unix)])
        guard try row.next() else { throw StorageError.invalidDatabase }
        return row.int(0)
    }

    @_spi(Scoring) public func historyFence(for token: SourceToken, from: Date, to: Date) throws -> HistoryFence {
        guard !isIsolated else { throw StorageError.protectedRecord }
        try window(from, to)
        guard to.timeIntervalSince(from) <= 12 * 86400 else { throw StorageError.invalid("history window") }
        guard try currentToken() == token else { throw StorageError.staleSource }
        return try HistoryFence(revision: editRevision(source: token.id), token: token,
                                sequence: lastReceiptSequence(), dayCount: historyCount(token, from: from, to: to),
                                from: from, to: to)
    }

    /// A v62 importer can save a score in metricSeries without a dailyMetric row.
    /// Zero is still a score. Check both the strap and its verified legacy aliases.
    @_spi(Scoring) public func hasLegacyScore(_ day: String, for token: SourceToken) throws -> Bool {
        try dayKey(day)
        guard try currentToken() == token else { throw StorageError.staleSource }
        return try protectsLegacyDay(day, source: token.id)
    }

    /// On explicit confirmation only. Late samples invalidate the preview,
    /// but an unrelated live pulse shouldn't make confirmation impossible.
    @_spi(Scoring) public func insertMissingHistory(_ summaries: [DaySummary], before adoption: String,
                                                  expecting fence: HistoryFence, for token: SourceToken) throws {
        guard !isIsolated else { throw StorageError.protectedRecord }
        guard fence.token == token else { throw StorageError.staleSource }
        try dayKey(adoption)
        guard (1...7).contains(summaries.count), let first = summaries.first,
              first.model.hasPrefix("noop3"), let name = first.timeZoneID, let zone = TimeZone(identifier: name),
              Set(summaries.map(\.day)).count == summaries.count else { throw StorageError.invalid("reviewed days") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        try write(token) {
            guard try editRevision(source: token.id) == fence.revision else { throw StorageError.concurrentChange }
            let added = try lastReceiptSequence() - fence.sequence
            if added != 0 {
                // AUTOINCREMENT survives pruning. Any gap means a missing receipt
                // could have overlapped, so require another preview.
                let safe = try db.rows("""
                    SELECT count(*) FROM receipt WHERE seq>? AND
                        (source<>? OR lastTs<? OR firstTs>=?)
                    """, [.integer(fence.sequence), .text(token.id), .number(fence.from.unix), .number(fence.to.unix)])
                guard try safe.next(), safe.int(0) == added else { throw StorageError.concurrentChange }
            }
            for row in summaries {
                try Task.checkCancellation()
                try dayKey(row.day)
                let parts = row.day.split(separator: "-").compactMap { Int($0) }
                guard row.day < adoption, row.model == first.model, row.timeZoneID == name,
                      row.metrics["reviewedHistory"] == 1,
                      let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                      let bounds = calendar.dateInterval(of: .day, for: day),
                      bounds.start.addingTimeInterval(-18 * 3600) >= fence.from, bounds.end <= fence.to else { throw StorageError.invalid("reviewed day") }
                guard try !hasLegacyScore(row.day, for: token),
                      try db.scalar("SELECT 1 FROM day WHERE source=? AND day=?",
                                    [.text(token.id), .text(row.day)]) == nil else { throw StorageError.protectedRecord }
                try writeDay(row, token, true)
            }
            guard try historyCount(token, from: fence.from, to: fence.to) == fence.dayCount + Int64(summaries.count)
            else { throw StorageError.concurrentChange }
        }
    }
}
