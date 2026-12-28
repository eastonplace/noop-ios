import Foundation
import os
import NOOPLogic
import NOOPMetrics
import NOOPStorage

public extension DaySummary {
    /// Display-only. An absolute reading cannot join deviation trends or scoring baselines.
    func legacySkinTemperature(units: DisplayUnits) -> String? {
        guard model == "2.0.4", let celsius = metrics["legacyAbsoluteSkinC"] ?? metrics["skin_temp"],
              celsius.isFinite, celsius >= 20 else { return nil }
        let temperature = units.fahrenheit ? celsius * 1.8 + 32 : celsius
        guard temperature.isFinite else { return nil }
        return temperature.formatted(.number.precision(.fractionLength(1))) + " " + units.unit(.temperature)
    }

    func read(_ measure: Measure) -> Double? {
        let value: Double?
        switch measure {
        case .recovery: value = recovery
        case .strain: value = strain.map { $0 * 0.21 }
        case .sleep: value = sleepScore
        case .hrv: value = hrv
        case .restingHR: value = restingHR.map(Double.init)
        case .respiratoryRate: value = respiration
        case .oxygen: value = spo2
        case .temperature: value = skinTemperatureDeviation
        case .weight: value = metrics["weight"] ?? metrics["weightKg"]
        case .steps: value = steps.map(Double.init)
        case .energy: value = calories
        case .sleepMinutes: value = totalSleepMin
        case .deep: value = deepMin
        case .rem: value = remMin
        case .efficiency: value = efficiency.map { $0 <= 1 ? $0 * 100 : $0 }
        case .sleepNeed: value = metrics["sleepNeed"] ?? metrics["noop_sleep_need_v2_min"] ?? metrics["sleep_need_min"]
        case .sleepDebt: value = metrics["sleepDebt"] ?? metrics["sleep_debt_min"]
        default: value = metrics[measure.rawValue]
        }
        guard let value, value.isFinite else { return nil }
        return value
    }

    var isReviewedHistory: Bool { model.hasPrefix("noop3") && metrics["reviewedHistory"] == 1 }

    /// A prospective plan is never a sleep score. Use only a current-model
    /// result for this wake day, before the next sync or correction is overdue.
    func tonight(at now: Date, clock: DayClock, goal: Int? = nil) -> (minutes: Int, expires: Date)? {
        guard model == MetricsEngine.modelID, !isReviewedHistory, timeZoneID == clock.calendar.timeZone.identifier,
              let base = metrics["sleepPlanGoal"], goal.map({ Double($0) == base }) ?? true,
              let stamp = metrics["asOf"], (0..<7200).contains(now.timeIntervalSince1970 - stamp),
              let wake = metrics["wake"], wake <= stamp, wake >= clock.start(of: now).timeIntervalSince1970,
              day == clock.key(now), let slept = totalSleepMin, (1...1080).contains(slept),
              let score = sleepScore, (0...100).contains(score), let strain = read(.strain),
              let naps = metrics["napMinutes"], let debt = metrics["sleepDebt"],
              let minutes = MetricsEngine.estimatedSleepMinutes(goal: base, strain: strain, napMinutes: naps, debt: debt)
        else { return nil }
        return (minutes, Date(timeIntervalSince1970: stamp + 7200))
    }

    /// Historical estimates are visible in trends. Only another explicit historical
    /// review may use them as a baseline, never a normal scoring or wake pass.
    func history(clock: DayClock, includingReviewed: Bool = false) -> DayHistory? {
        guard includingReviewed || !isReviewedHistory else { return nil }
        guard let start = clock.start(day) else { return nil }
        return DayHistory(day: start, hrv: hrv, restingHR: restingHR.map(Double.init),
                          respiratoryRate: respiration, skinTemperature: metrics["temperatureC"],
                          strain: strainVersion == 2 ? read(.strain) : nil, sleepMinutes: totalSleepMin, napMinutes: metrics["napMinutes"],
                          sleepDebtMinutes: read(.sleepDebt), efficiency: read(.efficiency).map { $0 / 100 },
                          bedtime: metrics["bedtime"].map(Date.init(timeIntervalSince1970:)),
                          wake: metrics["wake"].map(Date.init(timeIntervalSince1970:)),
                          imported: model.hasPrefix("import"), daytimeHR: metrics["daytimeHR"], recovery: recovery)
    }
}

private struct PersistedStage: Codable {
    let start, end: Double
    let stage: String
}

public extension StoredSleep {
    /// The same validity rule is used by selection, editing and wake exclusions.
    internal var validStart: Date? {
        let lower = adjustedStart ?? start
        return lower < end && end.timeIntervalSince(lower) <= 36 * 3600 ? lower : nil
    }

    func window() -> SleepWindow? {
        guard let lower = validStart else { return nil }
        var raw = stagesJSON.flatMap { try? JSONDecoder().decode([PersistedStage].self, from: Data($0.utf8)) } ?? []
        if raw.indices.dropFirst().contains(where: { raw[$0 - 1].start > raw[$0].start }) {
            raw.sort { $0.start < $1.start }
        }
        var stages: [StageInterval] = []
        stages.reserveCapacity(raw.count)
        var prior = lower
        for row in raw {
            let left = max(prior, Date(timeIntervalSince1970: row.start))
            let right = min(end, Date(timeIntervalSince1970: row.end))
            guard right > left else { continue }
            let name = row.stage.lowercased()
            let stage = name == "wake" ? .awake : StageInterval.Stage(rawValue: name) ?? .unknown
            stages.append(StageInterval(start: left, end: right, stage: stage))
            prior = right
        }
        let measured = SleepWindow.measuredMinutes(in: stages, elapsed: end.timeIntervalSince(lower))
        return SleepWindow(start: lower, end: end, isNap: origin == "nap",
                           corrected: userEdited, stages: stages, asleepMinutes: measured)
    }
}

public extension SleepWindow {
    func stored() throws -> StoredSleep {
        // The publication gate compares stored records byte-for-byte. The
        // same night must not trigger a rewrite due to JSON key order.
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(stages.map {
            PersistedStage(start: $0.start.timeIntervalSince1970, end: $0.end.timeIntervalSince1970, stage: $0.stage.rawValue)
        })
        var night = StoredSleep(start: start, end: end, stagesJSON: String(decoding: encoded, as: UTF8.self),
                                userEdited: corrected, origin: isNap ? "nap" : "noop3")
        if let asleepMinutes, end > start { night.efficiency = min(1, asleepMinutes * 60 / end.timeIntervalSince(start)) }
        return night
    }
}

/// Copies of one immutable page share at most one decoded night. A new page
/// owns its own selection, including after an edit with the same timestamps.
private struct MainNight: Sendable, Equatable {
    let index: Int
    let decoded: OSAllocatedUnfairLock<SleepWindow?>

    init?(_ nights: [StoredSleep]) {
        let eligible = nights.indices.lazy.filter { nights[$0].origin != "nap" && nights[$0].validStart != nil }
        guard let best = eligible.max(by: { a, b in
            let lhs = nights[a], rhs = nights[b]
            if lhs.userEdited != rhs.userEdited { return rhs.userEdited }
            return lhs.end.timeIntervalSince(lhs.adjustedStart ?? lhs.start)
                < rhs.end.timeIntervalSince(rhs.adjustedStart ?? rhs.start)
        }) else { return nil }
        index = best
        decoded = OSAllocatedUnfairLock(initialState: nil)
    }

    // The records themselves already participate in DayPage equality.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.index == rhs.index }
}

/// 2.0.4 WHOOP exports recorded minute totals without a stage timeline.
/// Keep them display-only, separate from live detection and Health exports.
public struct ImportedSleepTotals: Sendable {
    public let minutes: [StageInterval.Stage: Double]
    public let asleepMinutes: Double?

    fileprivate init?(_ night: StoredSleep) {
        let length = night.end.timeIntervalSince(night.start) / 60
        guard !night.userEdited, night.adjustedStart == nil, (30...960).contains(length),
              let json = night.stagesJSON, json.utf8.count <= 1024,
              let values = try? JSONDecoder().decode([String: Double].self, from: Data(json.utf8)),
              values.count == 4 else { return nil }
        var totals: [StageInterval.Stage: Double] = [:]
        for phase in [StageInterval.Stage.light, .deep, .rem, .awake] {
            guard let amount = values[phase.rawValue], (0...length).contains(amount) else { return nil }
            // v2 also encoded missing measurements as zero.
            if amount > 0 { totals[phase] = amount }
        }
        let total = totals.values.reduce(0, +)
        let asleep = total - (totals[.awake] ?? 0)
        guard asleep > 0, total <= length + 2 else { return nil }
        minutes = totals
        // Four whole-minute fields may round independently.
        asleepMinutes = total >= length - 2 && asleep <= length ? asleep : nil
    }
}

private extension DaySummary {
    func recordedClock(default current: DayClock) -> DayClock {
        guard let name = timeZoneID, name != current.calendar.timeZone.identifier,
              let zone = TimeZone(identifier: name) else { return current }
        return DayClock(zone)
    }
}

public struct DayPage: Sendable, Equatable {
    static let historyDays = 42
    // A date-line crossing can move a wake up to two date labels.
    static let adjacentDays = 2
    internal var reservedNights: [Range<Date>] = []
    fileprivate struct PinnedLoad: Sendable, Equatable {
        let token: SourceToken
        let store: ObjectIdentifier
        let series: TrainingLoadSeries
    }
    fileprivate var pinnedLoad: PinnedLoad?

    /// Owned by this exact dashboard snapshot. Never reuse a pinned series
    /// across a store reopen, source change, civil date or time zone.
    public func trainingLoad(for session: SourceSession, through date: Date, clock: DayClock) -> TrainingLoadSeries? {
        guard let pinnedLoad, pinnedLoad.token == session.token,
              pinnedLoad.store == ObjectIdentifier(session.store),
              pinnedLoad.series.calendar == clock.calendar,
              pinnedLoad.series.current.date == clock.start(of: date) else { return nil }
        return pinnedLoad.series
    }

    internal func clock(default current: DayClock) -> DayClock {
        summary?.recordedClock(default: current) ?? current
    }
    public let key: String
    public let days: [DaySummary]
    public let nights: [StoredSleep]
    public let sessions: [StoredWorkout]
    public let report: DayReport?
    public var summary: DaySummary? { days.last.flatMap { $0.day == key ? $0 : nil } }
    public let sleepDismissed: Bool
    /// nil means the caller needs a different data source or a larger window.
    /// A measured range with no matching scores is a valid empty series.
    public func recentSeries(_ metric: Measure, endingOn date: Date, length: Int, clock: DayClock) -> SignalSeries? {
        guard (1...Self.historyDays + 1).contains(length),
              metric != .heartRate && metric != .mood && metric != .hydration && metric != .caffeine,
              metric != .trainingLoad || (pinnedLoad?.series.calendar == clock.calendar && length <= TrainingLoadSeries.displayDays),
              key == clock.key(date) else { return nil }
        let lower = clock.key(clock.shifted(date, by: 1 - length))
        return SourceSession.series(metric, days: days.filter { $0.day >= lower && $0.day <= key }, clock: clock)
    }

    private let selection: MainNight?

    /// Match the selected night without decoding the stage timeline during
    /// background scheduling. A pending edit or deletion invalidates the plan.
    public func tonightMinutes(at now: Date, clock: DayClock, goal: Int) -> Int? {
        guard !sleepDismissed, let summary, let plan = summary.tonight(at: now, clock: clock, goal: goal) else { return nil }
        let stored = selection.map { nights[$0.index] }
        guard let start = stored?.validStart ?? report?.sleep?.start,
              let end = stored?.end ?? report?.sleep?.end,
              start.timeIntervalSince1970 == summary.metrics["bedtime"],
              end.timeIntervalSince1970 == summary.metrics["wake"] else { return nil }
        return plan.minutes
    }

    public var importedSleepTotals: ImportedSleepTotals? {
        guard let selection else { return nil }
        return ImportedSleepTotals(nights[selection.index])
    }

    public var mainNight: SleepWindow? {
        guard let selection else { return sleepDismissed ? nil : report?.sleep }
        return selection.decoded.withLock { window in
            if let window { return window }
            guard let value = nights[selection.index].window() else { return nil }
            // A saved total belongs to its exact bounds. Never copy a score's
            // minutes to an edit or use this display fallback for rescoring.
            if let summary, summary.metrics["bedtime"] == value.start.timeIntervalSince1970,
               summary.metrics["wake"] == value.end.timeIntervalSince1970,
               let minutes = summary.totalSleepMin, minutes != value.asleepMinutes,
               (0...(value.end.timeIntervalSince(value.start) / 60)).contains(minutes) {
                window = SleepWindow(start: value.start, end: value.end, corrected: value.corrected,
                                     stages: value.stages, asleepMinutes: minutes)
            } else {
                window = value
            }
            return window
        }
    }

    public init(key: String, days: [DaySummary] = [], nights: [StoredSleep] = [], sessions: [StoredWorkout] = [], report: DayReport? = nil, sleepDismissed: Bool = false) {
        self.key = key
        self.days = days
        self.nights = nights
        selection = MainNight(nights)
        self.sessions = sessions
        self.report = report
        self.sleepDismissed = sleepDismissed
    }
}

public extension SourceSession {
    func page(_ date: Date, clock: DayClock) async throws -> DayPage {
        try await page(date, clock: clock, displayStress: false)
    }

    internal func page(_ date: Date, clock: DayClock, displayStress: Bool, displayLoad: Bool = false) async throws -> DayPage {
        let from = clock.start(of: date), key = clock.key(from)
        let lookback = displayLoad ? TrainingLoadSeries.historyDays - 1 : DayPage.historyDays
        var history = try await store.days(from: clock.key(clock.shifted(from, by: -lookback)),
                                           through: clock.key(clock.shifted(from, by: DayPage.adjacentDays)),
                                           source: id, displayStress: displayStress)
        var pinnedLoad: DayPage.PinnedLoad?
        if displayLoad {
            let visible = clock.shifted(from, by: 1 - TrainingLoadSeries.displayDays)
            if let series = try TrainingLoadSeries.project(&history, from: visible, through: from, clock: clock) {
                pinnedLoad = DayPage.PinnedLoad(token: token, store: ObjectIdentifier(store), series: series)
            }
            let first = clock.key(clock.shifted(from, by: -DayPage.historyDays))
            history.removeAll { $0.day < first }
        }
        let report = history.last(where: { $0.day == key })?.payload
            .flatMap { try? JSONDecoder().decode(DayReport.self, from: $0) }
        var result = try await page(date, clock: clock, history: history, report: report)
        result.pinnedLoad = pinnedLoad
        return result
    }

    internal func page(_ date: Date, clock: DayClock, history: [DaySummary], report: DayReport?) async throws -> DayPage {
        let key = clock.key(date)
        let visible = history.last.map { $0.day > key } == true ? Array(history.prefix { $0.day <= key }) : history
        let summary = visible.last.flatMap { $0.day == key ? $0 : nil }
        let saved = summary?.recordedClock(default: clock) ?? clock
        let local = clock.start(of: date)
        let from = saved.calendar == clock.calendar ? local : saved.start(key) ?? local
        let end = saved.calendar.dateInterval(of: .day, for: from)?.end ?? saved.shifted(from, by: 1)
        // An overlapping historical day can own the same absolute wake. Prefer
        // its saved timestamps over the current device zone, even if the old
        // model or a reviewed day has a report but no generated sleep row.
        let zone = saved.calendar.timeZone.identifier
        let adjacent = history.suffix(2 * DayPage.adjacentDays + 1).filter {
            $0.day != key && $0.timeZoneID != nil && $0.timeZoneID != zone
        }
        var reserved: [Range<Date>] = adjacent.compactMap { row in
            guard let start = row.metrics["bedtime"], let wake = row.metrics["wake"],
                  start < wake, wake - start <= 36 * 3600 else { return nil }
            return Date(timeIntervalSince1970: start)..<Date(timeIntervalSince1970: wake)
        }
        let nights = try await store.sleep(from: from.addingTimeInterval(-1), to: end, source: id)
            .filter { night in
                guard night.end >= from, night.end < end else { return false }
                guard !adjacent.isEmpty, let start = night.validStart else { return true }
                let interval = start..<night.end
                if reserved.contains(where: { $0.overlaps(interval) || $0.lowerBound == night.start }) {
                    reserved.append(interval)
                    return false
                }
                if summary?.metrics["wake"] == night.end.timeIntervalSince1970 ||
                    summary?.metrics["bedtime"] == night.start.timeIntervalSince1970 { return true }
                // Unscored or edited rows can have no timestamp in the report.
                // A known calendar takes priority, then the earlier saved date.
                if adjacent.contains(where: { row in
                    (summary?.timeZoneID == nil || row.day < key) &&
                    row.recordedClock(default: saved).key(night.end) == row.day
                }) {
                    reserved.append(interval)
                    return false
                }
                return true
            }
        let sessions = try await store.workouts(from: from, to: end, source: id, includePayload: false)
        let hidden = try await data(in: "sleep.dismissed", for: key) != nil
        var page = DayPage(key: key, days: visible, nights: nights, sessions: sessions, report: report, sleepDismissed: hidden)
        page.reservedNights = reserved
        return page
    }

    func series(_ measure: Measure, from: Date, until: Date, clock: DayClock) async throws -> SignalSeries {
        if measure == .trainingLoad {
            let rows = try await trainingLoadDays(from: from, through: until.addingTimeInterval(-0.001), clock: clock)
            return Self.series(measure, days: rows.days, clock: clock)
        }
        if measure == .heartRate {
            let values = try await store.samples(.heartRate, from: from, to: until, source: id)
            try await check()
            return SignalSeries(values.compactMap {
                guard (25...245).contains($0.value), $0.suspect != true else { return nil }
                return SignalPoint($0.timestamp, $0.value)
            })
        }
        let rows = try await store.days(from: clock.key(from), through: clock.key(until.addingTimeInterval(-0.001)),
                                        source: id, displayStress: measure == .stress)
        try await check()
        return Self.series(measure, days: rows, clock: clock)
    }

    static func series(_ measure: Measure, days: [DaySummary], clock: DayClock) -> SignalSeries {
        SignalSeries(days.compactMap { item in
            guard let value = item.read(measure), let at = clock.start(item.day) else { return nil }
            return SignalPoint(at, value)
        })
    }
}
