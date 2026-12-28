import Foundation

/// Immutable, source-bound review. Disabled snapshots reveal no dates or counts.
/// Data survives a library backup, but the access grant is dropped on restore.
public struct CycleHistory: Sendable {
    public enum Change: Sendable {
        case enable, disable, add(String), edit(String, String), remove(String), clear
    }

    public var enabled: Bool { grant != nil }
    public let starts: [String]
    public let hasEarlierCopy: Bool
    fileprivate let owner: SourceToken
    fileprivate let grant: Data?
    fileprivate let saved: Data?
}

extension HealthStore {
    // "review" is a portable, per-source user-data namespace. The separate
    // access grant is intentionally outside the restored namespace allowlist.
    private static let cycleID = "cycle.starts.v1"

    public func cycleHistory(for token: SourceToken) throws -> CycleHistory {
        guard try currentToken() == token else { throw StorageError.staleSource }
        guard !isIsolated, let source = try activeSource(), source.id == token.id,
              source.brand.uppercased() == "WHOOP", ["liveBLE", "historyBLE"].contains(source.kind),
              try (source.kind == "liveBLE" && source.peripheralID != nil) || hasLegacySource(token.id)
        else { throw StorageError.protectedRecord }
        let grant = try blob(namespace: "cycle.access", id: Self.cycleID, source: token.id)
        guard let grant else {
            return CycleHistory(starts: [], hasEarlierCopy: false, owner: token, grant: nil, saved: nil)
        }
        guard grant.count == 16 else { throw StorageError.invalidDatabase }
        let saved = try blob(namespace: "review", id: Self.cycleID, source: token.id)
        let prior = try earlierCycleStarts(token, checkingOnly: saved != nil)
        let days = try saved.map { try JSONDecoder().decode([String].self, from: $0) } ?? prior
        guard days.count <= 40_000, days == Set(days).sorted() else { throw StorageError.invalidDatabase }
        for day in days { try dayKey(day) }
        return CycleHistory(starts: days, hasEarlierCopy: !prior.isEmpty, owner: token, grant: grant, saved: saved)
    }

    /// The v62 source was shared and had no strap foreign key. A single
    /// matching active WHOOP is required. Never guess among multiple owners.
    private func earlierCycleStarts(_ token: SourceToken, checkingOnly: Bool) throws -> [String] {
        guard try ownsSharedLegacy(token.id),
              try db.scalar("""
              SELECT 1 FROM legacy.pairedDevice WHERE id='noop-cycle'
                 OR (upper(brand)='WHOOP' AND id<>?) LIMIT 1
              """, [.text(token.id)]) == nil else { return [] }
        let rows = try db.rows("""
            SELECT day FROM legacy.metricSeries
            WHERE deviceId='noop-cycle' AND key='period_start'
              AND typeof(value) IN ('integer','real') AND value>=1
            ORDER BY day LIMIT ?
            """, [.integer(checkingOnly ? 1 : 40_001)])
        var result = [String]()
        while try rows.next() {
            guard let day = rows.string(0) else { throw StorageError.invalidDatabase }
            result.append(day)
        }
        return result
    }

    /// Never touches the sensor ledger, analysis cursor, or score history.
    public func changeCycle(_ action: CycleHistory.Change, reviewing prior: CycleHistory,
                            through today: String, for token: SourceToken) throws -> CycleHistory {
        try write(token) {
            guard prior.owner == token else { throw StorageError.staleSource }
            let current = try cycleHistory(for: token)
            guard prior.grant == current.grant, prior.saved == current.saved,
                  prior.starts == current.starts else { throw StorageError.concurrentChange }
            let id = Self.cycleID
            var days = Set(current.starts)
            func add(_ key: String) throws {
                try dayKey(today)
                try dayKey(key)
                guard key <= today, days.insert(key).inserted else { throw StorageError.invalid("period start") }
            }
            func remove(_ key: String) throws {
                guard days.remove(key) != nil else { throw StorageError.concurrentChange }
            }
            switch action {
            case .enable:
                guard !current.enabled else { throw StorageError.concurrentChange }
                let nonce = withUnsafeBytes(of: UUID().uuid) { Data($0) }
                try update([.init(namespace: "cycle.access", id: id, data: nonce)], token)
            case .disable:
                try update([.init(namespace: "cycle.access", id: id, data: nil)], token)
            case .add(let day): try add(day)
            case .edit(let old, let new): try remove(old); try add(new)
            case .remove(let day): try remove(day)
            case .clear: days.removeAll()
            }
            if days != Set(current.starts) {
                guard current.enabled else { throw StorageError.protectedRecord }
                // [] masks an immutable v62 copy. Otherwise delete the row.
                let data = days.isEmpty && !current.hasEarlierCopy ? nil : try encoded(days.sorted())
                try update([.init(namespace: "review", id: id, data: data)], token)
            }
            return try cycleHistory(for: token)
        }
    }
}
