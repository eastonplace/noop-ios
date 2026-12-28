import Foundation
import NOOPLogic
import NOOPStorage

public extension SourceSession {
    var supportsCycleLog: Bool {
        !store.isIsolated && source.brand.uppercased() == "WHOOP" &&
        ["liveBLE", "historyBLE"].contains(source.kind) &&
        ((source.kind == "liveBLE" && source.peripheralID != nil) || store.legacyUpgrade != nil)
    }

    func cycleLog() async throws -> CycleHistory {
        try await check()
        return try await store.cycleHistory(for: token)
    }

    func applyCycleChange(_ change: CycleHistory.Change, reviewing old: CycleHistory,
                          clock: DayClock, now: Date = Date()) async throws -> CycleHistory {
        try await check()
        return try await store.changeCycle(change, reviewing: old, through: clock.key(now), for: token)
    }
}

public extension CycleHistory {
    /// Civil-day differences between adjacent logged dates, even across
    /// daylight saving changes. No interpolation, current phase, or forecast.
    func interval(endingAt index: Int, clock: DayClock) -> Int? {
        guard index > 0, index < starts.count,
              let start = clock.start(starts[index - 1]), let end = clock.start(starts[index]) else { return nil }
        return clock.calendar.dateComponents([.day], from: start, to: end).day
    }
}
