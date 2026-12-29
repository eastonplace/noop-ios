import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

/// Equal calendar windows ending on the selected day. No extrapolation from
/// missing readings, raw sensor streams or days after a historical selection.
struct TrendReview: Sendable {
    struct Change: Identifiable, Sendable {
        let id: Measure
        let before: SignalSeries
        let now: SignalSeries
        let difference: Double
    }
    struct Pattern: Identifiable, Sendable {
        let id: Measure
        let priorDay: Bool
        let split: PairedTrend.Split
    }
    let previous: ClosedRange<Date>
    let current: ClosedRange<Date>
    let changes: [Change]
    let patterns: [Pattern]
    let minimum: Int
    let previousCount: Int

    struct Context: Sendable {
        let changes: [Measure]
        let factors: [Measure]
    }

    static func context(_ field: Measure) -> Context {
        switch field {
        case .recovery:
            Context(changes: [.hrv, .restingHR], factors: [.sleepMinutes, .strain])
        case .strain, .trainingLoad, .energy, .steps:
            Context(changes: Array([.strain, .steps, .energy].filter { $0 != field }.prefix(2)),
                    factors: [.recovery, .sleepMinutes])
        case .sleep, .sleepDebt, .sleepNeed, .sleepMinutes, .efficiency, .deep, .rem:
            Context(changes: Array([.sleepMinutes, .efficiency, .sleepDebt].filter { $0 != field }.prefix(2)),
                    factors: [.strain, .restingHR])
        case .hrv, .restingHR, .respiratoryRate, .temperature, .oxygen, .stress:
            Context(changes: Array([.recovery, .hrv, .restingHR].filter { $0 != field }.prefix(2)),
                    factors: [.sleepMinutes, .strain])
        case .weight, .hydration, .mood, .caffeine:
            Context(changes: [.sleepMinutes, .steps], factors: [])
        case .heartRate:
            Context(changes: [], factors: [])
        }
    }

    static func load(_ key: TrendsGraph.Query, primary: SignalSeries, page: DayPage?,
                     session: SourceSession, reset: Date?) async throws -> Self {
        let clock = DayClock(key.zone)
        let from = clock.shifted(key.day, by: 1 - 2 * key.count)
        let priorEnd = clock.shifted(key.day, by: -key.count)
        let field = key.key
        let rows: [DaySummary]
        try await session.check()
        // The dashboard already has up to 43 days ending on this date.
        // Fetch only missing older dates. A gap inside the snapshot is real.
        let cached = page?.key == clock.key(key.day) ? (page?.days ?? []) : []
        if key.count == 7, page?.key == clock.key(key.day) {
            rows = cached
        } else {
            let oldest = cached.first.flatMap { clock.start($0.day) }
            let through = oldest.map { clock.shifted($0, by: -1) } ?? key.day
            let earliest = max(from, reset.map(clock.start(of:)) ?? from)
            let earlier = earliest <= through
                ? try await session.store.days(from: clock.key(earliest), through: clock.key(through),
                                               source: session.id, displayStress: field == .stress)
                : []
            rows = earlier + cached
        }
        try Task.checkCancellation()
        let specialized = field == .trainingLoad || field == .mood || field == .caffeine || field == .hydration
        // Journal uses next-wake labels, load uses an additional lookback.
        // Keep these reads on their established paths, at most 365 days each.
        let extra = specialized ? try await TrendData.points(for: field, end: priorEnd, length: key.count,
                                                             clock: clock, session: session) : nil
        try await session.check()
        try Task.checkCancellation()
        return Self(field: field, end: key.day, count: key.count, clock: clock, primary: primary,
                    rows: rows, specializedPrior: extra, reset: reset)
    }

    init(field: Measure, end: Date, count: Int, clock: DayClock, primary: SignalSeries,
         rows: [DaySummary], specializedPrior: SignalSeries? = nil, reset: Date? = nil) {
        let end = clock.start(of: end)
        let start = clock.shifted(end, by: 1 - count)
        let priorStart = clock.shifted(start, by: -count)
        previous = priorStart...clock.shifted(start, by: -1)
        current = start...end
        let lower = reset.map { clock.start(of: $0) } ?? priorStart
        let values: [(Date, DaySummary)] = rows.compactMap { row in
            guard let day = clock.start(row.day), day >= max(lower, priorStart), day <= end else { return nil }
            return (day, row)
        }
        let needed = max(4, (count + 1) / 2)
        let context = Self.context(field)
        let main = SignalSeries(primary.points.filter { $0.at >= max(start, lower) && $0.at <= end })
        func series(_ metric: Measure, prior: Bool) -> SignalSeries {
            if metric == field {
                if !prior { return main }
                if let specializedPrior {
                    return SignalSeries(specializedPrior.points.filter { $0.at >= max(priorStart, lower) && $0.at < start })
                }
            }
            return SignalSeries(values.compactMap { day, row in
                guard (day < start) == prior, let value = row.read(metric) else { return nil }
                return SignalPoint(day, value)
            })
        }
        minimum = needed
        let prior = series(field, prior: true)
        previousCount = prior.points.count
        var comparisons: [Change] = []
        for metric in [field] + context.changes {
            let before = metric == field ? prior : series(metric, prior: true)
            let now = series(metric, prior: false)
            guard before.points.count >= needed, now.points.count >= needed,
                  let old = before.mean, let new = now.mean, (new - old).isFinite else { continue }
            comparisons.append(Change(id: metric, before: before, now: now, difference: new - old))
        }
        changes = comparisons
        patterns = context.factors.compactMap { metric in
            let previousDay = metric == .strain
            let comparison = PairedTrend(series(metric, prior: false), main,
                                         timing: previousDay ? .nextDay : .sameDay, from: start, through: end, clock: clock)
            guard let group = comparison.split, min(group.belowCount, group.upperCount) >= 4 else { return nil }
            return Pattern(id: metric, priorDay: previousDay, split: group)
        }
    }
}

/// Averages have more precision than individual readings. Subtract the
/// displayed means so the label still reconciles after unit conversion.
struct TrendAmount {
    let field: Measure
    let units: DisplayUnits

    private var fractional: Bool {
        !field.isDuration && field != .steps && field != .energy && field != .hydration && field != .caffeine
    }
    private func displayed(_ number: Double) -> Double {
        let scale: Double = fractional ? 10 : 1
        return (units.converted(number, field) * scale).rounded() / scale
    }
    private func format(_ value: Double, delta: Bool) -> String {
        let sign = value < 0 ? "−" : (delta || field == .temperature) && value > 0 ? "+" : ""
        if field.isDuration { return sign + Language.duration(minutes: abs(value)) }
        let number = abs(value).formatted(.number.precision(.fractionLength(fractional ? 1 : 0)))
        let unit = units.unit(field)
        if unit == "%" { return sign + number + (delta ? " pts" : "%") }
        if unit.hasPrefix("/") { return sign + number + (delta ? "" : unit) }
        if field == .steps || unit.isEmpty { return sign + number }
        return sign + number + " " + unit
    }

    func mean(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return format(displayed(value), delta: false)
    }

    func change(from prior: Double?, to current: Double?) -> String {
        guard let prior, let current, prior.isFinite, current.isFinite else { return "—" }
        let difference = displayed(current) - displayed(prior)
        guard abs(difference) > 0.0001 else { return "Steady" }
        return format(difference, delta: true)
    }
}

struct CalendarSlice: Equatable {
    let start, end: Date
    let offset: Int
    let earlier: Bool

    init(from: Date, through: Date, page: Int, clock: DayClock) {
        let last = max(from, through)
        let days = clock.calendar.dateComponents([.day], from: from, to: last).day ?? 0
        offset = min(max(0, page), days / 35)
        end = clock.shifted(last, by: -35 * offset)
        start = max(from, clock.shifted(end, by: -34))
        earlier = start > from
    }
}
