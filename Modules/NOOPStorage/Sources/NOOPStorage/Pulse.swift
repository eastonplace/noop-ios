import Foundation

/// Native minute summaries are updated alongside raw writes. Legacy-only minutes are immutable
/// and stay in a bounded, single-source memory cache; no backlog of writes on an upgrade.
struct PulseCache {
    var source: String
    var minutes: [Int: Pulse] = [:]
}

struct Pulse {
    var lo = 240.0, hi = 30.0, total = 0.0, n = 0
    mutating func add(_ value: Double) {
        lo = min(lo, value)
        hi = max(hi, value)
        total += value
        n += 1
    }
    mutating func merge(_ other: Pulse) {
        lo = min(lo, other.lo)
        hi = max(hi, other.hi)
        total += other.total
        n += other.n
    }
}

extension HealthStore {
    func refreshPulse(_ minutes: Set<Int>, _ source: String) throws {
        let put = try pulseStatements.put ?? db.prepare("INSERT OR REPLACE INTO pulseMinute VALUES(?,?,?,?,?,?)")
        pulseStatements.put = nil
        for span in contiguous(minutes.sorted()) {
            try Task.checkCancellation()
            let bins = try pulseScan(Double(span.lowerBound * 60), Double(span.upperBound * 60),
                                     interval: 60, source: source, onlyLegacy: false)
            for (minute, bin) in zip(span, bins) {
                try put.execute([.text(source),.integer(Int64(minute)),.number(bin.lo),.number(bin.hi),
                                 .number(bin.total),.integer(Int64(bin.n))])
            }
        }
        pulseStatements.put = put
    }

    /// Merge only whole-minute buckets with aligned boundaries. Free scrubbing uses exact source rows.
    func heartBuckets(from: Double, to: Double, interval: Double, source: String) throws -> [SampleBucket] {
        guard from >= 0, to < 253_402_300_800 else { throw StorageError.invalid("chart dates") }
        var bins: [Pulse]
        if interval.truncatingRemainder(dividingBy: 60) == 0, interval <= 32 * 86400,
           from.truncatingRemainder(dividingBy: 60) == 0 {
            let range = Int(from) / 60 ..< Int(to) / 60
            let width = Int(interval) / 60
            bins = try rollup(range, width: width, source: source)
            let tail = Double(range.upperBound * 60)
            if tail < to, let partial = try pulseScan(tail, to, interval: 60, source: source, onlyLegacy: false).first {
                if range.count.isMultiple(of: width) { bins.append(partial) }
                else { bins[bins.count - 1].merge(partial) }
            }
        } else {
            bins = try pulseScan(from, to, interval: interval, source: source, onlyLegacy: false)
        }
        return bins.enumerated().compactMap { i, bin in
            guard bin.n > 0 else { return nil }
            return .init(start: Date(timeIntervalSince1970: from + Double(i) * interval),
                         end: Date(timeIntervalSince1970: min(to, from + Double(i + 1) * interval)),
                         minimum: bin.lo, maximum: bin.hi, mean: bin.total / Double(bin.n), count: bin.n)
        }
    }

    private func rollup(_ range: Range<Int>, width: Int, source: String) throws -> [Pulse] {
        var result = [Pulse](repeating: Pulse(), count: (range.count + width - 1) / width)
        let rows = try db.rows("""
            SELECT ts,lo,hi,total,n FROM pulseMinute WHERE source=? AND ts>=? AND ts<? ORDER BY ts
            """, [.text(source),.integer(Int64(range.lowerBound)),.integer(Int64(range.upperBound))])
        var ready = IndexSet()
        while try rows.next() {
            let minute = Int(rows.int(0))
            guard range.contains(minute), let lo = rows.number(1), let hi = rows.number(2),
                  let total = rows.number(3), let n = rows.integer(4), (0...60).contains(n)
            else { throw StorageError.invalidDatabase }
            result[(minute - range.lowerBound) / width].merge(Pulse(lo: lo, hi: hi, total: total, n: n))
            if legacy != nil { ready.insert(minute) }
        }
        guard legacy != nil else { return result }

        if historicalMinutes?.source != source || (historicalMinutes?.minutes.count ?? 0) > 46_080 {
            historicalMinutes = PulseCache(source: source)
        }
        var missing: [Int] = []
        if historicalMinutes?.minutes.isEmpty == true {
            missing.reserveCapacity(range.count - ready.count)
        }
        for minute in range where !ready.contains(minute) {
            if let cached = historicalMinutes?.minutes[minute] {
                result[(minute-range.lowerBound) / width].merge(cached)
            } else {
                missing.append(minute)
            }
        }
        guard !missing.isEmpty else { return result }
        historicalMinutes?.minutes.reserveCapacity(missing.count)
        for span in contiguous(missing) {
            let bins = try pulseScan(Double(span.lowerBound * 60), Double(span.upperBound * 60),
                                     interval: 60, source: source, onlyLegacy: true)
            for (minute, bin) in zip(span, bins) {
                historicalMinutes?.minutes[minute] = bin
                result[(minute-range.lowerBound) / width].merge(bin)
            }
        }
        try checkReference()
        return result
    }

    // The attached archive is fixed for this connection. Only legacy-only scans
    // can vary their SQL. Reuse a statement only after it has run to completion.
    private func pulseRows(_ from: Double, _ to: Double, source: String, onlyLegacy: Bool) throws -> (Rows, Bool) {
        let bounds: [Value] = [.text(source), .number(from), .number(to)]
        if !onlyLegacy, let scan = pulseStatements.scan {
            pulseStatements.scan = nil
            return (try scan.bind(bounds), false)
        }
        var statements: [String] = []
        if !onlyLegacy {
            let measured = SampleKind.heartRate.rawValue
            let optical = SampleKind.optical.rawValue
            let worn = SampleKind.worn.rawValue
            statements.append("""
                SELECT ts,value,CASE transport WHEN 'historical' THEN 5 WHEN 'realtime' THEN 3 ELSE 2 END
                FROM sample WHERE source=?1 AND kind=\(measured) AND ts>=?2 AND ts<?3 AND suspect IS NOT 1
                """)
            statements.append("""
                SELECT ts,0,-1 FROM sample WHERE source=?1 AND kind=\(worn)
                    AND ts>=?2 AND ts<?3 AND value=0 AND suspect IS NOT 1
                """)
            statements.append("""
                SELECT ts,value,1 FROM sample WHERE source=?1 AND kind=\(optical)
                    AND ts>=?2 AND ts<?3 AND suspect IS NOT 1
                """)
        }
        var measuredOnly = false
        // Skip the optical UNION only on long, immutable, measured-only spans.
        // Avoid paying for an extra index probe for every scattered minute gap.
        if onlyLegacy, legacy != nil, to - from >= 1800 {
            measuredOnly = try db.scalar("SELECT 1 FROM legacy.ppgHrSample WHERE deviceId=?1 AND ts>=?2 AND ts<?3 LIMIT 1", bounds) == nil
        }
        if measuredOnly {
            statements.append("SELECT ts,bpm FROM legacy.hrSample WHERE deviceId=?1 AND ts>=?2 AND ts<?3")
        } else if legacy != nil {
            statements.append("SELECT ts,bpm,4 FROM legacy.hrSample WHERE deviceId=?1 AND ts>=?2 AND ts<?3")
            statements.append("SELECT ts,bpm,0 FROM legacy.ppgHrSample WHERE deviceId=?1 AND ts>=?2 AND ts<?3")
        }
        return (try db.rows(statements.joined(separator: " UNION ALL ") + " ORDER BY 1", bounds), measuredOnly)
    }

    /// One observation per second. Historical measurements outrank realtime and standard readings.
    /// Optical estimates fill only missing seconds. Raw events and alternate transports remain inspectable.
    private func pulseScan(_ from: Double, _ to: Double, interval: Double, source: String,
                           onlyLegacy: Bool) throws -> [Pulse] {
        let (rows, measuredOnly) = try pulseRows(from, to, source: source, onlyLegacy: onlyLegacy)
        var result = [Pulse](repeating: Pulse(), count: Int(ceil((to-from) / interval)))
        var masked = false
        var slot = -1, priority: Int64 = -1, second = -1, selected = 0.0
        while try rows.next() {
            let candidate = measuredOnly ? 4 : rows.int(2)
            // SQL bounds exclude null timestamps. Null BPM converts to zero and fails the filter.
            let ts = rows.requiredNumber(0), bpm = rows.requiredNumber(1)
            guard candidate < 0 || (30...240).contains(bpm),
                  ts >= from, ts < to else { continue }
            if second != Int(ts) {
                if slot >= 0 { result[slot].add(selected) }
                second = Int(ts)
                if second.isMultiple(of: 2048) { try Task.checkCancellation() }
                priority = -1
                masked = false
                slot = -1
            }
            if candidate < 0 { masked = true; slot = -1 }
            guard !masked else { continue }
            if candidate > priority || (candidate == priority && bpm > selected) {
                slot = min(result.count - 1, Int((ts-from) / interval))
                priority = candidate
                selected = bpm
            }
        }
        if slot >= 0 { result[slot].add(selected) }
        if !onlyLegacy { pulseStatements.scan = rows }
        return result
    }
}

private func contiguous(_ ordered: [Int]) -> [Range<Int>] {
    guard let first = ordered.first, let last = ordered.last else { return [] }
    var result: [Range<Int>] = []
    var start = first, prior = first
    for minute in ordered.dropFirst() {
        if minute != prior + 1 {
            result.append(start ..< prior + 1)
            start = minute
        }
        prior = minute
    }
    result.append(start ..< last + 1)
    return result
}
