import Foundation
import WhoopStore

/// Selects the history for Charge without allowing old imports or later nights to anchor a score.
/// Adapts upstream #2666 to this fork's AN-01 rule: a day uses only nights strictly before it.
public enum ChargeBaselines {
    public static let windowDays = 21

    /// Activate each cutoff as of the target day before combining them. A later manual reset must not
    /// hide an earlier device-regime cutoff when a historical day is rescored (AN-01).
    public static func effectiveHRVEpoch(asOf day: String, manualEpoch: Double, regimeEpoch: Double) -> Double {
        guard let anchor = dayOrdinal(day), manualEpoch.isFinite, regimeEpoch.isFinite else { return .nan }
        let anchorEpoch = Double(anchor) * 86_400
        let manual = manualEpoch > 0 && anchorEpoch >= manualEpoch ? manualEpoch : 0
        let regime = regimeEpoch > 0 && anchorEpoch >= regimeEpoch ? regimeEpoch : 0
        return max(manual, regime)
    }

    /// Convert the first verified beat's local civil day into the UTC-midnight key convention used by
    /// the baseline fold. Use the offset on that date, including DST, rather than today's offset.
    public static func hrvRegimeEpoch(firstTimestamp: Int, calendar: Calendar) -> Double? {
        guard (-62_135_596_800...253_402_300_799).contains(firstTimestamp) else { return nil }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let parts = gregorian.dateComponents([.year, .month, .day],
                                            from: Date(timeIntervalSince1970: Double(firstTimestamp)))
        guard let year = parts.year, let month = parts.month, let day = parts.day,
              let ordinal = dayOrdinal(String(format: "%04d-%02d-%02d", year, month, day)) else { return nil }
        return Double(ordinal) * 86_400
    }

    public struct History: Equatable, Sendable {
        public let dayKeys: [String]
        public let values: [Double?]
        public let ownValidNights: Int
        public let importedNights: Int
        public let baseline: BaselineState
        public var seededByImport: Bool { importedNights > 0 }
    }

    /// Prepare each metric once per analysis pass. Window reads use a binary search and at most 21
    /// daily rows per source, including when a full-history repair visits thousands of days.
    public struct Series: Sendable {
        private struct Night: Sendable {
            let day: String
            let ordinal: Int
            let value: Double?
        }
        private let imported: [Night]
        private let own: [Night]

        public init(imported: [(day: String, value: Double?)], own: [(day: String, value: Double?)]) {
            func nights(_ rows: [(day: String, value: Double?)]) -> [Night] {
                var byDay: [String: Night] = [:]
                for row in rows {
                    guard let ordinal = ChargeBaselines.dayOrdinal(row.day) else { continue }
                    byDay[row.day] = Night(day: row.day, ordinal: ordinal, value: row.value)
                }
                return byDay.values.sorted { $0.day < $1.day }
            }
            self.imported = nights(imported)
            self.own = nights(own)
        }

        public func history(asOf day: String, cfg: MetricCfg, baselineEpoch: Double) -> History {
            let empty = History(dayKeys: [], values: [], ownValidNights: 0, importedNights: 0,
                                baseline: Baselines.foldHistory([], cfg: cfg))
            guard let anchor = ChargeBaselines.dayOrdinal(day), baselineEpoch.isFinite else { return empty }
            // A historical score before recalibration keeps its original side of the epoch (AN-01).
            // The epoch uses the same UTC-midnight day-key convention as Baselines.foldHistoryAsOf.
            let epoch = baselineEpoch > 0 && Double(anchor) * 86_400 >= baselineEpoch ? baselineEpoch : 0
            func window(_ rows: [Night]) -> [Night] {
                var lo = 0, hi = rows.count
                while lo < hi {
                    let mid = lo + (hi - lo) / 2
                    if rows[mid].ordinal < anchor { lo = mid + 1 } else { hi = mid }
                }
                let end = lo
                while lo > 0, anchor - rows[lo - 1].ordinal <= ChargeBaselines.windowDays { lo -= 1 }
                return rows[lo..<end].filter { epoch <= 0 || Double($0.ordinal) * 86_400 >= epoch }
            }

            let ownNights = window(own)
            let ownBaseline = Baselines.foldHistory(ownNights.map(\.value), cfg: cfg)
            let importedNights = ownBaseline.nValid >= Baselines.minNightsTrust ? [] : window(imported)
            guard !importedNights.isEmpty else {
                return History(dayKeys: ownNights.map(\.day), values: ownNights.map(\.value),
                               ownValidNights: ownBaseline.nValid, importedNights: 0, baseline: ownBaseline)
            }

            // During initial calibration an imported value wins a shared day. Its nil fields remain
            // open for measured values, matching the existing mergeNightlyIntoHistory contract.
            var merged = Dictionary(uniqueKeysWithValues: ownNights.map { ($0.day, $0) })
            for night in importedNights where night.value != nil || merged[night.day] == nil {
                merged[night.day] = night
            }
            let rows = merged.values.sorted { $0.day < $1.day }
            return History(dayKeys: rows.map(\.day), values: rows.map(\.value),
                           ownValidNights: ownBaseline.nValid, importedNights: importedNights.count,
                           baseline: Baselines.foldHistory(rows.map(\.value), cfg: cfg))
        }
    }

    public struct Resolved: Equatable, Sendable {
        public let hrvHistory: History
        public let restingHRHistory: History
        public let respHistory: History
        public var hrv: BaselineState { hrvHistory.baseline }
        public var restingHR: BaselineState { restingHRHistory.baseline }
        public var resp: BaselineState { respHistory.baseline }
    }

    public static func resolve(imported: [DailyMetric], own: [DailyMetric], asOf day: String,
                               hrvEpoch: Double, recoveryEpoch: Double, hrvRegimeEpoch: Double = 0) -> Resolved {
        func history(_ value: (DailyMetric) -> Double?, cfg: MetricCfg, epoch: Double) -> History {
            Series(imported: imported.map { ($0.day, value($0)) }, own: own.map { ($0.day, value($0)) })
                .history(asOf: day, cfg: cfg, baselineEpoch: epoch)
        }
        return Resolved(
            hrvHistory: history({ $0.avgHrv }, cfg: Baselines.hrvCfg,
                                epoch: effectiveHRVEpoch(asOf: day, manualEpoch: hrvEpoch, regimeEpoch: hrvRegimeEpoch)),
            restingHRHistory: history({ $0.restingHr.map(Double.init) }, cfg: Baselines.restingHRCfg,
                                      epoch: recoveryEpoch),
            respHistory: history({ $0.respRateBpm }, cfg: Baselines.respCfg, epoch: recoveryEpoch))
    }

    /// Gregorian civil-day arithmetic, independent of the phone's time zone and DST. Reject malformed
    /// persisted keys before sorting or ranking them, including dates Calendar would otherwise normalize.
    private static func dayOrdinal(_ key: String) -> Int? {
        let bytes = Array(key.utf8)
        guard bytes.count == 10, bytes[4] == 45, bytes[7] == 45,
              bytes.enumerated().allSatisfy({ $0.offset == 4 || $0.offset == 7 || (48...57).contains($0.element) })
        else { return nil }
        let year = Int(key.prefix(4))!, month = Int(key.dropFirst(5).prefix(2))!, day = Int(key.suffix(2))!
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1 else { return nil }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard day <= lengths[month - 1] else { return nil }
        // Days from civil, with 1970-01-01 as ordinal zero; integer-only and Gregorian throughout.
        let y = year - (month <= 2 ? 1 : 0)
        let era = y / 400
        let yoe = y - era * 400
        let m = month + (month > 2 ? -3 : 9)
        let doy = (153 * m + 2) / 5 + day - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }
}
