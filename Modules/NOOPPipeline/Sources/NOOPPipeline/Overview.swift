import Foundation
import NOOPLogic
import NOOPStorage
import NOOPMetrics

public struct PulseOverview: Sendable, Equatable {
    private let buckets: [SampleBucket]
    public let series: SignalSeries
    public let minimum: Double?
    public let maximum: Double?
    public let mean: Double?
    public let count: Int

    public init(buckets: [SampleBucket] = []) {
        var samples = [SignalPoint]()
        var count = 0, weighted = 0.0
        var low = Double.infinity, high = -Double.infinity
        samples.reserveCapacity(buckets.count)
        for point in buckets where point.count > 0 {
            count += point.count
            weighted += point.mean * Double(point.count)
            low = min(low, point.minimum)
            high = max(high, point.maximum)
            samples.append(SignalPoint(point.start, point.mean))
        }
        self.buckets = buckets
        self.series = SignalSeries(samples)
        self.minimum = count > 0 ? low : nil
        self.maximum = count > 0 ? high : nil
        self.mean = count > 0 ? weighted / Double(count) : nil
        self.count = count
    }

    public func since(_ start: Date) -> Self {
        guard let first = buckets.first, start > first.start else { return self }
        // Ordered minute buckets retain the real extrema and observation counts.
        var lo = 0, hi = buckets.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if buckets[mid].start < start { lo = mid + 1 } else { hi = mid }
        }
        return Self(buckets: Array(buckets[lo...]))
    }
}

public struct DailyOverview: Sendable {
    public let page: DayPage
    public let pulse: PulseOverview
    public let series: [Measure: SignalSeries]
    public let journal: JournalEntry
    public let measured: Date?
    public let reviewable: [ActivityCandidate]

    public init(key: String) {
        self.page = DayPage(key: key)
        self.pulse = PulseOverview()
        self.series = [:]
        self.journal = JournalEntry(day: key)
        self.measured = nil
        self.reviewable = []
    }

    init(page: DayPage, pulse: PulseOverview, series: [Measure: SignalSeries], journal: JournalEntry, measured: Date?, dismissed: Set<Date>) {
        self.page = page
        self.pulse = pulse
        self.series = series
        self.journal = journal
        self.measured = measured
        reviewable = page.report?.activities.filter { candidate in
            !dismissed.contains(candidate.start) &&
            !page.sessions.contains { $0.start < candidate.end && $0.end > candidate.start }
        } ?? []
    }
}

public extension SourceSession {
    /// A single read per day transition. No SwiftUI body fetches data or scans raw heart rate samples.
    func overview(for date: Date, clock: DayClock, asOf now: Date, tiles: [Measure]) async throws -> DailyOverview {
        let start = clock.start(of: date)
        let end = min(now, clock.shifted(start, by: 1))
        let day = try await page(start, clock: clock, displayStress: true, displayLoad: tiles.contains(.trainingLoad))
        let points = end > start
            ? try await store.buckets(.heartRate, from: start, to: end, interval: 60, source: id) : []
        let pulse = PulseOverview(buckets: points)
        var series = [Measure: SignalSeries]()
        let lower = clock.key(clock.shifted(start, by: -13))
        let days: [(Date, DaySummary)] = day.days.compactMap { row in
            guard row.day >= lower, let date = clock.start(row.day) else { return nil }
            return (date, row)
        }
        for metric in Set(tiles + [.recovery, .strain, .stress, .sleep, .sleepMinutes, .efficiency, .deep, .rem, .sleepDebt]) {
            series[metric] = SignalSeries(days.compactMap { date, row in
                row.read(metric).map { SignalPoint(date, $0) }
            })
        }
        let journal = try await journal(on: clock.key(clock.shifted(start, by: 1)))
        let latest = try await store.latestSamples(.heartRate, source: id).first?.timestamp
        try await check()
        let dismissed: Set<Date> = day.report?.activities.isEmpty == false ?
            try await load(Set<Date>.self, in: "review", for: day.key) ?? [] : []
        return DailyOverview(page: day, pulse: pulse, series: series, journal: journal, measured: latest, dismissed: dismissed)
    }

    func saveSleep(_ night: StoredSleep, replacing old: StoredSleep?, clock: DayClock = .init()) async throws {
        guard night.userEdited, night.start == (old?.start ?? night.start),
              night.validStart != nil else { throw StorageError.invalid("sleep edit") }
        try await store.save(night, for: token, replacing: old, restoringDay: clock.key(night.end))
    }
}
