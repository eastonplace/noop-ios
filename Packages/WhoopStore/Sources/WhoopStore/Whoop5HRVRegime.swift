import Foundation
import GRDB

extension WhoopStore {
    /// First plausible, labelled WHOOP 5 beat eligible for HRV. Legacy/realtime rows remain stored,
    /// but cannot establish the boundary between the old and verified-unit nightly baselines (#2583).
    public nonisolated func whoop5HRVRegimeStart(deviceId: String) async throws -> Int? {
        try await poolRead { db in
            guard try RRReadPolicy.scoringFamily(db: db, deviceId: deviceId) == .whoop5 else { return nil }
            // The (deviceId, source, ts) index can stop at the first valid row for each train.
            var starts: [Int] = []
            for source in ["whoop5_historical", "whoop5_standard_2a37"] {
                if let first = try Int.fetchOne(db, sql: """
                    SELECT ts FROM rrInterval
                    WHERE deviceId = ? AND source = ?
                      AND (tsSuspect IS NULL OR tsSuspect <> 1) AND rrMs BETWEEN 300 AND 2000
                    ORDER BY ts LIMIT 1
                    """, arguments: [deviceId, source]) {
                    starts.append(first)
                }
            }
            return starts.min()
        }
    }
}
