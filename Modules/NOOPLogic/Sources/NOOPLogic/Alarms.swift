import Foundation

/// Decodes the existing v1 wake schedules. Empty weekdays mean every day, 1 is Sunday.
public struct WakeSchedule: Codable, Equatable, Identifiable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        case exactTime, sleepGoal, inTheGreen
        public var label: String {
            switch self {
            case .exactTime: "Exact time"
            case .sleepGoal: "Sleep goal"
            case .inTheGreen: "In the green"
            }
        }
    }
    public let id: UUID
    public var enabled: Bool
    public var minutes: Int
    public var weekdays: Set<Int>
    public var mode: Mode

    public init(id: UUID = UUID(), enabled: Bool = true, minutes: Int = 420,
                weekdays: Set<Int> = [], mode: Mode = .exactTime) {
        self.id = id
        self.enabled = enabled
        self.minutes = minutes
        self.weekdays = weekdays
        self.mode = mode
    }

    public var valid: Bool {
        (0..<1440).contains(minutes) && weekdays.allSatisfy { (1...7).contains($0) }
    }
}

public struct AlarmOccurrence: Sendable, Equatable {
    public let id: UUID
    public let date: Date
    public let mode: WakeSchedule.Mode

    /// After a firmware fire event, advance even if the event slightly preceded the minute boundary.
    public static func next(_ schedules: [WakeSchedule], after now: Date, consumed: Date? = nil,
                            clock: DayClock = .init()) -> Self? {
        var earliest: Self?
        let lower = max(now, consumed ?? now)
        for entry in schedules where entry.enabled && entry.valid {
            guard let date = clock.next(entry.minutes, weekdays: entry.weekdays, after: lower),
                  earliest.map({ date < $0.date }) ?? true else { continue }
            earliest = Self(id: entry.id, date: date, mode: entry.mode)
        }
        return earliest
    }

    public func canWakeEarlier(at now: Date, observed: Date?, minutesAsleep: Double?,
                               need: Double?, lowerRecoveryBound: Double?) -> Bool {
        guard let observed, (0...900).contains(now.timeIntervalSince(observed)),
              (10...1800).contains(date.timeIntervalSince(now)) else { return false }
        switch mode {
        case .exactTime: return false
        case .sleepGoal:
            guard let need, need.isFinite, need > 0, let minutesAsleep, minutesAsleep.isFinite else { return false }
            return minutesAsleep >= need
        case .inTheGreen:
            guard let lowerRecoveryBound else { return false }
            return (67...100).contains(lowerRecoveryBound)
        }
    }
}

/// Tracks the request and the evidence independently. A write result alone is never confirmation.
public struct AlarmTracker: Sendable {
    public enum Command: Equatable, Sendable { case none, clear, arm(Date) }
    public private(set) var requested: Date?
    public private(set) var confirmed: Date?
    public private(set) var attempts = 0
    public private(set) var awaitingClear = false
    /// Readback applies only to this connection and the most recent request.
    public private(set) var cleared = false
    private var sentAt = Date.distantPast

    public init() {}

    public mutating func resetConnection() {
        confirmed = nil
        cleared = false
        attempts = 0
        sentAt = .distantPast
    }

    public mutating func plan(_ next: Date?, connected: Bool, now: Date) -> Command {
        if requested != next {
            awaitingClear = requested != nil && next == nil
            requested = next
            resetConnection()
        }
        guard connected, attempts < 3, now.timeIntervalSince(sentAt) >= 15 else { return .none }
        if let next {
            guard next > now, confirmed != next else { return .none }
            sentAt = now
            attempts += 1
            return .arm(next)
        }
        guard awaitingClear else { return .none }
        sentAt = now
        attempts += 1
        return .clear
    }

    public mutating func requireClear() {
        requested = nil
        awaitingClear = true
        resetConnection()
    }

    @discardableResult
    public mutating func receive(_ date: Date?) -> Bool {
        if let date, let requested, abs(date.timeIntervalSince(requested)) <= 2 {
            confirmed = requested
            return true
        }
        if date == nil && awaitingClear && attempts > 0 {
            cleared = true
            awaitingClear = false
            confirmed = nil
            return true
        }
        return false
    }
}
