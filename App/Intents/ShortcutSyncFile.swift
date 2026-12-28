import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage

enum ShortcutColumns: String, CaseIterable, Sendable {
    case heartRate, variability, steps, all

    var label: String {
        switch self {
        case .heartRate: "heart rate"
        case .variability: "HRV (RMSSD)"
        case .steps: "steps"
        case .all: "heart rate, HRV (RMSSD) and steps"
        }
    }
}

enum ShortcutExportError: Error, Equatable {
    case invalidRange, noSamples, ambiguousTime, tooDense, unavailable
}

/// NOOP interchange for Shortcuts. Each UTF-8 line contains rounded mean HR,
/// RMSSD in milliseconds, cumulative-counter step increments and the local
/// yyyy-MM-dd HH:mm start of a completed quarter hour. Empty values retain
/// their commas. No header or trailing newline.
///
/// No saved cursor, consent or file. Repeating an explicit time range retries
/// it even if a downstream action failed. For incremental reads set Start to
/// the previous successful End. Records outside complete windows stay private.
struct ShortcutSyncFile: Sendable {
    static let filename = "noop_sync.txt"
    private static let quarter = 900
    let start: Int
    let end: Int
    let clock: DayClock
    let fields: ShortcutColumns

    init(start: Date?, end: Date?, now: Date, clock: DayClock, fields: ShortcutColumns) throws {
        let nowSeconds = now.timeIntervalSince1970
        let until = (end ?? now).timeIntervalSince1970
        guard (900...32_503_680_000).contains(nowSeconds), (900...nowSeconds).contains(until) else {
            throw ShortcutExportError.invalidRange
        }
        let closed = Int(until) / Self.quarter * Self.quarter
        let earliest = max(0, nowSeconds - 7 * 86400)
        let from = start?.timeIntervalSince1970 ?? Double(closed - Self.quarter)
        guard from >= earliest, from < Double(closed) else { throw ShortcutExportError.invalidRange }
        let first = Int(ceil(from / Double(Self.quarter))) * Self.quarter
        guard first < closed else { throw ShortcutExportError.invalidRange }
        self.start = first
        self.end = closed
        self.clock = clock
        self.fields = fields
    }

    private func label(_ second: Int) -> String {
        let date = Date(timeIntervalSince1970: Double(second))
        let minute = clock.minute(date)
        return clock.key(date) + String(format: " %02d:%02d", minute / 60, minute % 60)
    }

    /// The text format has no UTC offset. Reject either copy of a repeated
    /// timestamp even if only one of the two windows contains a reading.
    private func exportLabel(_ second: Int) throws -> String {
        let instant = Date(timeIntervalSince1970: Double(second))
        let zone = clock.calendar.timeZone
        let offset = zone.secondsFromGMT(for: instant)
        for day in [-86_400.0, 86_400.0] {
            let other = zone.secondsFromGMT(for: instant.addingTimeInterval(day))
            guard offset != other else { continue }
            // Derive the actual offset change, including half-hour transitions.
            let candidate = instant.addingTimeInterval(Double(offset - other))
            if zone.secondsFromGMT(for: candidate) == other { throw ShortcutExportError.ambiguousTime }
        }
        return label(second)
    }

    var span: String { "\(label(start)) – \(label(end)) (\(clock.calendar.timeZone.identifier))" }

    /// Only the invocation that presents the prompt may obtain these bytes.
    /// The caller checks the current app session again before returning IntentFile.
    func export(from source: SourceSession, confirm: @MainActor () async throws -> Void,
                verify: @MainActor () async throws -> Void) async throws -> Data {
        try await verify()
        let legacy = try await source.store.hasLegacySource(source.id)
        guard source.source.brand.uppercased() == "WHOOP", source.id != "apple-health", !source.id.hasSuffix("-noop"),
              source.source.kind == "liveBLE" && source.source.peripheralID != nil ||
              legacy && ["liveBLE", "historyBLE"].contains(source.source.kind) else {
            throw ShortcutExportError.unavailable
        }
        func check() async throws {
            try await source.check()
            guard try await source.store.activeSource() == source.source,
                  try await !source.store.requiresReconnect() else { throw ShortcutExportError.unavailable }
            try await verify()
            try Task.checkCancellation()
        }
        try await check()
        try await confirm()
        let five = source.isFive
        let four = ["WHOOP 4", "WHOOP 4.0"].contains(source.source.model.uppercased())
        var previous: Int?
        var lines: [String] = []
        // Bound the live sample arrays to two hours regardless of selection.
        for lower in stride(from: start, to: end, by: 7200) {
            try await check()
            let upper = min(end, lower + 7200)
            var windows = Array(repeating: Window(), count: (upper - lower) / Self.quarter)
            for (column, kind) in [(ShortcutColumns.heartRate, SampleKind.heartRate), (.variability, .rr), (.steps, .stepCounter)]
                where fields == .all || fields == column {
                try Task.checkCancellation()
                let rows = try await source.store.samples(kind, from: Date(timeIntervalSince1970: Double(lower)),
                    to: Date(timeIntervalSince1970: Double(upper)), source: source.id, limit: 100_000)
                guard rows.count < 100_000 else { throw ShortcutExportError.tooDense }
                for row in rows {
                    guard let rank = Self.priority(row, four: four, five: five, legacy: legacy) else { continue }
                    let second = Int(row.timestamp.timeIntervalSince1970)
                    guard (lower..<upper).contains(second) else { continue }
                    windows[(second - lower) / Self.quarter].add(row, at: second, priority: rank)
                }
            }
            for (i, window) in windows.enumerated() {
                guard let values = window.values(previous: &previous) else { continue }
                let stamp = try exportLabel(lower + i * Self.quarter)
                lines.append(values + "," + stamp)
            }
        }
        try await check()
        guard !lines.isEmpty else { throw ShortcutExportError.noSamples }
        return Data(lines.joined(separator: "\n").utf8)
    }

    private static func priority(_ row: SensorSample, four: Bool, five: Bool, legacy: Bool) -> Int? {
        guard row.suspect != true, row.value.isFinite else { return nil }
        switch row.transport {
        case "historical": return 0
        case "whoop4_historical" where !five, "whoop5_historical" where five: return 0
        case "whoop4_realtime" where !five, "realtime" where !five: return 1
        case "whoop5_realtime" where five && row.kind != .rr, "realtime" where five && row.kind != .rr: return 1
        case "standard": return 2
        case "whoop4_standard_2a37" where !five, "whoop5_standard_2a37" where five: return 2
        case "legacy" where legacy && (!five || row.kind != .rr): return 3
        // WHOOP 4 type 43 carries a parsed pulse. Keep its RR intervals
        // excluded, in line with the storage layer’s scoringRR policy.
        case "raw" where four && row.kind == .heartRate: return 4
        default: return nil
        }
    }

    /// Storage supplies ascending timestamps and ordinals. Use one pulse per
    /// second, one RR transport per window and the later counter's window.
    private struct Window {
        private var pulseTotal = 0.0, pulseCount = 0, pulseTime = -1, pulseRank = Int.max, pulse = 0.0
        private var rrRank = Int.max, rrTime = -1, rrOrdinal = -1
        private var intervals = [Double]()
        private var counters = [(time: Int, rank: Int, value: Int)]()

        mutating func add(_ row: SensorSample, at time: Int, priority: Int) {
            switch row.kind {
            case .heartRate:
                guard (30...240).contains(row.value) else { return }
                if time == pulseTime {
                    guard priority < pulseRank else { return }
                    pulseTotal -= pulse
                } else { pulseCount += 1 }
                pulse = row.value
                pulseTime = time
                pulseRank = priority
                pulseTotal += pulse
            case .rr:
                guard priority <= rrRank else { return }
                if priority < rrRank {
                    intervals.removeAll(keepingCapacity: true)
                    rrRank = priority
                    rrTime = -1
                }
                guard time != rrTime || row.ordinal != rrOrdinal else { return }
                if rrTime >= 0, time - rrTime > 3 { intervals.append(0) }
                intervals.append(row.value)
                rrTime = time
                rrOrdinal = row.ordinal
            case .stepCounter:
                guard let value = Int(exactly: row.value), (0...65535).contains(value) else { return }
                if let last = counters.last, last.time == time {
                    guard priority < last.rank else { return }
                    counters.removeLast()
                }
                counters.append((time, priority, value))
            default: break
            }
        }

        func values(previous: inout Int?) -> String? {
            var total = 0
            for counter in counters {
                defer { previous = counter.value }
                guard let previous else { continue }
                let delta = (counter.value - previous) & 0xffff
                if delta <= 30_000 { total += delta }
            }
            let hr = pulseCount > 0 ? String(Int((pulseTotal / Double(pulseCount)).rounded())) : ""
            let rmssd = BeatAnalysis.rmssd(milliseconds: intervals).map {
                String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), $0)
            } ?? ""
            guard !hr.isEmpty || !rmssd.isEmpty || total > 0 else { return nil }
            return [hr, rmssd, total > 0 ? String(total) : ""].joined(separator: ",")
        }
    }
}
