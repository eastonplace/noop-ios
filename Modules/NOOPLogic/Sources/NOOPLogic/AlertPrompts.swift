import Foundation

/// Separate from daily alerts. No previous toggle grants these permissions.
public enum AlertPrompt: String, Codable, Sendable, CaseIterable, Identifiable {
    case removed, returned, movement, recharge, patterns
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .removed: "WHOOP taken off"
        case .returned: "WHOOP back on"
        case .movement: "Movement break"
        case .recharge: "Charge ahead"
        case .patterns: "Overnight changes"
        }
    }

    // No score, signal, date, workout or source identifier on the lock screen.
    public var message: String {
        switch self {
        case .removed: "Check your WHOOP fit before continuing."
        case .returned: "Your WHOOP is back in contact."
        case .movement: "Time for a movement break?"
        case .recharge: "Consider charging your WHOOP today."
        case .patterns: "Open NOOP to review your overnight patterns."
        }
    }
}

/// One verified link. The first known state initializes the timeline silently.
/// A strap lying on a table should not count toward a movement break.
public struct AlertContact: Sendable {
    private var state: Bool?
    private var since: Date?
    private var awaitingPulse = false
    public init() {}

    /// A reattachment event can arrive before the first beat. A later pulse
    /// confirms it without moving the consent or quiet-hours timestamp.
    public mutating func observe(_ worn: Bool?, pulse: Bool, at time: Date) -> (kind: AlertPrompt, at: Date)? {
        guard let worn, since.map({ time >= $0 }) ?? true else { return nil }
        if worn != state {
            guard time != since || !worn else { return nil }
            let previous = state
            state = worn
            since = time
            awaitingPulse = previous == false && worn
            if previous == true && !worn { return (.removed, time) }
        }
        guard awaitingPulse, let since else { return nil }
        guard time.timeIntervalSince(since) <= 30 else { awaitingPulse = false; return nil }
        guard pulse else { return nil }
        awaitingPulse = false
        return (.returned, since)
    }
    public func sustained(at time: Date) -> Bool {
        guard state == true, let since else { return false }
        return time.timeIntervalSince(since) >= 2700
    }
}

public struct PromptPolicy: Codable, Sendable {
    private var grants: [AlertPrompt: Date] = [:]
    private var sent: [AlertPrompt: Date] = [:]
    public init() {}
    public var empty: Bool { grants.isEmpty }
    public func enabled(_ kind: AlertPrompt) -> Bool { grants[kind] != nil }
    public mutating func set(_ kind: AlertPrompt, enabled: Bool, at now: Date) {
        grants[kind] = enabled ? now : nil
    }
    public mutating func reserve(_ kind: AlertPrompt, at now: Date) { sent[kind] = now }

    /// Hysteresis. Never re-arm from a small rebound in the battery gauge.
    public mutating func rearm(level: Int, at date: Date) -> Bool {
        guard (60...100).contains(level), let last = sent[.recharge], date > last else { return false }
        sent[.recharge] = nil
        return true
    }

    public func permits(_ kind: AlertPrompt, observed: Date, now: Date, quiet: QuietHours,
                        worn: Bool?, pulse: Bool, nextAlarm: Date?, lastRing: Date?,
                        clock: DayClock = .init()) -> Bool {
        guard let start = grants[kind], observed >= start, (0...30).contains(now.timeIntervalSince(observed)),
              !quiet.contains(clock.minute(now)),
              nextAlarm.map({ abs($0.timeIntervalSince(now)) > 1800 }) ?? true,
              lastRing.map({ now.timeIntervalSince($0) > 1800 }) ?? true else { return false }
        if let last = sent[kind], kind == .recharge || last >= clock.start(of: now) { return false }
        switch kind {
        case .removed: return worn == false
        case .returned: return worn == true && pulse
        case .movement: return worn == true && pulse && (540..<1020).contains(clock.minute(now))
        case .patterns: return worn != false && pulse && (420..<900).contains(clock.minute(now))
        case .recharge: return (480..<1260).contains(clock.minute(now))
        }
    }
}

public extension BatteryUse {
    /// Last complete day's observed drop is at least the remaining charge.
    /// Keep the existing <=15% notification independent.
    func needsChargeSoon(level: Int, at time: Date) -> Bool {
        guard !legacy, (16...40).contains(level), let recent, recent.end.charging != true,
              abs(recent.end.id.timeIntervalSince(time)) < 1, recent.end.percent == Double(level) else { return false }
        return recent.pointsPerDay >= level
    }
}

/// Motion in g. Ryan's WorkoutDetector uses the magnitude of consecutive
/// gravity differences. SedentaryDetector averages it over 240 s at 0.15 g.
/// Only consider one recent continuous 45-minute window of verified data.
public enum MovementBreak {
    public struct Sample: Sendable {
        let time: Date
        let vector: SIMD3<Double>
        public init(_ time: Date, _ x: Double, _ y: Double, _ z: Double) {
            self.time = time
            vector = SIMD3(x, y, z)
        }
    }

    public static func supported(_ rows: [Sample], now: Date) -> Bool {
        guard let last = rows.last, (0...120).contains(now.timeIntervalSince(last.time)),
              let first = rows.first, last.time.timeIntervalSince(first.time) >= 2700 else { return false }
        var floor = 1, sum = 0.0, varied = false
        for i in rows.indices {
            let row = rows[i]
            guard (0.25...2.25).contains((row.vector * row.vector).sum()) else { return false }
            guard i > 0 else { continue }
            let elapsed = row.time.timeIntervalSince(rows[i-1].time)
            guard elapsed > 0, elapsed <= 20 else { return false }
            func delta(_ index: Int) -> Double {
                let change = rows[index].vector - rows[index-1].vector
                return (change * change).sum().squareRoot()
            }
            let difference = delta(i)
            if difference > 0 { varied = true }
            sum += difference
            while row.time.timeIntervalSince(rows[floor].time) > 240 {
                sum -= delta(floor)
                floor += 1
            }
            if sum / Double(i - floor + 1) >= 0.15 { return false }
        }
        return varied
    }
}
