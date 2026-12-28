import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage

public extension DayReport {
    func summary(input: DayInput, clock: DayClock) throws -> DaySummary {
        var value = DaySummary(day: clock.key(day), model: modelID, timeZoneID: clock.calendar.timeZone.identifier,
                               recovery: recovery, strain: strain.map { min(100, max(0, $0 * 100 / 21)) },
                               sleepScore: sleepScore, strainVersion: 2)
        value.hrv = hrv
        value.restingHR = restingHR.map { Int($0.rounded()) }
        value.totalSleepMin = sleep?.asleepMinutes
        value.respiration = respiratoryRate
        value.spo2 = oxygen
        value.steps = input.steps
        value.calories = calories
        value.metrics["stress"] = stress
        value.metrics["daytimeHR"] = daytimeHR
        value.metrics["sleepNeed"] = sleepNeedMinutes
        value.metrics["sleepDebt"] = sleepDebtMinutes
        value.metrics["target"] = strainTarget
        value.metrics["temperatureC"] = skinTemperature
        value.metrics["trainingLoad"] = trainingLoad?.acute
        value.metrics["napMinutes"] = napMinutes
        value.metrics["asOf"] = input.asOf.timeIntervalSince1970
        // Only the open day can inform tonight. A fresh score timestamp alone
        // cannot distinguish a live reading from a replay of old packets.
        if let sleep, sleepScore != nil, strain != nil, coverageSeconds >= 600,
           let goal = input.profile.sleepGoalMinutes, (420...570).contains(goal),
           clock.key(input.asOf) == value.day,
           clock.key(sleep.end) == value.day {
            let cutoff = max(sleep.end, input.asOf.addingTimeInterval(-900))
            // ScoringSignals is chronological, including RR-only frames.
            for sample in input.samples.reversed() {
                if sample.at < cutoff { break }
                if sample.at < input.asOf, let bpm = sample.heartRate, (30...240).contains(bpm) {
                    value.metrics["sleepPlanGoal"] = goal
                    break
                }
            }
        }
        if let skinTemperature {
            let baseline = input.history.compactMap(\.skinTemperature).suffix(21)
            if baseline.count > 2 {
                value.skinTemperatureDeviation = skinTemperature - baseline.reduce(0, +) / Double(baseline.count)
            }
        }
        if let sleep {
            value.metrics["bedtime"] = sleep.start.timeIntervalSince1970
            value.metrics["wake"] = sleep.end.timeIntervalSince1970
            if let asleep = sleep.asleepMinutes, sleep.end > sleep.start {
                value.efficiency = min(1, asleep * 60 / sleep.end.timeIntervalSince(sleep.start))
            }
            func minutes(_ stage: StageInterval.Stage) -> Double? {
                let match = sleep.stages.filter { $0.stage == stage }
                guard !match.isEmpty else { return nil }
                return match.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) } / 60
            }
            value.deepMin = minutes(.deep)
            value.lightMin = minutes(.light)
            value.remMin = minutes(.rem)
        }
        value.payload = try JSONEncoder().encode(self)
        return value
    }
}

extension SourceSession {
    func summary(for report: DayReport, input: DayInput, clock: DayClock, page: DayPage) async throws -> DaySummary {
        var summary = try report.summary(input: input, clock: clock)
        summary.exerciseCount = page.sessions.count
        if let weight = try await load(HealthTotals.self, in: "health", for: page.key)?.weight {
            summary.metrics["weight"] = weight
        }
        return summary
    }
}

/// A single writer evaluates a source in chronological order. A caller awaiting a
/// correction waits for *its own* publication, even when an older pass is running.
public actor ScoringService {
    public enum Reason: Int, Sendable { case background, backgroundSync, foreground, sync, manual, workout, correction }
    private struct Request {
        let source: SourceSession
        let options: DailyOptions
        let reason: Reason
        let now: Date
        let reply: CheckedContinuation<Bool, Error>
        let id: UUID
    }

    private var waiting = [Request]()
    private var current = [Request]()
    private var worker: Task<Void, Never>?
    private var mostRecent: (token: SourceToken, time: Date, revision: Int64, unfinished: Bool)?
    private let pageSize: Int

    public init() { pageSize = 4 }
    init(pageSize: Int) { self.pageSize = max(1, pageSize) }

    @discardableResult
    public func refresh(_ source: SourceSession, options: DailyOptions, reason: Reason, now: Date = Date()) async throws -> Bool {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reply in
                waiting.append(Request(source: source, options: options, reason: reason, now: now, reply: reply, id: id))
                startNext()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        if let n = waiting.firstIndex(where: { $0.id == id }) {
            waiting.remove(at: n).reply.resume(throwing: CancellationError())
        } else if let n = current.firstIndex(where: { $0.id == id }) {
            current.remove(at: n).reply.resume(throwing: CancellationError())
            if current.isEmpty { worker?.cancel() }
        }
    }

    private func startNext() {
        guard worker == nil, let first = waiting.first else { return }
        current = Array(waiting.prefix { $0.source.token == first.source.token })
        waiting.removeFirst(current.count)
        var reason = current.map(\.reason).max { $0.rawValue < $1.rawValue } ?? first.reason
        if reason == .foreground, current.contains(where: { $0.reason == .backgroundSync }) { reason = .sync }
        let newest = current.last ?? first
        let time = current.map(\.now).max() ?? first.now
        worker = Task {
            let result: Result<Bool, Error>
            do {
                result = .success(try await run(newest.source, options: newest.options, reason: reason, now: time))
            } catch { result = .failure(error) }
            for request in current { request.reply.resume(with: result) }
            current.removeAll(keepingCapacity: true)
            worker = nil
            startNext()
        }
    }

    private func run(_ source: SourceSession, options: DailyOptions, reason: Reason, now: Date) async throws -> Bool {
        try await source.check()
        let force = reason.rawValue >= Reason.manual.rawValue
        let bounded = reason == .background || reason == .backgroundSync
        let spacing: TimeInterval = reason == .background ? 1800 : 60
        if reason == .background || reason == .foreground, let mostRecent, mostRecent.token == source.token,
           !mostRecent.unfinished || reason == .background {
            let elapsed = now.timeIntervalSince(mostRecent.time)
            if elapsed >= 0, elapsed < spacing,
               try await source.store.editRevision(source: source.id) == mostRecent.revision { return false }
        }
        var updated = false
        var retries = 0
        repeat {
            do {
                let batch = try await source.store.analysisBatch(for: source.token, until: now,
                                                                  zone: options.clock.calendar.timeZone.identifier)
                guard force || batch.hasWork else {
                    if mostRecent?.token == source.token { mostRecent?.unfinished = false }
                    break
                }
                let result = try await evaluate(source, options: options, batch: batch, now: now, forced: force,
                                                onePage: bounded)
                updated = updated || result.updated
                if updated || result.unfinished {
                    mostRecent = (source.token, now, batch.revision, result.unfinished || batch.resume != nil)
                }
                if bounded { break }
                // On resumption, also drain any packets received after the saved high-water mark.
                if batch.resume == nil { break }
            } catch StorageError.concurrentChange where retries < 2 {
                retries += 1
                try Task.checkCancellation()
            }
        } while true
        return updated
    }

    private func evaluate(_ source: SourceSession, options: DailyOptions, batch: AnalysisBatch,
                          now: Date, forced: Bool, onePage: Bool) async throws -> (updated: Bool, unfinished: Bool) {
        let clock = options.clock
        var frontier = try await ScoringFrontier(source, batch: batch, options: options, now: now, forced: forced)
        var window = ScoringWindow()
        var changed = false
        repeat {
            try Task.checkCancellation()
            var summaries = [DaySummary]()
            var nights = [StoredSleep]()
            var replaced = [Date]()
            for _ in 0..<pageSize {
                guard let key = frontier.next() else { break }
                guard let date = clock.start(key), date <= now else { throw StorageError.invalid("analysis day") }
                guard let page = try await window.page(date, source: source, clock: clock),
                      let input = try await source.makeInput(date: date, now: now, options: options, page: page) else { continue }
                let report = MetricsEngine.evaluate(input)
                let summary = try await source.summary(for: report, input: input, clock: page.clock(default: clock), page: page)
                if summary.history(clock: clock) != page.summary?.history(clock: clock) {
                    try await frontier.changed(date, source: source)
                }
                window.replace(summary)
                summaries.append(summary)
                guard !page.sleepDismissed,
                      !page.nights.contains(where: { $0.origin != "nap" && ($0.userEdited || $0.origin != "noop3") })
                else { continue }
                let generated = page.nights.filter { $0.origin == "noop3" && !$0.userEdited }
                if let night = report.sleep, !night.corrected {
                    let stored = try night.stored()
                    if generated != [stored] {
                        replaced.append(contentsOf: generated.map(\.start))
                        nights.append(stored)
                    }
                } else if report.sleep == nil, page.summary?.model == MetricsEngine.modelID, !generated.isEmpty {
                    // Absence of a detection alone can mean a partial sync. Only retire
                    // a fully elapsed night directly contradicted by a recorded period.
                    let periods = input.sleepExclusions
                    for prior in generated where prior.end <= input.asOf &&
                        periods.contains(where: { $0.start < prior.end && $0.end > prior.start }) {
                        replaced.append(prior.start)
                    }
                }
            }
            try await source.check()
            try await source.store.publish(summaries, receipts: [], for: source.token, expecting: batch.revision, sleep: nights,
                                           replacingAutoStarts: replaced, batch: batch, remaining: frontier.remaining)
            changed = changed || !summaries.isEmpty
            if onePage { break }
            await Task.yield()
        } while !frontier.isEmpty
        return (changed, !frontier.isEmpty)
    }
}
