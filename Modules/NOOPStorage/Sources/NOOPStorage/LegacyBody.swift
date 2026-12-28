import Foundation

extension HealthStore {
    /// These rows belonged to the old installation, not to a sensor. Permit a
    /// local review only on its original, still bound active WHOOP profile.
    public func canReviewLegacyBody(for token: SourceToken) throws -> Bool {
        guard !restoredLibrary, !isIsolated, legacyUpgrade?.resolution == .unchanged,
              legacyUpgrade?.pairing == .remembered, try currentToken() == token,
              let source = try activeSource(), source.id == token.id, source.kind == "liveBLE",
              let peripheral = source.peripheralID, !source.archived, try !requiresReconnect()
        else { return false }
        return try db.scalar("""
            SELECT 1 FROM legacy.pairedDevice
             WHERE id=? AND status='active' AND upper(brand)='WHOOP' AND sourceKind='liveBLE'
               AND upper(peripheralId)=?
               AND NOT EXISTS (SELECT 1 FROM legacy.sourceTransitionJournal
                                WHERE mutationKind='deleteData' AND stage!='aborted')
            """, [.text(token.id), .text(peripheral.uuidString)]) != nil
    }

    /// Deliberately limited to one selected calendar date and four body series.
    /// No Health queries, grants, publication jobs or changes to user data.
    public func reviewLegacyBody(on day: String, for token: SourceToken) throws -> [String: Double] {
        try dayKey(day)
        guard try canReviewLegacyBody(for: token),
              try db.scalar("""
                SELECT 1 FROM legacy.dayOwnership WHERE day=? AND locked=1 AND deviceId!=? LIMIT 1
                """, [.text(day), .text(token.id)]) == nil
        else { throw StorageError.protectedRecord }
        let rows = try db.rows("""
            SELECT key,value FROM legacy.metricSeries
             WHERE deviceId='apple-health' AND day=? AND key IN ('weight','body_fat','lean_mass','bmi')
               AND typeof(value) IN ('real','integer') LIMIT 5
            """, [.text(day)])
        var values: [String: Double] = [:]
        while try rows.next() {
            guard let name = rows.string(0), let value = rows.number(1), value.isFinite,
                  values.updateValue(value, forKey: name) == nil else { throw StorageError.invalidDatabase }
        }
        try checkReference()
        return values
    }
}
