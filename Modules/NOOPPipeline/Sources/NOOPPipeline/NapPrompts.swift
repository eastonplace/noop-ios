import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage

public extension SourceSession {
    func napPromptsEnabled() async throws -> Bool {
        guard !store.isIsolated else { return false }
        return try await load(Bool.self, in: "review", for: "suggestNaps") ?? false
    }

    func setNapPrompts(_ enabled: Bool) async throws {
        let legacy = try await verifyReviewSource()
        guard !store.isIsolated, (source.kind == "liveBLE" && source.peripheralID != nil) || legacy
        else { throw StorageError.protectedRecord }
        try await save(enabled, in: "review", for: "suggestNaps")
    }

    /// Visible day only, never a history scan. The 11:00 earliest midpoint
    /// requires both the second half of the window and an awake transition.
    func napPrompts(on day: Date, clock: DayClock, now: Date = Date()) async throws -> [SleepSuggestion] {
        guard try await napPromptsEnabled(), (0...32_503_680_000).contains(day.timeIntervalSince1970),
              (0...32_503_680_000).contains(now.timeIntervalSince1970),
              let from = clock.occurrence(8 * 60, on: day),
              let earliest = clock.occurrence(11 * 60 + 54, on: day),
              let until = clock.occurrence(21 * 60 + 5, on: day), now >= earliest else { return [] }
        let results = try await sleepSuggestions(on: day, clock: clock, optedIn: true,
                                                 now: min(until, now), napStart: from)
        return try await napPromptsEnabled() ? results : []
    }
}
