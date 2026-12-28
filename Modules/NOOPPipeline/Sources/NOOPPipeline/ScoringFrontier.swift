import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage

/// Keep pending keys in reverse chronological order so the next pop is O(1).
/// Persist in chronological order with the same transaction as the computed page.
struct ScoringFrontier {
    private var keys: [String]
    private var checkedThrough: Date?
    private let clock: DayClock
    private let today: Date

    var remaining: [String] { keys.reversed() }
    var isEmpty: Bool { keys.isEmpty }
    mutating func next() -> String? { keys.popLast() }

    init(_ source: SourceSession, batch: AnalysisBatch, options: DailyOptions, now: Date, forced: Bool) async throws {
        clock = options.clock
        today = clock.start(of: now)
        guard let adoption = clock.start(options.modelStart) else { throw StorageError.invalid("model adoption") }
        let lastKey = clock.key(today)
        if let resume = batch.resume {
            keys = resume.reversed().filter { $0 >= options.modelStart && $0 <= lastKey }
            return
        }
        var work = Set(batch.editedDays.filter { $0 >= options.modelStart && $0 <= lastKey })
        if forced, today >= adoption { work.insert(lastKey) }
        // An evening pulse can belong to tomorrow's main sleep. This is an
        // absolute sensor window; the history dependency below is in local days.
        for range in batch.ranges {
            var day = max(adoption, clock.start(of: range.lowerBound))
            let last = min(today, clock.start(of: range.upperBound.addingTimeInterval(18 * 3600)))
            while day <= last {
                try Task.checkCancellation()
                work.insert(clock.key(day))
                let next = clock.shifted(day, by: 1)
                guard next > day else { throw StorageError.invalid("calendar") }
                day = next
            }
        }

        // Imported and removed summaries are already committed. They can
        // change a baseline even before adoption. Group overlapping windows
        // and read only eligible, already measured forward-model days.
        if !batch.historyDays.isEmpty {
            let earliest = clock.key(clock.shifted(adoption, by: -DayPage.historyDays))
            var spans = [ClosedRange<Date>]()
            for key in batch.historyDays.sorted() where key >= earliest && key < lastKey {
                try Task.checkCancellation()
                guard let day = clock.start(key) else { throw StorageError.invalid("history date") }
                let first = max(adoption, clock.shifted(day, by: 1))
                let end = min(today, clock.shifted(day, by: DayPage.historyDays))
                guard first <= end else { continue }
                if let previous = spans.last, previous.upperBound >= first,
                   end <= clock.shifted(previous.lowerBound, by: 365) {
                    spans[spans.count - 1] = previous.lowerBound...end
                } else {
                    spans.append(first...end)
                }
            }
            for span in spans {
                let eligible = try await source.store.analysisDays(from: clock.key(span.lowerBound), through: clock.key(span.upperBound),
                                                                   for: source.token, model: MetricsEngine.modelID)
                work.formUnion(eligible)
            }
        }
        keys = work.sorted(by: >)
    }

    /// A changed history value can itself alter later history (e.g. the debt
    /// ledger). Expand immediately, before scoring any later date in this page.
    /// The next change only needs to inspect the new tail of the interval.
    mutating func changed(_ date: Date, source: SourceSession) async throws {
        guard date < today else { return }
        let end = min(today, clock.shifted(date, by: DayPage.historyDays))
        let prior = max(date, checkedThrough ?? date)
        guard prior < end else { return }
        let upper = clock.key(end)
        let extra = try await source.store.analysisDays(from: clock.key(clock.shifted(prior, by: 1)), through: upper,
                                                       for: source.token, model: MetricsEngine.modelID)
        checkedThrough = end
        guard !extra.isEmpty else { return }
        var near = Set(extra)
        while let key = keys.last, key <= upper {
            near.insert(key)
            keys.removeLast()
        }
        keys.append(contentsOf: near.sorted(by: >))
    }
}

/// Maintain a bounded rolling history. Consecutive days need one new row
/// instead of decoding 43 payloads again. Keep pending writes in this window
/// so page size, publication checkpoints and restart yield identical inputs.
struct ScoringWindow {
    private var rows = [DaySummary]()
    private var previous: Date?

    mutating func page(_ date: Date, source: SourceSession, clock: DayClock) async throws -> DayPage? {
        let key = clock.key(date)
        let first = clock.shifted(date, by: -DayPage.historyDays)
        let lower = clock.key(first)
        rows.removeAll { $0.day < lower }
        let from = previous.map { clock.key(max(first, clock.shifted($0, by: 1))) } ?? lower
        let through = clock.shifted(date, by: DayPage.adjacentDays)
        let fresh = try await source.store.days(from: from, through: clock.key(through), source: source.id)
        for var row in fresh {
            row.payload = nil
            rows.append(row)
        }
        previous = through
        if let existing = rows.last(where: { $0.day == key }) {
            guard existing.model == MetricsEngine.modelID,
                  try await !source.store.isSealed(key, source: source.id) else { return nil }
        }
        return try await source.page(date, clock: clock, history: rows, report: nil)
    }

    mutating func replace(_ summary: DaySummary) {
        var next = summary
        next.payload = nil
        if let index = rows.lastIndex(where: { $0.day == summary.day }) {
            rows[index] = next
        } else {
            rows.insert(next, at: rows.firstIndex(where: { $0.day > summary.day }) ?? rows.endIndex)
        }
    }
}
