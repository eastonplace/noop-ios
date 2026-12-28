import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

public extension SourceSession {
    /// An optional prompt uses exactly the same source, baseline and dismissal rules as Today.
    func hasOvernightShift(date: Date, reset: Date?) async throws -> Bool {
        try await check()
        let clock = DayClock()
        let end = clock.start(of: date)
        guard clock.key(end) == clock.key(.now) else { return false }
        let rows = try await store.days(from: clock.key(clock.shifted(end, by: -30)), through: clock.key(end), source: id)
        return try await OvernightPattern.load(self, scopedRows: rows.filter { $0.sourceID == id },
                                               date: end, clock: clock, reset: reset)?.showOnToday == true
    }
}

/// A descriptive comparison of saved WHOOP nights. It never changes a score.
/// Like Heads-Up, hold out one night between the prior 28 dates and the two being
/// compared. Require both recent nights and a fresh baseline for *each* field.
/// Median and scaled MAD keep a single extreme night from setting the threshold.
struct OvernightPattern: Sendable {
    struct Signal: Identifiable, Sendable {
        let id: Measure
        let latest, previous: Double?
        let count: Int
        let stale: Bool
        let center, boundary: Double?

        var mean: Double? {
            guard let latest, let previous else { return nil }
            return (latest + previous) / 2
        }
        var comparable: Bool { mean != nil && boundary != nil }
        var shifted: Bool {
            guard let mean, let latest, let boundary else { return false }
            return id == .hrv ? max(latest, mean) < boundary : min(latest, mean) > boundary
        }

        init(_ field: Measure, nights: [DaySummary?], range: ClosedRange<Double>, floor: Double) {
            id = field
            func reading(_ row: DaySummary?) -> Double? {
                guard let value = row?.read(field), range.contains(value) else { return nil }
                return value
            }
            latest = reading(nights[0])
            previous = reading(nights[1])
            let window = nights.dropFirst(3).map(reading)
            let values = window.compactMap { $0 }
            count = values.count
            stale = count >= 14 && !window.prefix(12).contains { $0 != nil } // newest is over 14 days old
            guard count >= 14, !stale else {
                center = nil
                boundary = nil
                return
            }
            func median(_ array: [Double]) -> Double {
                let sorted = array.sorted(), count = array.count
                return (sorted[(count - 1) / 2] + sorted[count / 2]) / 2
            }
            let middle = median(values)
            let spread = max(floor, 1.4826 * median(values.map { abs($0 - middle) }))
            center = middle
            // Temperature is already a deviation. Never flag a negative or
            // near-zero value even when a prior window was unusually cool.
            let limit = middle + (field == .hrv ? -2 : 2) * spread
            boundary = field == .temperature ? max(0.6, limit) : limit
        }
    }

    static func supports(_ source: Source) -> Bool {
        source.brand.uppercased() == "WHOOP" && ["liveBLE", "historyBLE"].contains(source.kind)
            && !source.archived && source.id != "apple-health" && !source.id.hasSuffix("-noop")
    }

    static func load(_ session: SourceSession, scopedRows: [DaySummary], date: Date,
                     clock: DayClock, reset: Date?, now: Date = Date()) async throws -> Self? {
        try await session.check()
        guard supports(session.source) else { return nil }
        let cutoff = clock.key(clock.shifted(date, by: -31))
        let hidden = Set(try await session.store.blobIDs(namespace: "sleep.dismissed", source: session.id,
                                                         after: cutoff, limit: 31))
        let rows = scopedRows.filter { $0.day > cutoff && !hidden.contains($0.day) }
        let result = Self(rows: rows, date: date, clock: clock, reset: reset, now: now, token: session.token)
        try await session.check()
        return result
    }

    func journal(_ session: SourceSession) async throws -> [String] {
        guard token == session.token else { throw StorageError.staleSource }
        try await session.check()
        let entries = try await session.store.journals(from: wakeKeys.lowerBound, through: wakeKeys.upperBound,
                                                       source: session.id)
        try await session.check()
        return context(entries)
    }

    private let token: SourceToken?
    let date: Date
    let wakeKeys: ClosedRange<String>
    let signals: [Signal]
    let isToday: Bool
    var comparable: Int { signals.filter(\.comparable).count }
    var shifted: Int { signals.filter(\.shifted).count }
    var corroborated: Bool {
        shifted >= 2 && signals.contains { ($0.id == .hrv || $0.id == .restingHR) && $0.shifted }
    }
    var showOnToday: Bool { isToday && corroborated }

    /// Rows must come from one store.days read scoped to the active WHOOP.
    init(rows: [DaySummary], date: Date, clock: DayClock, reset: Date?, now: Date = Date(), token: SourceToken? = nil) {
        self.token = token
        let start = clock.start(of: date)
        self.date = start
        isToday = start == clock.start(of: now)
        let key = clock.key(start), today = clock.key(now)
        wakeKeys = clock.key(clock.shifted(start, by: -1))...key
        let first = clock.key(max(reset.map { clock.start(of: $0) } ?? .distantPast, clock.shifted(start, by: -30)))
        var unique = [String: DaySummary]()
        var duplicates = Set<String>()
        for row in rows where row.day >= first && row.day <= key && row.day <= today {
            guard row.model == "2.0.4" || row.model.hasPrefix("noop3.") || row.model == "simulator" else { continue }
            guard let minutes = row.totalSleepMin, (180...960).contains(minutes) else { continue }
            if let wake = row.metrics["wake"] {
                guard wake.isFinite, wake > 0, wake <= now.timeIntervalSince1970,
                      clock.key(Date(timeIntervalSince1970: wake)) == row.day else { continue }
            }
            if unique.updateValue(row, forKey: row.day) != nil { duplicates.insert(row.day) }
        }
        for duplicate in duplicates { unique[duplicate] = nil }
        let nights = (0...30).map { unique[clock.key(clock.shifted(start, by: -$0))] }
        signals = [
            Signal(.restingHR, nights: nights, range: 30...120, floor: 2 * 1.253),
            Signal(.hrv, nights: nights, range: 5...250, floor: 5 * 1.253),
            Signal(.respiratoryRate, nights: nights, range: 4...40, floor: 0.5 * 1.253),
            Signal(.temperature, nights: nights, range: -5...5, floor: 0.3)
        ]
    }

    /// Exact canonical keys only. Avoid classifying arbitrary notes, negated
    /// questions ("avoided alcohol") or metadata as affirmative answers.
    func context(_ entries: [JournalEntry]) -> [String] {
        let fields = [
            ("Did you drink any alcohol?", "Alcohol"), ("Did you feel stressed?", "Stress"),
            ("Did you use a sauna?", "Sauna"), ("Did you feel sick or ill?", "Feeling unwell"),
            ("Did you have a late workout?", "Late workout"), ("Did you travel?", "Travel")
        ]
        return fields.compactMap { key, label in
            entries.contains { wakeKeys.contains($0.day) && $0.answers[key]?.yes == true } ? label : nil
        }
    }
}
