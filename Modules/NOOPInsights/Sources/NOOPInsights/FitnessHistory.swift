import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage

/// Keep both series on the same civil-day axis. A day may have only one estimate,
/// and a missing day must never be filled with the last observed value.
struct FitnessHistory: Sendable {
    let days: [InsightDay]
    let clock: DayClock
    let lastAge: Int?
    let lastOxygen: Int?
    let age: [Double?]
    let oxygen: [Double?]
    let oxygenBand: PersonalBand?

    init(days: [InsightDay], clock: DayClock) {
        self.days = days
        self.clock = clock
        age = days.map(\.estimatedAge)
        oxygen = days.map(\.oxygenCapacity)
        lastAge = age.lastIndex { $0 != nil }
        lastOxygen = oxygen.lastIndex { $0 != nil }
        oxygenBand = PersonalBand(oxygen.compactMap { $0 })
    }

    /// The direct link from Trends needs no sleep sessions, journal entries,
    /// laboratory panels, or raw heart-rate and accelerometer history.
    static func read(_ session: SourceSession, through date: Date, clock: DayClock) async throws -> Self {
        try await session.check()
        let end = clock.start(of: date)
        let start = clock.shifted(end, by: -89)
        let rows = try await session.store.days(from: clock.key(start), through: clock.key(end), source: session.id)
        let lookup = Dictionary(rows.map { ($0.day, $0) }, uniquingKeysWith: { _, last in last })
        let decoder = JSONDecoder()
        var days = [InsightDay]()
        days.reserveCapacity(90)
        for i in -89...0 {
            try Task.checkCancellation()
            let date = clock.shifted(end, by: i)
            let key = clock.key(date)
            var row = lookup[key]
            let report = row?.payload.flatMap { try? decoder.decode(InsightReport.self, from: $0) }
            row?.payload = nil
            days.append(InsightDay(id: key, date: date, summary: row, report: report, night: nil, body: BodyLog()))
        }
        try await session.check()
        return Self(days: days, clock: clock)
    }

    func change(_ series: [Double?], at index: Int) -> Double? {
        // Reading a chart while scrubbing should never shift a calendar once per
        // sample. Missing readings still occupy their own day on both axes.
        guard index >= 30, days.indices.contains(index), series.indices.contains(index),
              let value = series[index], let previous = series[index - 30],
              clock.calendar.isDate(days[index - 30].date, inSameDayAs: clock.shifted(days[index].date, by: -30))
        else { return nil }
        return value - previous
    }

    /// Inputs come from the seven completed days preceding the estimate, never the day itself.
    func inputs(through index: Int) -> [InsightDay] {
        guard days.indices.contains(index) else { return [] }
        return Array(days[..<index].suffix(7))
    }

    static func eligible(_ day: InsightDay, _ metric: Measure) -> Double? {
        guard let row = day.summary, !row.isReviewedHistory, let value = day.value(metric) else { return nil }
        switch metric {
        case .restingHR: return (30...120).contains(value) ? value : nil
        case .strain: return row.strainVersion == 2 ? value : nil
        default: return nil
        }
    }
}
