import Foundation
import NOOPLogic
import NOOPMetrics
@_spi(Scoring) import NOOPStorage

public extension SourceSession {
    /// Wake projection needs only a short sensor window and the active source's baseline.
    /// It does not run scoring, consume receipts, write inferred nights or act on a strap.
    func wakeEvidence(now: Date, options: DailyOptions) async throws -> WakeEvidence? {
        let clock = options.clock, day = clock.start(of: now)
        if try await data(in: "sleep.dismissed", for: clock.key(day)) != nil { return nil }
        let start = now.addingTimeInterval(-16 * 3600)
        let blocks = try await store.signalBlocks(from: start, to: now, for: token, isFive: isFive, daily: false)
        let points = try ScoringSignals(blocks, day: day, five: isFive, daily: false).samples
        let previous = try await store.days(from: clock.key(clock.shifted(day, by: -42)),
                                            through: clock.key(clock.shifted(day, by: -1)), source: id)
            .compactMap { $0.history(clock: clock) }
        // Wake evidence only vetoes overlaps with corrected sleep or naps.
        let nights = try await store.sleep(from: start, to: now, source: id).compactMap(\.wakeExclusion)
        let intervals = try await store.workouts(from: start.addingTimeInterval(-7 * 86400), to: now,
                                                 source: id, includePayload: false)
            .filter { $0.start < $0.end && $0.end > start }.map { TrainingInterval(start: $0.start, end: $0.end) }
        try await check()
        return MetricsEngine.wakeEvidence(DayInput(day: day, timeZone: clock.calendar.timeZone, asOf: now,
                   profile: options.profile, samples: points, history: previous, sleep: nights, workouts: intervals,
                   baselineReset: options.baselineReset))
    }
}

extension StoredSleep {
    var wakeExclusion: SleepWindow? {
        guard userEdited || origin == "nap", let start = validStart else { return nil }
        return SleepWindow(start: start, end: end, isNap: origin == "nap", corrected: userEdited)
    }
}
