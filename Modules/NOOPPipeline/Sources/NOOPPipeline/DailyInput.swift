import Foundation
import NOOPLogic
import NOOPMetrics
@_spi(Scoring) import NOOPStorage
import NOOPTraining

/// Builds one value per sampled second plus all valid beat intervals. Raw optical/thermal counts
/// deliberately have no calibrated output. Explicit off-wrist readings mask that instant.
struct InputStream {
    private struct Frame {
        var pulse: Double?
        var temperature: Double?
        var oxygen: Double?
        var respiration: Double?
        var motion: Double?
        var offWrist = false
        var pulsePriority = -1
        var stepCounter: Int?
        var activityClass: Int?
    }
    private var samples: [Int: Frame] = [:]
    private var previous: (second: Int, vector: SIMD3<Double>)?
    private(set) var steps: [StepReading] = []
    let today: Int

    init(day: Date) { today = Int(day.timeIntervalSince1970) }

    mutating func append(_ values: [SensorSample]) {
        for point in values where point.suspect != true && point.value.isFinite {
            let second = Int(point.timestamp.timeIntervalSince1970.rounded(.down))
            switch point.kind {
            case .heartRate:
                guard (30...240).contains(point.value) else { continue }
                let priority = point.transport.contains("historical") ? 3 :
                    (point.transport.contains("realtime") ? 2 : (point.transport == "healthKit" ? 0 : 1))
                if priority >= samples[second, default: Frame()].pulsePriority {
                    samples[second, default: Frame()].pulse = point.value
                    samples[second, default: Frame()].pulsePriority = priority
                }
            case .gravity:
                if let y = point.secondary, let z = point.tertiary {
                    let vector = SIMD3(point.value, y, z)
                    if let previous, previous.second == second - 1 {
                        let delta = vector - previous.vector
                        let g = sqrt((delta * delta).sum())
                        if g.isFinite { samples[second, default: Frame()].motion = min(g, 1) }
                    }
                    previous = (second, vector)
                }
            case .motion: samples[second, default: Frame()].motion = max(0, min(point.value, 1))
            case .skinTemperature: samples[second, default: Frame()].temperature = point.value
            case .respiration: samples[second, default: Frame()].respiration = point.value
            case .spo2: samples[second, default: Frame()].oxygen = point.value
            case .worn:
                if point.value == 0 { samples[second, default: Frame()].offWrist = true }
            case .stepCounter:
                if (0...65_535).contains(point.value) {
                    let counter = Int(point.value)
                    let previous = samples[second]?.stepCounter
                    samples[second, default: Frame()].stepCounter = previous == nil || previous == counter ? counter : -1
                }
            case .activityClass:
                if (0...255).contains(point.value) {
                    samples[second, default: Frame()].activityClass = Int(point.value)
                }
            default: break
            }
        }
    }

    mutating func finish(beats: [SensorSample]) throws -> [MetricSample] {
        var output = [MetricSample]()
        let times = samples.keys.sorted()
        output.reserveCapacity(times.count + beats.count)
        var beat = 0
        func appendBeat(_ row: SensorSample) {
            if row.suspect != true, samples[Int(floor(row.timestamp.timeIntervalSince1970))]?.offWrist != true {
                output.append(MetricSample(at: row.timestamp, rrMilliseconds: row.value, beatOrdinal: row.ordinal))
            }
        }
        for (i, t) in times.enumerated() {
            if i.isMultiple(of: 2048) { try Task.checkCancellation() }
            guard let row = samples[t] else { continue }
            let instant = Date(timeIntervalSince1970: Double(t))
            while beat < beats.count, beats[beat].timestamp < instant {
                appendBeat(beats[beat])
                beat += 1
            }
            if let counter = row.stepCounter, t >= today {
                steps.append(StepReading(at: instant, counter: row.offWrist ? -1 : counter, activityClass: row.activityClass))
            }
            if !row.offWrist {
                output.append(.init(at: instant, heartRate: row.pulse, motion: row.motion,
                                    respiratoryRate: row.respiration, skinTemperature: row.temperature, oxygen: row.oxygen))
            }
        }
        while beat < beats.count {
            appendBeat(beats[beat])
            beat += 1
        }
        return output
    }
}

/// Linear merge of compact second-level observations and original beat timestamps.
/// An hour boundary can split a gravity derivative but never a full second of HR.
struct ScoringSignals {
    let samples: [MetricSample]
    let steps: [StepReading]

    init(_ blocks: [SignalBlock], day: Date, five: Bool, daily: Bool) throws {
        let midnight = Int(day.timeIntervalSince1970)
        // WHOOP 5 selects once across the exact requested span. WHOOP 4 already chose
        // a winner per complete UTC hour, even if the app only requested part of it.
        let best = blocks.lazy.map(\.beatRank).min()
        func retain(_ block: SignalBlock) -> Bool { daily && (!five || block.beatRank == best) }
        var count = 0, capacity = 0
        for block in blocks {
            if retain(block) { count += block.beats.count }
            capacity += block.frames.count
        }
        guard count < 500_000 else { throw StorageError.invalid("beat window") }
        var values = [MetricSample]()
        var steps = [StepReading]()
        values.reserveCapacity(capacity + count)
        var previous: SignalBlock?
        for block in blocks {
            try Task.checkCancellation()
            let motionAtBoundary = block.initialMotion(previous: previous)
            let beats = retain(block) ? block.beats : []
            var next = 0
            for index in block.frames.indices {
                let frame = block.frames[index]
                let t = index + block.start
                let instant = Date(timeIntervalSince1970: Double(t))
                let motion = frame.motion ?? (index == 0 ? motionAtBoundary : nil)
                let currentDay = daily && t >= midnight
                if currentDay, let counter = frame.counter {
                    steps.append(.init(at: instant, counter: frame.offWrist ? -1 : counter, activityClass: frame.activityClass))
                }
                if !frame.offWrist, frame.pulse != nil || motion != nil || daily && frame.hasVitals ||
                    currentDay && (frame.counter != nil || frame.activityClass != nil) {
                    values.append(.init(at: instant, heartRate: frame.pulse, motion: motion,
                                        respiratoryRate: daily ? frame.respiration : nil,
                                        skinTemperature: daily ? frame.temperature : nil, oxygen: daily ? frame.oxygen : nil))
                }
                while next < beats.count, beats[next].at.timeIntervalSince1970 < Double(t + 1) {
                    let beat = beats[next]
                    next += 1
                    if !frame.offWrist {
                        values.append(.init(at: beat.at, rrMilliseconds: beat.milliseconds, beatOrdinal: beat.ordinal))
                    }
                }
            }
            previous = block
        }
        self.samples = values
        self.steps = steps
    }
}

public struct DailyOptions: Sendable {
    public let profile: AthleteProfile
    public let clock: DayClock
    public let ticksPerStep: Double
    public let modelStart: String
    public let baselineReset: Date?
    public let personalStress: Bool
    public init(profile: AthleteProfile, clock: DayClock = .init(), ticksPerStep: Double = 1,
                modelStart: String, baselineReset: Date? = nil, personalStress: Bool = false) {
        self.profile = profile
        self.clock = clock
        self.ticksPerStep = (0.5...100).contains(ticksPerStep) ? ticksPerStep : 1
        self.modelStart = modelStart
        self.baselineReset = baselineReset
        self.personalStress = personalStress
    }
}

extension SourceSession {
    /// Lazy display-only read for a protected day. Never add this to the scoring
    /// frontier. Read just the selected local daytime, retaining the same signal
    /// precedence, off-wrist mask and workout periods used for measured days.
    public func legacyStress(for date: Date, asOf now: Date, options: DailyOptions) async throws -> [StressPoint] {
        try await check()
        let clock = options.clock
        let key = clock.key(date)
        let rows = try await store.days(from: key, through: key, source: id, displayStress: true)
        guard let row = rows.first, row.fromLegacyStore, row.payload == nil else { return [] }
        let page = try await page(date, clock: clock, history: rows, report: nil)
        let local = page.clock(default: clock)
        guard let day = local.start(key),
              let start = local.calendar.date(bySettingHour: 6, minute: 0, second: 0, of: day),
              let stop = local.calendar.date(bySettingHour: 22, minute: 0, second: 0, of: day) else { return [] }
        let end = min(now, stop)
        guard end > start else { return [] }
        let periods = try await intervals(page.sessions.filter { $0.start < end && $0.end > start },
                                          profile: nil, through: now)
        let blocks = try await store.signalBlocks(from: start, to: end, for: token, isFive: isFive,
                                                  daily: true, stressOnly: true)
        let signals = try ScoringSignals(blocks, day: day, five: isFive, daily: true)
        let input = DayInput(day: day, timeZone: local.calendar.timeZone, asOf: now, profile: options.profile,
                             samples: signals.samples, sleep: page.nights.compactMap { $0.window() },
                             workouts: periods, detectSleep: false)
        let points = MetricsEngine.relativeStressHistory(input)
        try Task.checkCancellation()
        try await check()
        return points
    }

    func makeInput(date: Date, now: Date, options: DailyOptions, page: DayPage,
                   reviewOwner: HistoryReview.Owner? = nil) async throws -> DayInput? {
        let clock = page.clock(default: options.clock)
        let day = clock.calendar == options.clock.calendar ? clock.start(of: date) : clock.start(page.key)
        guard let day else { return nil }
        let start = day.addingTimeInterval(-18 * 3600)
        let end = min(clock.calendar.dateInterval(of: .day, for: day)?.end ?? clock.shifted(day, by: 1), now)
        guard end > day else { return nil }
        // An earlier as-of (for example a clock correction) cannot supersede a
        // completed generated night when the previous wake is outside this read.
        if let wake = page.summary?.metrics["wake"], wake > end.timeIntervalSince1970,
           page.nights.contains(where: { $0.origin == "noop3" && !$0.userEdited && $0.end.timeIntervalSince1970 == wake }) {
            return nil
        }
        let pages = try await store.signalBlocks(from: start, to: end, for: token, isFive: isFive, daily: true)
        // A sealed review cannot use an unverified pulse, even if the
        // ordinary display would prefer a different reading that second.
        if let reviewOwner, pages.contains(where: { $0.unverifiedPulse || ($0.legacyPulse && reviewOwner != .legacy) }) {
            return nil
        }
        let inputs = try ScoringSignals(pages, day: day, five: isFive, daily: true)
        let sensorValues = inputs.samples
        // A delayed WHOOP block may refine our own provisional sleep. Keep corrections authoritative.
        let nights = page.nights.filter { $0.userEdited || $0.origin != "noop3" }.compactMap { $0.window() }
        let hidden = page.sleepDismissed
        guard !nights.isEmpty || sensorValues.last.map({ $0.at >= day }) == true || !page.sessions.isEmpty || page.summary?.model == MetricsEngine.modelID else { return nil }
        let rawSteps = StepCounter.steps(inputs.steps, ticksPerStep: options.ticksPerStep)
        let workouts = try await intervals(page.sessions, profile: options.profile, through: now)
        let history = page.days.filter { $0.day < page.key }.compactMap {
            $0.history(clock: clock, includingReviewed: reviewOwner != nil)
        }
        let health = try await load(HealthTotals.self, in: "health", for: page.key)
        var input = DayInput(day: day, timeZone: clock.calendar.timeZone, asOf: end, profile: options.profile,
                        samples: sensorValues, history: history, sleep: nights, workouts: workouts,
                        steps: rawSteps ?? health?.steps, activeEnergyKcal: health?.active,
                        basalEnergyKcal: health?.basal, detectSleep: !hidden, baselineReset: options.baselineReset,
                        personalStress: options.personalStress)
        input.reservedNights = page.reservedNights
        if !hidden, !nights.contains(where: { !$0.isNap }), !sensorValues.isEmpty || !page.nights.isEmpty {
            // Same bounded lookback as wake evidence. Only load a recording's split
            // periods when its bounds actually intersect the overnight signal window.
            let prior = try await store.workouts(from: start.addingTimeInterval(-7 * 86400), to: day,
                                                source: id, includePayload: false).filter { $0.end > start }
            input.sleepOnlyWorkouts = try await intervals(prior, profile: nil, through: now)
        }
        try await check()
        return input
    }

    private func intervals(_ rows: [StoredWorkout], profile: AthleteProfile?, through now: Date) async throws -> [NOOPMetrics.TrainingInterval] {
        var workouts = [NOOPMetrics.TrainingInterval]()
        for row in rows where row.start < row.end {
            // File imports carry route and chart data only. Avoid loading a full GPS
            // attachment just to discover that it has neither Lift sets nor split periods.
            let routeOnly = row.origin.hasPrefix("import.") && !["import.hevy", "import.liftosaur"].contains(row.origin)
            let activity = routeOnly ? nil : try await loadRecorded(row.id)
            // Sensor reads stop at midnight. A saved Lift can finish later
            // and its one load still belongs to the original start date.
            let owner = profile != nil && row.end <= now ? row.start : nil
            let load = owner == nil ? 0 : (profile.flatMap { activity?.muscularLoad($0) } ?? 0)
            let periods = activity?.workingPeriods ?? []
            if periods.isEmpty {
                workouts.append(.init(start: row.start, end: row.end, muscularLoad: load, completedWorkoutStart: owner))
            } else {
                for (i, period) in periods.enumerated() {
                    workouts.append(.init(start: period.start, end: period.end, muscularLoad: i == 0 ? load : 0,
                                           completedWorkoutStart: i == 0 ? owner : nil))
                }
            }
        }
        return workouts
    }
}

public struct HealthTotals: Codable, Sendable, Equatable {
    public let active, basal, weight: Double?
    public let steps: Int?
    public init(active: Double?, basal: Double?, weight: Double?, steps: Int?) {
        self.active = active
        self.basal = basal
        self.weight = weight
        self.steps = steps
    }
}

extension SourceSession {
    /// On upgrade day the canonical row may belong to an earlier model.
    /// Give Today an explicitly labeled, read-only estimate from source signals.
    public func currentStrain(for date: Date, now: Date, options: DailyOptions) async throws -> Double? {
        let clock = options.clock
        guard clock.key(date) == clock.key(now) else { return nil }
        let current = try await page(date, clock: clock)
        guard let saved = current.summary, saved.model != MetricsEngine.modelID,
              !current.sessions.isEmpty, saved.timeZoneID == nil || saved.timeZoneID == clock.calendar.timeZone.identifier,
              let input = try await makeInput(date: date, now: now, options: options, page: current) else { return nil }
        let report = MetricsEngine.evaluate(input)
        try await check()
        guard report.coverageSeconds >= 600 else { return nil }
        return report.strain
    }
}
