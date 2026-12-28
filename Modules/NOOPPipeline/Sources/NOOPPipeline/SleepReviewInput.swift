import Foundation
import NOOPLogic
import NOOPMetrics
@_spi(Scoring) import NOOPStorage

public extension SourceSession {
    /// Query only after the separate, source-scoped review opt-in. There is no
    /// score update, automatic sleep insertion or write to the sensor ledger.
    func sleepSuggestions(on day: Date, clock: DayClock, optedIn: Bool, now: Date = Date()) async throws
        -> [SleepSuggestion] {
        try await sleepSuggestions(on: day, clock: clock, optedIn: optedIn, now: now, napStart: nil)
    }

    internal func sleepSuggestions(on day: Date, clock: DayClock, optedIn: Bool, now: Date,
                                   napStart: Date?) async throws -> [SleepSuggestion] {
        guard optedIn, (0...32_503_680_000).contains(day.timeIntervalSince1970),
              (0...32_503_680_000).contains(now.timeIntervalSince1970) else { return [] }
        let midnight = clock.start(of: day)
        let key = clock.key(midnight)
        let end = min(now, clock.shifted(midnight, by: 1))
        guard end > midnight else { return [] }
        let legacy = try await verifyReviewSource()
        guard (source.kind == "liveBLE" && source.peripheralID != nil) || legacy else { return [] }
        let revision = try await store.editRevision(source: id)
        let start = midnight.addingTimeInterval(-18 * 3600)
        let hidden = try await data(in: "sleep.dismissed", for: key) != nil
        let known = try await store.sleep(from: start, to: end, source: id)
        if napStart != nil {
            guard !hidden, known.contains(where: { $0.origin != "nap" && $0.end >= midnight }),
                  try await !store.hasSleepDeletion(from: midnight, to: clock.shifted(midnight, by: 1), for: token),
                  try await !store.days(from: key, through: key, source: id).contains(where: \.isReviewedHistory)
            else { return [] }
        }
        let samples = try await reviewSamples(from: napStart ?? start, to: end, legacy: legacy,
                                              wearStart: start)
        try await check()
        guard !samples.isEmpty else { return [] }
        let records = try await store.workouts(from: start.addingTimeInterval(-7 * 86400), to: end,
                                                source: id, includePayload: false)
        guard known.count < 1000, records.count < 2000 else { throw StorageError.invalid("sleep review span") }
        // Only spans matter. Do not decode stage arrays, Lift receipts or route data.
        let nights = known.map {
            let adjusted = $0.adjustedStart ?? $0.start
            let protected = napStart != nil && $0.origin == "nap" ? min($0.start, adjusted) : adjusted
            return SleepWindow(start: protected, end: $0.end, isNap: $0.origin == "nap", corrected: $0.userEdited)
        }
        let workouts = records.compactMap { item -> TrainingInterval? in
            guard item.end > start, item.start < item.end else { return nil }
            return TrainingInterval(start: item.start, end: item.end)
        }
        let input = DayInput(day: midnight, timeZone: clock.calendar.timeZone, asOf: end, profile: AthleteProfile(),
                             samples: samples, sleep: nights, workouts: workouts, detectSleep: !hidden)
        try await check()
        let review = MetricsEngine.sleepReview(input, optedIn: optedIn, automaticNaps: napStart != nil)
        let dismissed = try await load([HiddenSleep].self, in: "sleep.dismissed", for: "preview-\(key)") ?? []
        guard try await store.editRevision(source: id) == revision else { throw StorageError.concurrentChange }
        try await check()
        return review.candidates.filter { item in
            !dismissed.contains(where: { $0.suppresses(item) })
        }
    }

    /// Pass the same captured SourceSession used to present the prompt. A
    /// replacement lease, even on the same device, must never receive this write.
    func dismissSleepSuggestion(_ item: SleepSuggestion, clock: DayClock) async throws {
        let legacy = try await verifyReviewSource()
        guard (source.kind == "liveBLE" && source.peripheralID != nil) || legacy else { throw StorageError.invalid("unverified sleep owner") }
        let key = "preview-\(clock.key(item.end))"
        for _ in 0..<3 {
            let current = try await data(in: "sleep.dismissed", for: key)
            var hidden = try current.map { try JSONDecoder().decode([HiddenSleep].self, from: $0) } ?? []
            if hidden.contains(where: { $0.suppresses(item) }) { return }
            hidden.append(HiddenSleep(start: item.start, end: item.end, nap: item.kind == .nap))
            let change = BlobChange(namespace: "sleep.dismissed", id: key, data: try JSONEncoder().encode(hidden))
            try await check()
            if try await store.compareAndSet(change, expected: current, for: token) { return }
        }
        throw StorageError.concurrentChange
    }

    internal func verifyReviewSource() async throws -> Bool {
        try await check()
        guard source.brand.uppercased() == "WHOOP", ["liveBLE", "historyBLE"].contains(source.kind),
              try await store.activeSource() == source else { throw StorageError.staleSource }
        return try await store.hasLegacySource(id)
    }

    private func reviewSamples(from start: Date, to end: Date, legacy: Bool, wearStart: Date) async throws -> [MetricSample] {
        var result = [MetricSample]()
        var cursor = start
        var offWrist = false
        // Keep the temporary dictionary to four hours. Re-read one gravity
        // second for the derivative across block boundaries.
        while cursor < end {
            try await check()
            let stop = min(end, cursor.addingTimeInterval(4 * 3600))
            var stream = InputStream(day: cursor)
            var wear = [SensorSample]()
            for kind in [SampleKind.heartRate, .gravity, .motion, .worn] {
                try Task.checkCancellation()
                let from = kind == .worn && cursor == start ? wearStart
                    : kind == .gravity ? cursor.addingTimeInterval(-1) : cursor
                let rows = try await store.samples(kind, from: from, to: stop, source: id, limit: 100_000)
                guard rows.count < 100_000 else { throw StorageError.invalid("sleep review signal density") }
                let values = rows.filter { row in
                    guard row.suspect != true else { return false }
                    if kind == .worn && row.value != 0 && row.value != 1 { return false }
                    if kind == .motion && row.value < 0 { return false }
                    switch row.transport {
                    case "historical", "realtime", "standard", "raw": return true
                    case "event": return kind == .worn
                    case "legacy": return legacy
                    case "whoop4_historical", "whoop4_realtime", "whoop4_standard_2a37": return !isFive
                    case "whoop5_historical", "whoop5_realtime", "whoop5_standard_2a37": return isFive
                    default: return false
                    }
                }
                if kind == .worn { wear = values }
                stream.append(values)
            }
            var index = 0
            for sample in try stream.finish(beats: []) where sample.at >= cursor {
                while index < wear.count, wear[index].timestamp < sample.at.addingTimeInterval(1) {
                    offWrist = wear[index].value == 0
                    index += 1
                }
                if !offWrist { result.append(sample) }
            }
            // A final off-wrist event may be the last sample of the block.
            if let last = wear.last { offWrist = last.value == 0 }
            cursor = stop
        }
        return result
    }
}

private struct HiddenSleep: Codable {
    let start, end: Date
    let nap: Bool

    func suppresses(_ item: SleepSuggestion) -> Bool {
        guard (item.kind == .nap) == nap else { return false }
        let common = min(end, item.end).timeIntervalSince(max(start, item.start))
        let shorter = min(end.timeIntervalSince(start), item.end.timeIntervalSince(item.start))
        return shorter > 0 && common >= shorter / 2
    }
}
