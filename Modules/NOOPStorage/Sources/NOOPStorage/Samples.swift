import Foundation
import CryptoKit
import SQLite3

extension HealthStore {
    /// Return only after SQLite commits the raw packet, decoded observations, cursor and analysis debt.
    /// Reusing an ID with different data is a protocol error, never grounds for an ACK.
    @discardableResult public func ingest(_ batch: SensorBatch, for token: SourceToken) throws -> CommitReceipt {
        try key(batch.id)
        guard batch.samples.count <= 250_000, batch.events.count <= 50_000,
              !batch.samples.isEmpty || !batch.events.isEmpty || batch.raw?.isEmpty == false else {
            throw StorageError.invalid("batch")
        }
        if isIsolated {
            // No history ACK, mixed packet, raw-only payload or cursor may cross
            // the unresolved deletion boundary, even after an explicit new pairing.
            // Do not rely on strap timestamps to determine which history is safe.
            guard batch.cursor == nil, batch.events.isEmpty, !batch.samples.isEmpty,
                  batch.id.hasPrefix("live.") || batch.id.hasPrefix("battery."),
                  batch.samples.allSatisfy({ ["standard", "realtime", "event"].contains($0.transport) })
            else { throw StorageError.protectedRecord }
        }
        let digest = try batch.digest()
        var first = Double.infinity, last = -Double.infinity
        for point in batch.samples {
            first = min(first, point.timestamp.unix)
            last = max(last, point.timestamp.unix)
        }
        for event in batch.events {
            first = min(first, event.timestamp.unix)
            last = max(last, event.timestamp.unix)
        }
        let span = try bounds(first.isFinite ? first : nil, last.isFinite ? last : nil)
        return try write(token) {
            let source = Value.text(token.id)
            let existing = try db.rows("SELECT seq,digest FROM receipt WHERE source=? AND id=?", [source, .text(batch.id)])
            if try existing.next() {
                guard existing.data(1) == digest else { throw StorageError.conflictingReceipt }
                return CommitReceipt(id: batch.id, source: token.id, sequence: existing.int(0), timeBounds: span, replayed: true, cursor: batch.cursor)
            }
            return try insertBatch(batch, token, digest, span)
        }
    }

    // The ordinary receipt path remains strict, including historical IDs.
    // Only a verified re-decode of the exact block may add observations.
    @_spi(History) public struct HistoryAnchor: Sendable {
        fileprivate let id: String
        fileprivate let token: SourceToken
        fileprivate let sequence: Int64
        fileprivate let device: UUID
        fileprivate let raw, cursor: Data
        public let through: Date
        fileprivate var prefix: String { "history.extra.\(sequence)." }
    }

    @_spi(History) public func historyAnchor(_ batch: SensorBatch, device: UUID,
                                             for token: SourceToken) throws -> HistoryAnchor {
        guard !isIsolated, try currentToken() == token, try activeSource()?.peripheralID == device else {
            throw StorageError.staleSource
        }
        guard batch.id.hasPrefix("history.\(device.uuidString)."), let cursor = batch.cursor, cursor.count == 8,
              let raw = batch.raw, !raw.isEmpty, batch.events.isEmpty else { throw StorageError.conflictingReceipt }
        let row = try db.rows("SELECT seq,lastTs FROM receipt WHERE source=? AND id=? AND cursor=? AND raw=?",
                              [.text(token.id), .text(batch.id), .optional(batch.cursor), .optional(batch.raw)])
        guard try row.next() else { throw StorageError.conflictingReceipt }
        let seq = row.int(0)
        guard seq > 0 else { throw StorageError.conflictingReceipt }
        let additions = try db.rows("SELECT max(lastTs) FROM receipt WHERE source=? AND id GLOB ?",
                                    [.text(token.id), .text("history.extra.\(seq).*")])
        guard try additions.next() else { throw StorageError.invalidDatabase }
        let latest = max(row.number(1) ?? 0, additions.number(0) ?? 0)
        return HistoryAnchor(id: batch.id, token: token, sequence: seq, device: device, raw: raw, cursor: cursor,
                             through: Date(timeIntervalSince1970: latest))
    }

    /// Time and optional WHOOP range filters are inclusive intervals. Prove
    /// each projection against the same ordered frame decode before using it.
    /// Only rows admitted by the current transfer can be added. Never change
    /// the original receipt, cursor or the sequence a scanner may be holding.
    @_spi(History) public func extendHistory(_ batch: SensorBatch, anchor: HistoryAnchor,
                                             decoded: [SensorSample]) throws -> CommitReceipt {
        let token = anchor.token
        guard !isIsolated, batch.id == anchor.id, batch.raw == anchor.raw, batch.cursor == anchor.cursor,
              batch.events.isEmpty, decoded.count <= 250_000, batch.samples.count <= decoded.count,
              decoded.allSatisfy({ $0.transport == "historical" || $0.transport == "raw" }) else {
            throw StorageError.conflictingReceipt
        }
        func interval(_ rows: [SensorSample]) throws -> ClosedRange<Date>? {
            let times = rows.lazy.map { $0.timestamp.unix }
            return try bounds(times.min(), times.max())
        }
        let requested = try interval(batch.samples)
        let incoming = decoded.filter { requested?.contains($0.timestamp) == true }
        guard incoming == batch.samples else { throw StorageError.conflictingReceipt }
        return try write(token) {
            guard try activeSource()?.peripheralID == anchor.device else { throw StorageError.staleSource }
            let source = Value.text(token.id)
            let row = try db.rows("""
                SELECT digest,firstTs,lastTs FROM receipt
                WHERE source=? AND id=? AND seq=? AND raw=? AND cursor=?
                """, [source, .text(anchor.id), .integer(anchor.sequence), .optional(batch.raw), .optional(batch.cursor)])
            guard try row.next() else { throw StorageError.conflictingReceipt }
            let original = try bounds(row.number(1), row.number(2))
            let previous = decoded.filter { original?.contains($0.timestamp) == true }
            let prior = SensorBatch(id: batch.id, samples: previous, raw: batch.raw, cursor: batch.cursor)
            guard try interval(previous) == original, try prior.digest() == row.data(0) else {
                throw StorageError.conflictingReceipt
            }
            var covered = Set(previous.map(\.timestamp))
            var receipt = CommitReceipt(id: batch.id, source: token.id, sequence: anchor.sequence,
                                        timeBounds: original, replayed: true, cursor: batch.cursor)
            let extras = try db.rows("""
                SELECT seq,id,digest,firstTs,lastTs,raw IS NULL AND cursor IS NULL
                FROM receipt WHERE source=? AND id GLOB ? ORDER BY seq
                """, [source, .text(anchor.prefix + "*")])
            var index = 0
            while try extras.next() {
                try Task.checkCancellation()
                let id = anchor.prefix + String(index)
                guard extras.int(0) > receipt.sequence, extras.string(1) == id, extras.int(5) == 1,
                      let span = try bounds(extras.number(3), extras.number(4)) else {
                    throw StorageError.conflictingReceipt
                }
                let added = decoded.filter { span.contains($0.timestamp) && !covered.contains($0.timestamp) }
                guard try interval(added) == span,
                      try SensorBatch(id: id, samples: added).digest() == extras.data(2) else {
                    throw StorageError.conflictingReceipt
                }
                covered.formUnion(added.map(\.timestamp))
                receipt = CommitReceipt(id: id, source: token.id, sequence: extras.int(0),
                                        timeBounds: span, replayed: true, cursor: nil)
                index += 1
            }
            let fresh = incoming.filter { !covered.contains($0.timestamp) }
            guard !fresh.isEmpty else { return receipt }
            let addition = SensorBatch(id: anchor.prefix + String(index), samples: fresh)
            return try insertBatch(addition, token, addition.digest(), interval(fresh))
        }
    }

    private func insertBatch(_ batch: SensorBatch, _ token: SourceToken, _ digest: Data,
                             _ span: ClosedRange<Date>?) throws -> CommitReceipt {
        let source = Value.text(token.id)
        if let span { projection?.invalidate(span, for: token.id) }
        let insert = try db.prepare("""
            INSERT INTO sample VALUES(?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT DO UPDATE SET value=excluded.value, second=excluded.second, third=excluded.third,
              suspect=COALESCE(excluded.suspect,sample.suspect), payload=COALESCE(excluded.payload,sample.payload)
            """)
        var pulseMinutes = Set<Int>()
        for (index, point) in batch.samples.enumerated() {
            if index.isMultiple(of: 1024) { try Task.checkCancellation() }
            try key(point.transport)
            guard point.ordinal >= 0, point.timestamp.unix >= 0, point.timestamp.unix < 253_402_300_800 else {
                throw StorageError.invalid("sample")
            }
            if point.kind == .heartRate || point.kind == .optical || point.kind == .worn {
                pulseMinutes.insert(Int(point.timestamp.unix) / 60)
            }
            try insert.execute([source, .integer(Int64(point.kind.rawValue)), .number(point.timestamp.unix),
                                .integer(Int64(point.ordinal)), .text(point.transport), .number(point.value),
                                .optional(point.secondary), .optional(point.tertiary),
                                point.suspect.map { .integer($0 ? 1 : 0) } ?? .null, .optional(point.payload),
                                .number(point.kind == .rr ? point.value : 0)])
        }
        if !pulseMinutes.isEmpty { try refreshPulse(pulseMinutes, token.id) }
        if let span, batch.samples.contains(where: {
            ($0.kind == .rr && $0.value == 500) || ($0.kind == .heartRate && $0.value < 100)
        }), let device = try activeSource() {
            let model = device.model.uppercased()
            if model.hasPrefix("5") || model.contains("WHOOP 5") || model.contains("MG") {
                try markKnownFill(token.id, span)
            }
        }
        if !batch.events.isEmpty {
            let event = try db.prepare("INSERT OR REPLACE INTO event VALUES(?,?,?,?)")
            for item in batch.events {
                try key(item.kind)
                try event.execute([source, .number(item.timestamp.unix), .text(item.kind), .blob(item.payload)])
            }
        }
        try Task.checkCancellation()
        try db.run("INSERT INTO receipt(source,id,digest,cursor,raw,firstTs,lastTs) VALUES(?,?,?,?,?,?,?)",
                   [source, .text(batch.id), .blob(digest), .optional(batch.cursor), .optional(batch.raw),
                    .optional(span?.lowerBound.unix), .optional(span?.upperBound.unix)])
        return CommitReceipt(id: batch.id, source: token.id, sequence: sqlite3_last_insert_rowid(try db.raw()),
                             timeBounds: span, replayed: false, cursor: batch.cursor)
    }

    // A 500 ms historical or standard WHOOP 5 beat paired with HR below 100 in the
    // same second is a known filler pattern. A later HR-only batch can complete this evidence.
    private func markKnownFill(_ id: String, _ span: ClosedRange<Date>) throws {
        let start = floor(span.lowerBound.unix), end = floor(span.upperBound.unix) + 1
        try db.run("""
            UPDATE sample AS r SET suspect=1
            WHERE r.source=? AND r.kind=? AND r.ts>=? AND r.ts<? AND value=500 AND suspect IS NULL
              AND transport IN ('whoop5_historical','whoop5_standard_2a37','historical','standard')
              AND EXISTS (SELECT 1 FROM sample h WHERE h.source=r.source AND h.kind=?
                   AND h.ts>=CAST(r.ts AS INTEGER) AND h.ts<CAST(r.ts AS INTEGER)+1 AND h.value<100)
            """, [.text(id), .integer(Int64(SampleKind.rr.rawValue)), .number(start), .number(end),
                  .integer(Int64(SampleKind.heartRate.rawValue))])
    }

    /// Retire only analyzed, ephemeral live receipts. Never remove wire history or cursors.
    @discardableResult public func pruneLiveReceipts(before date: Date, for token: SourceToken,
                                                     limit: Int = 1000) throws -> Int {
        try validateLimit(limit, max: 5000)
        return try write(token) {
            try db.run("""
                DELETE FROM receipt WHERE seq IN (
                  SELECT seq FROM receipt WHERE source=? AND scanned=1 AND lastTs<?
                  AND cursor IS NULL AND raw IS NULL AND id NOT GLOB 'history.extra.*' LIMIT ?)
                """, [.text(token.id), .number(date.unix), .integer(Int64(limit))])
            return Int(sqlite3_changes(try db.raw()))
        }
    }

    public func latestCursor(source: String) throws -> Data? {
        try db.bytes("SELECT cursor FROM receipt WHERE source=? AND cursor IS NOT NULL ORDER BY seq DESC LIMIT 1", [.text(source)])
    }

    public func rawBatch(id: String, source: String) throws -> Data? {
        try db.bytes("SELECT raw FROM receipt WHERE source=? AND id=?", [.text(source), .text(id)])
    }

    public func pendingBounds(source: String) throws -> ClosedRange<Date>? {
        let row = try db.rows("SELECT min(firstTs),max(lastTs) FROM receipt WHERE source=? AND scanned=0", [.text(source)])
        guard try row.next() else { return nil }
        return try bounds(row.number(0), row.number(1))
    }

    private func bounds(_ start: Double?, _ end: Double?) throws -> ClosedRange<Date>? {
        if start == nil && end == nil { return nil }
        guard let start, let end, start >= 0, start <= end, end < 253_402_300_800 else {
            throw StorageError.invalid("history span")
        }
        return Date(timeIntervalSince1970: start)...Date(timeIntervalSince1970: end)
    }

    public func pendingReceipts(source: String, limit: Int = 128) throws -> [CommitReceipt] {
        try validateLimit(limit, max: 4096)
        let rows = try db.rows("SELECT id,seq,cursor,firstTs,lastTs FROM receipt WHERE source=? AND scanned=0 ORDER BY seq LIMIT ?",
                               [.text(source), .integer(Int64(limit))])
        var result: [CommitReceipt] = []
        while try rows.next() {
            guard let id = rows.string(0) else { throw StorageError.invalidDatabase }
            result.append(.init(id: id, source: source, sequence: rows.int(1),
                                timeBounds: try bounds(rows.number(3), rows.number(4)), replayed: true, cursor: rows.data(2)))
        }
        return result
    }

    public func markAnalyzed(_ receipts: [CommitReceipt], for token: SourceToken) throws {
        try write(token) { try finish(receipts, token) }
    }

    func finish(_ receipts: [CommitReceipt], _ token: SourceToken) throws {
        let statement = try db.prepare("UPDATE receipt SET scanned=1 WHERE source=? AND seq=? AND id=?")
        for item in receipts {
            guard item.source == token.id else { throw StorageError.staleSource }
            try statement.execute([.text(token.id), .integer(item.sequence), .text(item.id)])
            guard sqlite3_changes(try db.raw()) == 1 else { throw StorageError.staleSource }
        }
    }

    /// Raw reads never discard a transport or a suspect beat. Use scoringRR for physiological input.
    public func samples(_ kind: SampleKind, from: Date, to: Date, source: String,
                        limit: Int = 250_000) throws -> [SensorSample] {
        try read(kind, from: from, to: to, source: source, limit: limit, latest: false)
    }

    public func latestSamples(_ kind: SampleKind, source: String, limit: Int = 1) throws -> [SensorSample] {
        try read(kind, from: .distantPast, to: .distantFuture, source: source, limit: limit, latest: true)
    }

    private func read(_ kind: SampleKind, from: Date, to: Date, source: String,
                      limit: Int, latest: Bool) throws -> [SensorSample] {
        try checkReference()
        try validateLimit(limit)
        try window(from, to)
        let order = latest ? "DESC" : "ASC"
        var sql = """
            SELECT ts,value,second,third,ordinal,transport,suspect,payload
            FROM sample WHERE source=? AND kind=? AND ts>=? AND ts<?
            """
        var bindings: [Value] = [.text(source),.integer(Int64(kind.rawValue)),.number(from.unix),.number(to.unix)]
        if legacy != nil, let (table, columns) = kind.v62 {
            sql += " UNION ALL SELECT ts,\(columns) FROM legacy.\(table) WHERE deviceId=? AND ts>=? AND ts<?"
            if kind == .battery { sql += " AND soc IS NOT NULL" }
            bindings += [.text(source),.number(from.unix),.number(to.unix)]
        }
        sql += " ORDER BY 1 \(order),5 \(order),6 \(order) LIMIT ?"
        bindings.append(.integer(Int64(limit)))
        let rows = try db.rows(sql, bindings)
        var result: [SensorSample] = []
        while try rows.next() {
            if result.count.isMultiple(of: 2048) { try Task.checkCancellation() }
            guard let ts = rows.number(0), let value = rows.number(1), let transport = rows.string(5) else {
                throw StorageError.invalidDatabase
            }
            result.append(SensorSample(kind, at: Date(timeIntervalSince1970: ts), value: value,
                                       secondary: rows.number(2), tertiary: rows.number(3),
                                       ordinal: Int(rows.int(4)), transport: transport,
                                       suspect: rows.integer(6).map { $0 == 1 }, payload: rows.data(7)))
        }
        if latest { result.reverse() }
        return result
    }

    /// WHOOP 4 chooses a transport per complete UTC hour. 5/MG chooses once across the exact window.
    /// No truncated choice: a window exceeding the working budget must be split by the caller.
    public func scoringRR(from: Date, to: Date, source: String, isWhoop5: Bool,
                          limit: Int = 250_000) throws -> [SensorSample] {
        try window(from, to)
        try validateLimit(limit)
        let start = isWhoop5 ? from : Date(timeIntervalSince1970: floor(from.unix / 3600) * 3600)
        let end = isWhoop5 ? to : Date(timeIntervalSince1970: ceil(to.unix / 3600) * 3600)
        let beats = try samples(.rr, from: start, to: end, source: source, limit: 750_000)
        guard beats.count < 750_000 else { throw StorageError.invalid("RR window too wide") }
        var winners: [Int: Int] = [:]
        func group(_ beat: SensorSample) -> Int { isWhoop5 ? 0 : Int(beat.timestamp.unix / 3600) }
        func rank(_ beat: SensorSample) -> Int? {
            guard beat.suspect != true else { return nil }
            return rrRank(beat.transport, five: isWhoop5)
        }
        for beat in beats {
            if let priority = rank(beat) {
                let bucket = group(beat)
                winners[bucket] = min(winners[bucket] ?? .max, priority)
            }
        }
        var result: [SensorSample] = []
        var seen: Set<Beat> = []
        for beat in beats where beat.timestamp.unix >= from.unix && beat.timestamp.unix < to.unix {
            guard let priority = rank(beat), winners[group(beat)] == priority else { continue }
            if seen.insert(Beat(time: beat.timestamp, ordinal: beat.ordinal, value: beat.value)).inserted {
                result.append(beat)
                if result.count == limit { break }
            }
        }
        return result
    }

    public func events(from: Date, to: Date, source: String, limit: Int = 1_000) throws -> [SensorEvent] {
        try checkReference()
        try window(from, to)
        try validateLimit(limit, max: 20_000)
        var query = "SELECT ts,kind,body FROM event WHERE source=?1 AND ts>=?2 AND ts<?3"
        if legacy != nil {
            query += " UNION ALL SELECT ts,kind,payloadJSON FROM legacy.event WHERE deviceId=?1 AND ts>=?2 AND ts<?3"
        }
        let rows = try db.rows(query + " ORDER BY 1,2 LIMIT ?4",
                               [.text(source), .number(from.unix), .number(to.unix), .integer(Int64(limit))])
        var result: [SensorEvent] = []
        while try rows.next() {
            guard let ts = rows.number(0), let kind = rows.string(1), let data = rows.data(2) else {
                throw StorageError.invalidDatabase
            }
            result.append(.init(at: Date(timeIntervalSince1970: ts), kind: kind, payload: data))
        }
        return result
    }
}

func rrRank(_ transport: String, five: Bool) -> Int? {
    switch transport {
    case "historical": return 0
    case "whoop5_historical" where five, "whoop4_historical" where !five: return 0
    case "whoop4_realtime" where !five, "realtime" where !five: return 1
    case "standard": return 2
    case "whoop5_standard_2a37" where five, "whoop4_standard_2a37" where !five: return 2
    case "legacy" where !five: return 3
    default: return nil
    }
}

private struct Beat: Hashable {
    let time: Date
    let ordinal: Int
    let value: Double
}

extension SampleKind {
    var v62: (String, String)? {
        switch self {
        case .heartRate: ("hrSample", "bpm,NULL,NULL,0,'legacy',NULL,NULL")
        case .rr: ("rrInterval", "rrMs,NULL,NULL,COALESCE(sourceOrdinal,seq),source,tsSuspect,NULL")
        case .battery: ("battery", "soc,mv,charging,0,'legacy',NULL,NULL")
        case .gravity: ("gravitySample", "x,y,z,0,'legacy',NULL,NULL")
        case .stepCounter: ("stepSample", "counter,activityClass,NULL,0,'legacy',NULL,NULL")
        case .skinTemperatureRaw: ("skinTempSample", "raw,NULL,NULL,0,'legacy',NULL,NULL")
        case .respirationRaw: ("respSample", "raw,NULL,NULL,0,'legacy',NULL,NULL")
        case .sleepState: ("sleepStateSample", "state,NULL,NULL,0,'legacy',NULL,NULL")
        case .optical: ("ppgHrSample", "bpm,conf,NULL,0,'legacy',NULL,NULL")
        case .oxygenRaw: ("spo2Sample", "red,ir,NULL,0,'legacy',NULL,NULL")
        case .ppg: ("ppgWaveformSample", "0,NULL,NULL,0,'legacy',NULL,samples")
        default: nil
        }
    }
}

func validateLimit(_ value: Int, max: Int = 750_000) throws {
    guard (1...max).contains(value) else { throw StorageError.invalid("limit") }
}

func window(_ start: Date, _ end: Date) throws {
    guard start.unix.isFinite, end.unix.isFinite, start < end else { throw StorageError.invalid("window") }
}

private extension SensorBatch {
    // Length-prefix variable fields. Include nil-vs-empty and wire order; a wrapping strap cursor isn't a batch identity.
    func digest() throws -> Data {
        var digest = SHA256()
        var chunk = Data(capacity: 64 * 1024)
        func append(_ n: UInt64) {
            withUnsafeBytes(of: n.littleEndian) { chunk.append(contentsOf: $0) }
        }
        func bytes(_ value: Data?) throws {
            try checkSize(value)
            guard let value else { append(.max); return }
            append(UInt64(value.count))
            if value.count > 16 * 1024 {
                digest.update(data: chunk)
                chunk.removeAll(keepingCapacity: true)
                digest.update(data: value)
            } else { chunk.append(value) }
        }
        func flush() {
            if chunk.count >= 64 * 1024 { digest.update(data: chunk); chunk.removeAll(keepingCapacity: true) }
        }
        append(UInt64(samples.count))
        for s in samples {
            append(UInt64(s.kind.rawValue))
            append(s.timestamp.unix.bitPattern)
            append(s.value.bitPattern)
            append(s.secondary?.bitPattern ?? .max)
            append(s.tertiary?.bitPattern ?? .max)
            append(UInt64(bitPattern: Int64(s.ordinal)))
            append(s.suspect.map { $0 ? 1 : 0 } ?? .max)
            append(UInt64(s.transport.utf8.count))
            chunk.append(contentsOf: s.transport.utf8)
            try bytes(s.payload)
            flush()
        }
        append(UInt64(events.count))
        for e in events {
            append(e.timestamp.unix.bitPattern)
            try bytes(Data(e.kind.utf8))
            try bytes(e.payload)
            flush()
        }
        try bytes(raw)
        try bytes(cursor)
        digest.update(data: chunk)
        return Data(digest.finalize())
    }
}

public struct SampleBucket: Sendable, Equatable {
    public let start, end: Date
    public let minimum, maximum, mean: Double
    public let count: Int
}

extension HealthStore {
    /// Gaps remain gaps. Empty intervals don't generate synthetic observations.
    /// Sized for an iPhone chart, never a replacement for the raw scoring train.
    public func buckets(_ kind: SampleKind, from: Date, to: Date, interval: TimeInterval,
                        source: String) throws -> [SampleBucket] {
        try checkReference()
        try window(from, to)
        guard interval.isFinite, interval > 0, interval <= 32 * 86400, to.timeIntervalSince(from) <= interval * 4096,
              to.timeIntervalSince(from) <= 32 * 86400 else { throw StorageError.invalid("chart bounds") }
        if kind == .heartRate {
            return try heartBuckets(from: from.unix, to: to.unix, interval: interval, source: source)
        }
        var union = """
            SELECT ts,value FROM sample WHERE source=?1 AND kind=?2 AND ts>=?3 AND ts<?4 AND suspect IS NOT 1
            """
        if legacy != nil, let (table, columns) = kind.v62, let name = columns.split(separator: ",").first {
            union += " UNION ALL SELECT ts,\(name) FROM legacy.\(table) WHERE deviceId=?1 AND ts>=?3 AND ts<?4"
            if kind == .rr { union += " AND tsSuspect IS NOT 1" }
            if kind == .battery { union += " AND soc IS NOT NULL" }
        }
        let rows = try db.rows("""
            SELECT CAST((ts-?3)/?5 AS INTEGER) AS bin,min(value),max(value),avg(value),count(*)
            FROM (\(union)) GROUP BY bin ORDER BY bin
            """, [.text(source),.integer(Int64(kind.rawValue)),.number(from.unix),.number(to.unix),.number(interval)])
        var output: [SampleBucket] = []
        while try rows.next() {
            guard let lo = rows.number(1), let hi = rows.number(2), let mean = rows.number(3) else {
                throw StorageError.invalidDatabase
            }
            output.append(.init(start: from.addingTimeInterval(Double(rows.int(0)) * interval),
                                end: min(to, from.addingTimeInterval(Double(rows.int(0) + 1) * interval)),
                                minimum: lo, maximum: hi, mean: mean, count: Int(rows.int(4))))
        }
        return output
    }
}
