import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage

extension TrainingLoadSeries {
    /// A stored estimate belongs to the score's original civil date, even
    /// when viewed after traveling to another time zone.
    public static func savedLoad(_ load: TrainingLoad?, day: Date?, modelID: String?,
                                 row: DaySummary, clock: DayClock) -> TrainingLoad? {
        guard let load, let day, day.timeIntervalSince1970.isFinite, modelID == row.model else { return nil }
        let zone = row.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? clock.calendar.timeZone
        return DayClock(zone).key(day) == row.day ? load : nil
    }

    /// Reuse a source-scoped snapshot (for example, the Insights history)
    /// without a second database read or another report decode.
    public init(through date: Date, clock: DayClock, summaries: [DaySummary], saved: [String: TrainingLoad]) {
        let key = clock.key(date)
        var strains: [Date: Double] = [:]
        var reviewed: [Date: Double] = [:]
        var loads: [Date: TrainingLoad] = [:]
        var target: Double?
        for row in summaries where row.day <= key {
            // This is the scoring window's own canonical strain selection.
            // It includes versioned 2.0.4 scores without a report payload.
            guard let history = row.history(clock: clock, includingReviewed: true), let strain = history.strain else { continue }
            if row.isReviewedHistory { reviewed[history.day] = strain }
            else { strains[history.day] = strain }
            loads[history.day] = saved[row.day]
            if row.day == key { target = row.metrics["target"] }
        }
        self.init(through: date, calendar: clock.calendar, strains: strains, saved: loads,
                  reviewed: reviewed, strainTarget: target)
    }
}

private struct LoadReport: Decodable {
    let day: Date
    let modelID: String
    let trainingLoad: TrainingLoad?
}

extension TrainingLoadSeries {
    init(reading rows: [DaySummary], through end: Date, clock: DayClock) throws {
        let visible = clock.key(clock.shifted(end, by: 1 - Self.displayDays))
        let upper = clock.key(end)
        let decoder = JSONDecoder()
        var saved: [String: TrainingLoad] = [:]
        for row in rows where row.day >= visible && row.day <= upper {
            try Task.checkCancellation()
            guard let bytes = row.payload, let report = try? decoder.decode(LoadReport.self, from: bytes) else { continue }
            saved[row.day] = TrainingLoadSeries.savedLoad(report.trainingLoad, day: report.day,
                                                          modelID: report.modelID, row: row, clock: clock)
        }
        self.init(through: end, clock: clock, summaries: rows, saved: saved)
    }

    /// Build long charts in non-overlapping 42-day windows. Each block
    /// borrows the preceding 42 scores from the same ordered snapshot.
    /// Only the display copies receive a projected acute load.
    static func project(_ rows: inout [DaySummary], from start: Date, through end: Date,
                        clock: DayClock) throws -> TrainingLoadSeries? {
        var anchor = end
        var current: TrainingLoadSeries?
        while anchor >= start {
            try Task.checkCancellation()
            let lower = clock.key(clock.shifted(anchor, by: 1 - Self.historyDays))
            let upper = clock.key(anchor)
            let window = rows.filter { $0.day >= lower && $0.day <= upper }
            let series = try Self(reading: window, through: anchor, clock: clock)
            if anchor == end { current = series }
            let first = clock.key(max(start, clock.shifted(anchor, by: 1 - Self.displayDays)))
            var values: [String: Double] = [:]
            for day in series.days { values[clock.key(day.date)] = day.load?.acute }
            for i in rows.indices where rows[i].day >= first && rows[i].day <= upper {
                rows[i].metrics["trainingLoad"] = values[rows[i].day]
            }
            anchor = clock.shifted(anchor, by: -Self.displayDays)
        }
        return current
    }
}

extension SourceSession {
    /// One bounded read of saved days. Neither a raw sensor lookup nor
    /// a scoring pass is needed for historical training load.
    public func trainingLoadSeries(through date: Date, clock: DayClock) async throws -> TrainingLoadSeries {
        try await check()
        let end = clock.start(of: date)
        let start = clock.shifted(end, by: 1 - TrainingLoadSeries.historyDays)
        let rows = try await store.days(from: clock.key(start), through: clock.key(end), source: id)
        let series = try TrainingLoadSeries(reading: rows, through: end, clock: clock)
        try await check()
        return series
    }

    /// The earlier calibration rows must never leak into a chart, a paired
    /// series, a Coach comparison or a shared CSV.
    public func trainingLoadDays(from: Date, through: Date, clock: DayClock,
                                 displayStress: Bool = false) async throws -> (days: [DaySummary], current: TrainingLoad?) {
        try await check()
        let start = clock.start(of: from), end = clock.start(of: through)
        guard start <= end, end < clock.shifted(start, by: 366) else { throw StorageError.invalid("load window") }
        let lower = clock.key(clock.shifted(start, by: -DayPage.historyDays))
        var rows = try await store.days(from: lower, through: clock.key(end), source: id, displayStress: displayStress)
        let current = try TrainingLoadSeries.project(&rows, from: start, through: end, clock: clock)
        let visible = clock.key(start)
        try await check()
        return (Array(rows.drop(while: { $0.day < visible })), current?.current.load)
    }
}
