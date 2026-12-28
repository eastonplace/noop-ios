import Foundation

/// Background history polling only. Does not stop live readings, change strap
/// firmware settings, or delay a user request, reconnect or a failed transfer.
public struct SyncPolicy: Sendable, Equatable {
    public var powerSaving: Bool
    public var hourly: Bool
    public var threshold: Int {
        didSet { threshold = Self.checkedThreshold(threshold) }
    }
    public var minutes: Int {
        didSet { minutes = Self.checkedInterval(minutes) }
    }

    public init(powerSaving: Bool = false, hourly: Bool = false, threshold: Int = 20, minutes: Int = 15) {
        self.powerSaving = powerSaving
        self.hourly = hourly
        self.threshold = Self.checkedThreshold(threshold)
        self.minutes = Self.checkedInterval(minutes)
    }

    public func backgroundMinutes(battery: Int?, charging: Bool = false) -> Int {
        guard powerSaving else { return minutes }
        if hourly { return 60 }
        guard !charging, let battery, (0...threshold).contains(battery) else { return minutes }
        return max(45, minutes)
    }

    private static func checkedThreshold(_ value: Int) -> Int {
        (10...35).contains(value) && value.isMultiple(of: 5) ? value : 20
    }

    private static func checkedInterval(_ value: Int) -> Int {
        [15, 30, 60].contains(value) ? value : 15
    }
}

extension StrapClient {
    public var isCharging: Bool? { ready?.charging }

    public func setSyncPolicy(_ policy: SyncPolicy) {
        guard syncPolicy != policy else { return }
        syncPolicy = policy
        if let c = ready { scheduleMaintenance(c) }
    }

    /// Called on an opportunistic iOS background refresh. Leave an active
    /// workout, in-flight commit and scheduled retry alone.
    @discardableResult public func syncIfDue() -> Bool {
        guard allowsHistory, !historyHeld else { return false }
        if syncPending { return true }
        guard let c = ready, !workout,
              c.lastHistory.duration(to: .now) >= .seconds(periodicSeconds(c, background: true))
        else { return false }
        requestHistory(c)
        return syncPending
    }

    func maintenanceSeconds(_ c: Connection) -> Int {
        workout ? 180 : periodicSeconds(c, background: background)
    }

    public var backgroundMinutes: Int {
        guard let c = ready else { return syncPolicy.backgroundMinutes(battery: nil) }
        return periodicSeconds(c, background: true) / 60
    }

    private func periodicSeconds(_ c: Connection, background: Bool) -> Int {
        let base = background
            ? syncPolicy.backgroundMinutes(battery: c.level, charging: c.charging == true) * 60
            : 180
        // Only completed, empty attempts count. A manual sync or reconnect
        // always bypasses the floor. Never extend background polling past 1h.
        let multiplier = c.emptyTransfers < 3 ? 1 : (c.emptyTransfers == 3 ? 2 : 4)
        return min(3600, base * multiplier)
    }
}
