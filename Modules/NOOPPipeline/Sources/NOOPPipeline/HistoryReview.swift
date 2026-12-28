import Foundation
import NOOPLogic
import NOOPMetrics
@_spi(Scoring) import NOOPStorage

/// Immutable preview. The app can display exact scores but cannot construct a
/// write, change a date or confirm a subset with different history dependencies.
public struct HistoryReview: Sendable {
    enum Owner { case paired, legacy }

    public enum Status: Sendable, Equatable {
        case ready, alreadyScored, protectedSleep, noPulse, insufficientCoverage
    }

    public struct Entry: Identifiable, Sendable {
        public var id: String { day }
        public let day: String
        public let status: Status
        public let summary: DaySummary?
        /// Local-day seconds between valid adjacent pulses no more than 90 s apart.
        /// Can span multiple segments. Skipped protected days are never scanned.
        public let coverageSeconds: Double
    }

    public let entries: [Entry]
    public var readyCount: Int { entries.count(where: { $0.status == .ready }) }
    fileprivate let options: DailyOptions
    fileprivate let fence: HistoryFence
}

public extension SourceSession {
    var canReviewHistory: Bool {
        get async { (try? await historyOwner()) != nil }
    }

    private func historyOwner() async throws -> HistoryReview.Owner {
        guard !store.isIsolated else { throw StorageError.protectedRecord }
        if try await verifyReviewSource() { return .legacy }
        guard source.kind == "liveBLE", source.peripheralID != nil else { throw StorageError.protectedRecord }
        return .paired
    }

    /// Up to seven complete local days strictly before model adoption. No writes
    /// to the analysis queue, summaries or sleep records during review.
    func reviewHistory(endingOn date: Date, days: Int = 7, options: DailyOptions,
                       now: Date = Date()) async throws -> HistoryReview {
        let owner = try await historyOwner()
        let clock = options.clock
        let allowed = 0.0...32_503_680_000
        guard allowed.contains(date.timeIntervalSince1970), allowed.contains(now.timeIntervalSince1970) else {
            throw StorageError.invalid("history dates")
        }
        let last = clock.start(of: date)
        guard (1...7).contains(days), let adoption = clock.start(options.modelStart),
              last < min(adoption, clock.start(of: now)) else { throw StorageError.invalid("history dates") }
        let first = clock.start(of: clock.shifted(last, by: 1 - days))
        let end = clock.start(of: clock.shifted(last, by: 1))
        let fence = try await store.historyFence(for: token, from: first.addingTimeInterval(-18 * 3600), to: end)
        var window = ScoringWindow()
        var entries = [HistoryReview.Entry]()
        for offset in 0..<days {
            try Task.checkCancellation()
            let day = clock.start(of: clock.shifted(first, by: offset))
            let key = clock.key(day)
            guard day < end, entries.last.map({ $0.day < key }) ?? true else {
                throw StorageError.invalid("history calendar")
            }
            let entry: HistoryReview.Entry
            if let page = try await window.page(day, source: self, clock: clock), page.summary == nil,
               try await !store.hasLegacyScore(key, for: token) {
                entry = try await reviewDay(day, page: page, options: options, owner: owner, now: now)
                if let summary = entry.summary { window.replace(summary) }
            } else {
                entry = .init(day: key, status: .alreadyScored, summary: nil, coverageSeconds: 0)
            }
            entries.append(entry)
        }
        guard try await store.editRevision(source: id) == fence.revision else { throw StorageError.concurrentChange }
        try await check()
        return HistoryReview(entries: entries, options: options, fence: fence)
    }

    /// Confirm the exact preview or fail the entire transaction. An intervening
    /// correction, source change or overlapping delivery requires a fresh review.
    func saveHistory(_ review: HistoryReview, options: DailyOptions, now: Date = Date()) async throws -> Int {
        try await check()
        let prior = review.options
        guard prior.modelStart == options.modelStart, prior.profile == options.profile,
              prior.clock.calendar == options.clock.calendar, prior.ticksPerStep == options.ticksPerStep,
              prior.baselineReset == options.baselineReset, prior.personalStress == options.personalStress,
              let last = review.entries.last, last.day < options.clock.key(now) else {
            throw StorageError.concurrentChange
        }
        let summaries = review.entries.compactMap(\.summary)
        guard !summaries.isEmpty else { return 0 }
        try await store.insertMissingHistory(summaries, before: options.modelStart, expecting: review.fence, for: token)
        return summaries.count
    }

    private func reviewDay(_ day: Date, page: DayPage, options: DailyOptions,
                           owner: HistoryReview.Owner, now: Date) async throws -> HistoryReview.Entry {
        func skip(_ status: HistoryReview.Status, _ seconds: Double = 0) -> HistoryReview.Entry {
            .init(day: page.key, status: status, summary: nil, coverageSeconds: seconds)
        }
        guard !page.sleepDismissed, !page.nights.contains(where: \.userEdited) else { return skip(.protectedSleep) }
        let end = options.clock.start(of: options.clock.shifted(day, by: 1))
        // Cheap indexed absence check avoids decoding a 42-hour signal window
        // for every missing day in a sparse import.
        guard try await !store.samples(.heartRate, from: day, to: end, source: id, limit: 1).isEmpty,
              let input = try await makeInput(date: day, now: now, options: options, page: page,
                                              reviewOwner: owner) else { return skip(.noPulse) }
        // Sleep evidence can include yesterday evening and strain has background floors.
        // Require independent evidence from the target date before sealing it.
        var meter = ActivityMeter(maximumHR: options.profile.effectiveMaximumHR,
                                  restingHR: options.profile.effectiveRestingHR)
        for row in input.samples where row.at >= day {
            if let pulse = row.heartRate { meter.append(at: row.at, bpm: pulse) }
        }
        guard meter.readingCount > 0 else { return skip(.noPulse) }
        guard meter.strain != nil else { return skip(.insufficientCoverage, meter.coverageSeconds) }
        try Task.checkCancellation()
        let report = MetricsEngine.evaluate(input)
        guard report.strain != nil || report.sleepScore != nil else {
            return skip(.insufficientCoverage, meter.coverageSeconds)
        }
        var summary = try await summary(for: report, input: input, clock: options.clock, page: page)
        summary.metrics["reviewedHistory"] = 1
        summary.metrics["reviewCoverageSeconds"] = meter.coverageSeconds
        return .init(day: page.key, status: .ready, summary: summary, coverageSeconds: meter.coverageSeconds)
    }
}
