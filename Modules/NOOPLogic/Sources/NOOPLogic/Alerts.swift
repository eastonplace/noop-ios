import Foundation

public enum Notice: String, Codable, Sendable, CaseIterable, Identifiable {
    case morning, target, reachedTarget, windDown, workout, lowBattery, disconnected, plan, journal, weekly, batteryFull
    public var id: String { rawValue }
    public static let essentials: Set<Notice> = [.morning, .target, .windDown, .workout, .lowBattery, .disconnected]
    public var title: String {
        switch self {
        case .morning: "Morning summary"
        case .target: "Daily strain target"
        case .reachedTarget: "Strain target reached"
        case .windDown: "Wind-down"
        case .workout: "Workout summary"
        case .lowBattery: "Low battery"
        case .disconnected: "Disconnected for 30 minutes"
        case .plan: "Planned workouts"
        case .journal: "Journal check-in"
        case .weekly: "Weekly review"
        case .batteryFull: "Fully charged"
        }
    }
}

public struct AlertPreferences: Codable, Equatable, Sendable {
    public var enabled: Set<Notice>
    public var quiet: QuietHours
    public var showDetails: Bool
    public var windDownLead: Int
    public var wake: Int
    public var journalTime: Int
    public var journalDays: Set<Int>
    public var weeklyTime: Int
    public var weeklyDay: Int
    public var planLead: Int
    public var paused: Bool
    public init(enabled: Set<Notice> = [], quiet: QuietHours = .init(), showDetails: Bool = false,
                windDownLead: Int = 30, wake: Int = 420, journalTime: Int = 1200,
                journalDays: Set<Int> = [], weeklyTime: Int = 1080, weeklyDay: Int = 1,
                planLead: Int = 30, paused: Bool = false) {
        self.enabled = enabled
        self.quiet = quiet
        self.showDetails = showDetails
        self.windDownLead = windDownLead
        self.wake = wake
        self.journalTime = journalTime
        self.journalDays = journalDays
        self.weeklyTime = weeklyTime
        self.weeklyDay = weeklyDay
        self.planLead = planLead
        self.paused = paused
    }
}

public struct AlertFact: Equatable, Sendable {
    public let kind: Notice
    public let occurrence: String
    public let observed: Date
    public let expires: Date
    public let source: String
    public let destination: String
    public let summary: String
    public let details: String?
    public init(_ kind: Notice, occurrence: String, observed: Date, expires: Date, source: String,
                destination: String, summary: String, details: String? = nil) {
        self.kind = kind
        self.occurrence = occurrence
        self.observed = observed
        self.expires = expires
        self.source = source
        self.destination = destination
        self.summary = summary
        self.details = details
    }
}

public struct AlertReceipt: Sendable, Equatable, Codable {
    public let key: String
    public let sent: Date
    public let coaching: Bool
    public init(key: String, sent: Date, coaching: Bool) {
        self.key = key
        self.sent = sent
        self.coaching = coaching
    }
}

public enum AttentionPolicy {
    public enum Verdict: Equatable, Sendable {
        case submit, off, permission, wrongSource, expired, alreadySent, quiet, waitForWake, training, limit
    }

    public static func evaluate(_ fact: AlertFact, preferences: AlertPreferences, history: [AlertReceipt],
                                source: String, permission: Bool, awake: Bool, active: Bool,
                                now: Date, clock: DayClock = .init()) -> Verdict {
        guard preferences.enabled.contains(fact.kind) else { return .off }
        guard fact.source == source, !source.isEmpty else { return .wrongSource }
        guard fact.observed <= now, fact.expires > now else { return .expired }
        guard permission else { return .permission }
        guard !history.contains(where: { $0.key == fact.occurrence }) else { return .alreadySent }
        guard !preferences.quiet.contains(clock.minute(now)) else { return .quiet }
        if fact.kind == .reachedTarget && active { return .training }
        if fact.kind == .morning || fact.kind == .target {
            guard !preferences.paused else { return .off }
            guard awake else { return .waitForWake }
            guard !active else { return .training }
            let week = history.filter { $0.coaching && now.timeIntervalSince($0.sent) < 7 * 86_400 }
            if week.count >= 10 || week.filter({ clock.calendar.isDate($0.sent, inSameDayAs: now) }).count >= 2
                || week.contains(where: { now.timeIntervalSince($0.sent) < 3 * 3600 }) {
                return .limit
            }
        }
        return .submit
    }
}

public struct MorningEvidence: Sendable {
    public let source, day: String
    public let wake: Date
    public let recovery, sleep, strainTarget: Double?
    public let scoreIsCurrent: Bool

    public init(source: String, day: String, wake: Date, recovery: Double?, sleep: Double?,
                strainTarget: Double?, scoreIsCurrent: Bool) {
        self.source = source
        self.day = day
        self.wake = wake
        self.recovery = recovery
        self.sleep = sleep
        self.strainTarget = strainTarget
        self.scoreIsCurrent = scoreIsCurrent
    }

    /// Combine simultaneous choices so the target isn't dropped by the three-hour attention limit.
    public func facts(now: Date, clock: DayClock, choices: Set<Notice>,
                      units: DisplayUnits = .init()) -> [AlertFact] {
        guard scoreIsCurrent, !source.isEmpty, clock.key(wake) == day, clock.key(now) == day,
              (0..<21_600).contains(now.timeIntervalSince(wake)),
              let recovery, (0...100).contains(recovery), let sleep, (0...100).contains(sleep) else { return [] }
        let validTarget = strainTarget.flatMap { (0...21).contains($0) && choices.contains(.target) ? $0 : nil }
        let morning = choices.contains(.morning)
        guard morning || validTarget != nil else { return [] }
        var lines: [String] = []
        if morning { lines.append("Recovery \(Int(recovery.rounded()))% · Sleep \(Int(sleep.rounded()))%") }
        if let validTarget { lines.append("Target strain \(units.value(validTarget, .strain, units: true))") }
        let generic = morning ? "Your morning summary is ready." : "Your daily training target is ready."
        return [AlertFact(morning ? .morning : .target, occurrence: "morning.\(source).\(day)",
                          observed: wake, expires: wake.addingTimeInterval(21_600), source: source,
                          destination: "noop://today/\(day)", summary: generic, details: lines.joined(separator: " · "))]
    }
}


/// The first observation of a day sets a baseline. Replaying old scores,
/// changing the target or attaching a library can never earn a notification.
public struct TargetProgress: Codable, Equatable, Sendable {
    private let source, day: String
    private let target: Double
    private let below: Bool
    private let at: Date

    public init?(source: String, day: String, strain: Double?, target: Double?, computed: Double?,
                 measured: Date?, now: Date, clock: DayClock = .init()) {
        guard let target, target > 0, target <= 21, let strain, (0...21).contains(strain),
              !source.isEmpty, let computed, computed.isFinite, let measured,
              (0...900).contains(now.timeIntervalSince1970 - computed),
              (-2...900).contains(now.timeIntervalSince(measured)),
              clock.key(now) == day, clock.key(measured) == day else { return nil }
        let at = Date(timeIntervalSince1970: computed)
        guard clock.key(at) == day else { return nil }
        self.source = source
        self.day = day
        self.target = target
        self.at = at
        below = strain < target
    }

    public func advances(_ previous: Self?) -> Bool {
        guard let previous else { return true }
        return previous.source != source || previous.day != day || at > previous.at
    }

    public func crossing(after previous: Self?, units: DisplayUnits) -> AlertFact? {
        guard let previous, previous.source == source, previous.day == day, previous.target == target,
              at > previous.at, previous.below, !below else { return nil }
        return AlertFact(.reachedTarget, occurrence: "reached.\(source).\(day)", observed: at,
                         expires: at.addingTimeInterval(900), source: source, destination: "noop://today/\(day)",
                         summary: "You reached today’s strain target.",
                         details: "You reached today’s target of \(units.value(target, .strain, units: true)) strain.")
    }
}
