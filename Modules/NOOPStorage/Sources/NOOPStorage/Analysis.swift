import Foundation

/// A snapshot of *eligible* work, bounded by both sequence and time. Packets
/// arriving during a calculation and clock-skewed future samples stay pending.
public struct AnalysisBatch: Sendable {
    public let revision: Int64
    public let ranges: [ClosedRange<Date>]
    /// Calendar keys remain exact across time zone changes. History-only changes
    /// affect later baselines, while edited days require direct evaluation too.
    public let historyDays: [String]
    public let editedDays: [String]
    public let resume: [String]?
    let fence: AnalysisFence
    public var hasWork: Bool {
        fence.sequence > 0 || !ranges.isEmpty || !historyDays.isEmpty || !editedDays.isEmpty || resume != nil
    }
}

struct AnalysisFence: Sendable, Codable {
    var source: String
    var zone: String
    var sequence: Int64
    var until: Date
    var revision: Int64
    var remaining: [String]
    // A pre-dependency cursor is only a partial plan. Its receipts remain pending.
    var version: Int? = 2
}

extension HealthStore {
    // A personal edit has to survive process termination, even between the
    // user's tap on Save and the next background task. Coalesce by UTC hour.
    func enqueueEdit(_ first: Date, _ last: Date, _ token: SourceToken) throws {
        guard first <= last, first.unix.isFinite, last.unix.isFinite, first.unix >= 0,
              last.unix < 253_402_300_800 else { throw StorageError.invalid("analysis interval") }
        let id = "\(Int(first.unix / 3600)).\(Int(last.unix / 3600))"
        let interval = DateInterval(start: first, end: last)
        var start = first, end = last
        if let old = try blob(namespace: "analysis.edit", id: id, source: token.id) {
            let previous = try JSONDecoder().decode(DateInterval.self, from: old)
            start = min(previous.start, interval.start)
            end = max(previous.end, interval.end)
        }
        let body = try JSONEncoder().encode(DateInterval(start: start, end: end))
        try update([.init(namespace: "analysis.edit", id: id, data: body)], token)
    }

    /// Query the source/day primary key range without decoding report payloads in Swift.
    public func analysisDays(from: String, through: String, for token: SourceToken, model: String) throws -> [String] {
        guard try currentToken() == token else { throw StorageError.staleSource }
        try dayKey(from)
        try dayKey(through)
        let rows = try db.rows("""
            SELECT day FROM day WHERE source=? AND day BETWEEN ? AND ? AND sealed=0
            AND json_extract(CAST(body AS TEXT),'$.model')=? ORDER BY day LIMIT 4001
            """, [.text(token.id),.text(from),.text(through),.text(model)])
        var result = [String]()
        while try rows.next() {
            try Task.checkCancellation()
            guard let day = rows.string(0), result.count < 4000 else { throw StorageError.invalid("page days by date") }
            result.append(day)
        }
        return result
    }

    func enqueueDay(_ day: String, history: Bool, _ token: SourceToken) throws {
        try dayKey(day)
        try update([.init(namespace: history ? "analysis.history" : "analysis.day", id: day, data: Data([1]))], token)
    }

    public func analysisBatch(for token: SourceToken, until: Date, zone: String) throws -> AnalysisBatch {
        guard try currentToken() == token else { throw StorageError.staleSource }
        let revision = try editRevision(source: token.id)
        var carried = [String]()
        if let cursor = try blob(namespace: "analysis.cursor", id: "pages", source: token.id) {
            let fence = try JSONDecoder().decode(AnalysisFence.self, from: cursor)
            // Keep pending dependents when an edit invalidates the plan. An
            // already published baseline may appear unchanged on the second pass.
            if fence.version == 2, fence.revision == revision, fence.source == token.id, fence.zone == zone, fence.until <= until {
                return AnalysisBatch(revision: revision, ranges: [], historyDays: [], editedDays: [], resume: fence.remaining, fence: fence)
            }
            if fence.source == token.id {
                for day in fence.remaining { try dayKey(day) }
                carried = fence.remaining
            }
        }
        let rows = try db.rows("""
            SELECT max(seq), min(firstTs), max(lastTs) FROM receipt
            WHERE source=? AND scanned=0 AND (lastTs IS NULL OR lastTs < ?)
            GROUP BY CAST(firstTs / 21600 AS INTEGER), CAST(lastTs / 21600 AS INTEGER)
            """, [.text(token.id), .number(until.unix)])
        var ranges: [ClosedRange<Date>] = []
        var highest: Int64 = 0
        while try rows.next() {
            try Task.checkCancellation()
            highest = max(highest, rows.int(0))
            if let first = rows.number(1), let last = rows.number(2), first <= last {
                ranges.append(Date(timeIntervalSince1970: first)...Date(timeIntervalSince1970: last))
            }
        }
        let edits = try db.rows("SELECT body FROM blob WHERE source=? AND namespace='analysis.edit'", [.text(token.id)])
        while try edits.next() {
            guard let data = edits.data(0) else { throw StorageError.invalidDatabase }
            let edit = try JSONDecoder().decode(DateInterval.self, from: data)
            ranges.append(edit.start...edit.end)
        }
        let days = try db.rows("""
            SELECT namespace,id FROM blob WHERE source=? AND namespace IN ('analysis.history','analysis.day')
            ORDER BY namespace,id
            """, [.text(token.id)])
        var historyDays = [String](), editedDays = [String]()
        while try days.next() {
            try Task.checkCancellation()
            guard let day = days.string(1) else { throw StorageError.invalidDatabase }
            try dayKey(day)
            if days.string(0) == "analysis.history" { historyDays.append(day) }
            else { editedDays.append(day) }
        }
        if !carried.isEmpty { editedDays = Set(editedDays).union(carried).sorted() }
        let fence = AnalysisFence(source: token.id, zone: zone, sequence: highest, until: until,
                                  revision: revision, remaining: [])
        return AnalysisBatch(revision: revision, ranges: ranges, historyDays: historyDays,
                             editedDays: editedDays, resume: nil, fence: fence)
    }

    func advance(_ job: AnalysisBatch, remaining: [String], token: SourceToken) throws {
        var fence = job.fence
        guard fence.source == token.id, try editRevision(source: token.id) == fence.revision else {
            throw StorageError.concurrentChange
        }
        if remaining.isEmpty {
            if fence.sequence > 0 {
                try db.run("""
                    UPDATE receipt SET scanned=1 WHERE source=? AND scanned=0 AND seq<=?
                    AND (lastTs IS NULL OR lastTs < ?)
                    """, [.text(token.id), .integer(fence.sequence), .number(fence.until.unix)])
            }
            try db.run("DELETE FROM blob WHERE source=? AND namespace IN ('analysis.edit','analysis.cursor','analysis.history','analysis.day')",
                       [.text(token.id)])
        } else {
            fence.remaining = remaining
            try update([.init(namespace: "analysis.cursor", id: "pages", data: try JSONEncoder().encode(fence))], token)
        }
    }

    public func isSealed(_ day: String, source: String) throws -> Bool {
        try db.scalar("SELECT 1 FROM day WHERE source=? AND day=? AND sealed=1", [.text(source), .text(day)]) != nil
    }
}
