import Foundation

extension HealthStore {
    /// Deletions retain the original start but no end, so withhold unsolicited
    /// prompts for the whole local day. The sleep primary key is (source,start).
    @_spi(Scoring) public func hasSleepDeletion(from: Date, to: Date, for token: SourceToken) throws -> Bool {
        try window(from, to)
        guard to.timeIntervalSince(from) <= 26 * 3600 else { throw StorageError.invalid("nap day") }
        guard try currentToken() == token else { throw StorageError.staleSource }
        let row = try db.rows("""
            SELECT 1 FROM sleep
            WHERE source=? AND start>=? AND start<? AND body IS NULL LIMIT 1
            """, [.text(token.id), .number(from.unix), .number(to.unix)])
        return try row.next()
    }
}
