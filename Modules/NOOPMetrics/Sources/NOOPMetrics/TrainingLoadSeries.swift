import Foundation

/// A display window over saved daily strain. The preceding 42 civil days
/// allow the first visible point to use the same history as a fresh report.
public struct TrainingLoadSeries: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        case noData, missingDay, gap, insufficient, building, established
    }
    public enum Tendency: Equatable, Sendable { case easing, holding, building, spiking }

    public struct Day: Identifiable, Equatable, Sendable {
        public var id: Date { date }
        public let date: Date
        public let strain: Double?
        public let load: TrainingLoad?
        public let isSaved: Bool
    }

    public static let displayDays = 42
    public static let historyDays = displayDays * 2
    public let calendar: Calendar
    public let days: [Day]
    public let state: State
    /// Observations in the model's current run, not a count of calendar slots.
    public let measuredDays: Int
    public let strainTarget: Double?
    public var current: Day { days[days.count - 1] }
    public var acuteChange: Double? { change(\.acute) }
    public var chronicChange: Double? { change(\.chronic) }

    /// Keys are local starts of day, using the supplied calendar. All
    /// measurements and estimates are on the same 0...21 strain scale.
    public init(through date: Date, calendar: Calendar, strains: [Date: Double],
                saved: [Date: TrainingLoad] = [:], reviewed: [Date: Double] = [:], strainTarget: Double? = nil) {
        self.calendar = calendar
        self.strainTarget = strainTarget.valid(0...21)
        let end = calendar.startOfDay(for: date)
        let dates = (1 - Self.historyDays...0).map { offset in
            calendar.startOfDay(for: calendar.date(byAdding: .day, value: offset, to: end) ?? end)
        }
        let scores = dates.map { strains[$0].valid(0...21) }
        var points = [Day]()
        var measured = 0
        for index in dates.indices.suffix(Self.displayDays) {
            let day = dates[index]
            // Reviewed estimates can be shown on their own day, but their
            // strain never enters another day's ordinary scoring window.
            let stored = saved[day].flatMap { $0.valid ? $0 : nil }
            let strain = scores[index] ?? (stored == nil ? nil : reviewed[day].valid(0...21))
            let load: TrainingLoad?
            if strain == nil {
                // A saved estimate or a previous observation cannot fill an empty day.
                load = nil
                measured = 0
            } else if let stored {
                load = stored
                measured = stored.measuredDays
            } else {
                (load, measured) = TrainingLoad.estimate(from: 0, through: Self.displayDays) { scores[index - $0] }
            }
            points.append(Day(date: day, strain: strain, load: load, isSaved: strain != nil && stored != nil))
        }
        days = points
        measuredDays = measured
        if measured >= Self.displayDays { state = .established }
        else if measured >= 14 { state = .building }
        else if !scores.contains(where: { $0 != nil }) && !points.contains(where: \.isSaved) { state = .noData }
        else if measured == 0 { state = .missingDay }
        else if scores.lazy.compactMap({ $0 }).count > measured { state = .gap }
        else { state = .insufficient }
    }

    private func change(_ key: KeyPath<TrainingLoad, Double>) -> Double? {
        guard let now = current.load, let prior = days[days.count - 8].load else { return nil }
        return now[keyPath: key] - prior[keyPath: key]
    }

    /// Hypothetical next day, never published into the score history.
    public func projection(strain: Double) -> TrainingLoad? {
        guard let load = current.load, (0...21).contains(strain) else { return nil }
        let next = TrainingLoad.step(acute: load.acute, chronic: load.chronic, strain: strain)
        return TrainingLoad(acute: next.acute, chronic: next.chronic, measuredDays: min(91, load.measuredDays + 1))
    }
}

extension TrainingLoad {
    fileprivate var valid: Bool {
        (14...91).contains(measuredDays) && (0...21).contains(acute) && (0...21).contains(chronic)
    }

    public var ratio: Double? {
        guard valid, chronic > 0.021 else { return nil }
        return acute / chronic
    }

    public var tendency: TrainingLoadSeries.Tendency? {
        guard let value = ratio?.hundredths else { return nil }
        if value < 0.8 { return .easing }
        if value < 1 { return .holding }
        if value < 1.3 { return .building }
        return .spiking
    }

    private static let acuteFactor = -expm1(-1.0 / 7)
    private static let chronicFactor = -expm1(-1.0 / 42)

    fileprivate static func step(acute: Double, chronic: Double, strain: Double) -> (acute: Double, chronic: Double) {
        (acute + acuteFactor * (strain - acute), chronic + chronicFactor * (strain - chronic))
    }

    /// Shared by daily scoring and read-only history. Up to two missing
    /// days decay a primed model but never count as measured rest days.
    static func estimate(from first: Int, through last: Int = 90, strain: (Int) -> Double?) -> (TrainingLoad?, Int) {
        var values = [Double?](), skipped = 0, measured = 0
        for i in first...last {
            let load = strain(i).valid(0...21)
            if load == nil {
                skipped += 1
                if skipped > 2 { break }
                if values.isEmpty { continue }
            } else {
                measured += 1
                skipped = 0
            }
            values.append(load)
        }
        guard measured >= 14 else { return (nil, measured) }
        var priming = 0, acute = 0.0, chronic = 0.0
        for value in values.reversed() {
            if priming < 7 {
                guard let value else { continue }
                acute += value / 7
                chronic = acute
                priming += 1
            } else {
                (acute, chronic) = step(acute: acute, chronic: chronic, strain: value ?? 0)
            }
        }
        return (TrainingLoad(acute: acute, chronic: chronic, measuredDays: measured), measured)
    }
}
