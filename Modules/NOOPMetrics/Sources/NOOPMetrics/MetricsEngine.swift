import Foundation

public enum MetricsEngine {
    /// Version tag belongs on every newly published result. read existing days
    /// with their original provenance rather than applying this model silently.
    public static let modelID = "noop3.1-training.1"

    /// Pure batch entry point. Run off the main actor, once per source revision.
    /// No device access, persistence, global caches, or reads of the wall clock.
    public static func evaluate(_ input: DayInput) -> DayReport {
        let bounds = DayBounds(input)
        let series = Series(input.samples, in: bounds)
        let history = History(input, bounds: bounds)
        let preferred = input.profile.restingHR.valid(30...120)
            ?? history.recoveryRows.reversed().compactMap { $0.row.restingHR.valid(30...120) }.first
        let analyzer = SleepAnalysis(series, bounds: bounds)
        let night = analyzer.main(input: input, resting: preferred)
        let sleepPlan = history.sleepPlan(profile: input.profile, night: night)
        let napMinutes = analyzer.naps(input.sleep, excluding: night)
        let vitals = NightVitals(night: night, series: series)
        let readiness = Readiness(history: history, hrv: vitals.worn ? vitals.hrv : nil, resting: vitals.rest,
                                  respiration: vitals.resp, temperature: vitals.temp, sleep: sleepPlan.score)
        let maximum = input.profile.effectiveMaximumHR
        let rest = vitals.rest.valid(30...120) ?? preferred ?? 60
        // Series already ends before min(asOf, next local midnight).
        // Overnight readings still inform sleep and recovery, but their
        // load belongs to the calendar day on which they were measured.
        let first = Int(bounds.start.timeIntervalSince1970)
        var activity = ActivityMeter(maximumHR: maximum, restingHR: rest)
        // Only observed intervals fully inside a finished session qualify.
        // Sweep once so overlapping workouts never duplicate heart load.
        let periods = input.workouts.filter { ($0.completedWorkoutStart ?? $0.start) >= bounds.start && $0.start < $0.end && $0.end <= bounds.until }
            .sorted { $0.start < $1.start }
        var cursor = 0, previous = -Double.infinity, activeEnd = -Double.infinity
        for point in series.pulses where point.second >= first {
            while cursor < periods.count, periods[cursor].start.timeIntervalSince1970 <= previous {
                activeEnd = max(activeEnd, periods[cursor].end.timeIntervalSince1970)
                cursor += 1
            }
            activity.add(point, workout: Double(point.second) < activeEnd)
            previous = Double(point.second)
        }
        let strength = input.workouts.reduce(0.0) { result, session in
            let owner = session.completedWorkoutStart ?? session.start
            guard owner >= bounds.start, owner < bounds.until, owner <= session.start, session.start < session.end,
                  session.completedWorkoutStart != nil || session.end <= input.asOf,
                  session.muscularLoad.isFinite, session.muscularLoad > 0 else { return result }
            return result + min(36, session.muscularLoad)
        }
        let strain = activity.daily(slept: vitals.worn ? night?.asleepMinutes : nil,
                                    steps: input.steps, active: input.activeEnergyKcal, strength: strength)
        let stress = daytimeStress(series, bounds: bounds, night: night, workouts: input.workouts,
                                    personal: history.personalHR)
        let pending = detectActivity(series.pulses, bounds: bounds, night: night, workouts: input.workouts,
                                     maxHR: maximum, rest: rest)
        let target = history.trainingTarget(recovery: readiness.score, sleep: night?.asleepMinutes, need: sleepPlan.need)
        let calories = EnergyModel.dayTotal(input, bounds, series.pulses, maxHR: maximum, rest: rest)
        return DayReport(
            modelID: modelID, day: bounds.start,
            recovery: readiness.score, strain: strain, sleepScore: sleepPlan.score,
            hrv: vitals.hrv, restingHR: vitals.rest, respiratoryRate: vitals.resp,
            skinTemperature: vitals.temp, oxygen: vitals.oxygen,
            calories: calories, stress: stress.relative, strainTarget: target,
            sleep: night, sleepNeedMinutes: sleepPlan.need, sleepDebtMinutes: sleepPlan.debt,
            napMinutes: napMinutes, baselineNights: readiness.nights,
            coverageSeconds: activity.coverageSeconds, zoneSeconds: activity.zoneSeconds,
            stressHistory: stress.points, daytimeHR: stress.aggregate,
            usesPersonalStress: history.personalHR != nil && !stress.points.isEmpty,
            // A planning baseline may use the last observed day. A chart point
            // belongs only to a measured day, including a measured zero.
            activities: pending, trainingLoad: strain.flatMap { history.load(through: $0) },
            fitness: FitnessEstimate(history: history, profile: input.profile),
            hrvTrend: HRVTrend(history: history, tonight: vitals.worn ? vitals.hrv : nil, reset: input.baselineReset),
            recoveryDrivers: readiness.drivers)
    }

    private struct NightVitals {
        var hrv, rest, resp, temp, oxygen: Double?
        var worn = false
        init(night: SleepWindow?, series: Series) {
            guard let night else { return }
            let first = Int(night.start.timeIntervalSince1970.rounded(.up))
            let end = Int(night.end.timeIntervalSince1970.rounded(.up))
            guard first < end else { return }
            rest = BeatAnalysis.resting(series.pulses, from: first, until: end)
            if rest != nil, (night.asleepMinutes ?? 0) >= 60 {
                // At least one distinct pulse per ten seconds of the main night
                // on average. A single covered bin cannot validate a whole night.
                let required = (end - first) / 10
                var count = 0
                for p in series.pulses where p.second >= first && p.second < end {
                    count += 1
                    if count >= required { worn = true; break }
                }
            }
            hrv = BeatAnalysis.nightly(series.beats, from: first, until: end)
            var breath = [Double](), skin = [Double](), spo2 = [Double]()
            for row in series.ordered where row.at >= night.start && row.at < night.end {
                if let x = row.respiratoryRate.valid(4...40) { breath.append(x) }
                if let x = row.skinTemperature.valid(20...42) { skin.append(x) }
                if let x = row.oxygen.valid(50...100) { spo2.append(x) }
            }
            resp = breath.average
            temp = skin.average
            oxygen = spo2.average
        }
    }

    /// A read-only relative timeline for pre-model dates with recorded sleep.
    /// No sleep inference, baseline update, or daily score publication.
    public static func relativeStressHistory(_ input: DayInput) -> [StressPoint] {
        let bounds = DayBounds(input)
        let series = Series(input.samples, in: bounds)
        let night = SleepAnalysis.recordedNight(input.sleep, bounds: bounds)
        return daytimeStress(series, bounds: bounds, night: night, workouts: input.workouts, personal: nil).points
    }

    private static func daytimeStress(_ series: Series, bounds: DayBounds,
                                      night: SleepWindow?, workouts: [TrainingInterval], personal: Double?)
        -> (points: [StressPoint], aggregate: Double?, relative: Double?) {
        var groups: [(at: Date, bpm: Double, rmssd: Double?)] = []
        var hr = 0, rr = 0
        // Traverse absolute hours in local-day order. Repeated 01:00 hours have
        // distinct dates, and the missing spring hour never receives a bucket.
        var cursor = bounds.start
        while cursor < bounds.until {
            let stop = min(cursor.addingTimeInterval(3600), bounds.until)
            defer { cursor = stop }
            let hour = bounds.calendar.component(.hour, from: cursor)
            guard (6..<22).contains(hour) else { continue }
            let start = max(cursor, night?.end ?? cursor)
            guard start < stop else { continue }
            let from = Int(start.timeIntervalSince1970.rounded(.up)), to = Int(stop.timeIntervalSince1970.rounded(.up))
            let blocked = workouts.filter { $0.start < stop && $0.end > start }
            while hr < series.pulses.count && series.pulses[hr].second < from { hr += 1 }
            var sum = 0.0, count = 0
            while hr < series.pulses.count && series.pulses[hr].second < to {
                let p = series.pulses[hr]
                if !blocked.contains(where: { $0.start <= p.date && $0.end > p.date }) {
                    sum += p.bpm
                    count += 1
                }
                hr += 1
            }
            guard count >= 300 else { continue }
            while rr < series.beats.count && series.beats[rr].second < from { rr += 1 }
            let mark = rr
            while rr < series.beats.count && series.beats[rr].second < to { rr += 1 }
            // Do not splice a workout out of a continuous HRV series.
            let rmssd = blocked.isEmpty ? BeatAnalysis.rmssd(series.beats[mark..<rr]) : nil
            groups.append((cursor, sum / Double(count), rmssd))
        }
        let aggregate = groups.map(\.bpm).percentile(0.10)
        guard groups.count >= 2 || personal != nil else { return ([], aggregate, nil) }
        func reference(_ samples: [Double], _ quantile: Double) -> (Double, Double) {
            guard let mean = samples.average else { return (0, 0) }
            let baseline = samples.count >= 4 ? (samples.percentile(quantile) ?? mean) : mean
            let variance = samples.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) } / Double(samples.count)
            return (baseline, variance.squareRoot())
        }
        let (calm, spread) = reference(groups.map(\.bpm), 0.25)
        let (high, variation) = reference(groups.compactMap(\.rmssd), 0.75)
        var relative: Double?
        let points = groups.map { group in
            var z = spread > 0.0001 ? (group.bpm - calm) / spread : 0
            if let rmssd = group.rmssd, variation > 0.0001 { z += (high - rmssd) / variation }
            if groups.count >= 2 { relative = 3 / (1 + exp(-z)) }
            if let personal { z = (group.bpm - personal) * log(2) / 15 }
            return StressPoint(at: group.at, score: 3 / (1 + exp(-z)))
        }
        return (points, aggregate, relative)
    }

    /// Candidates need explicit confirmation. Any stored overlap wins.
    private static func detectActivity(_ pulses: [Pulse], bounds: DayBounds, night: SleepWindow?,
                                       workouts: [TrainingInterval], maxHR: Double, rest: Double) -> [ActivityCandidate] {
        let cutoff = rest + 0.5 * (maxHR - rest)
        var result = [ActivityCandidate](), first: Pulse?, last: Pulse?
        var total = 0.0, peak = 0.0, count = 0
        func finish() {
            defer { first = nil; last = nil; total = 0; peak = 0; count = 0 }
            guard let first, let last else { return }
            let duration = last.second - first.second
            guard duration >= 300, count >= 20, count * 15 >= duration,
                  !workouts.contains(where: { $0.start < last.date && $0.end > first.date }) else { return }
            result.append(.init(start: first.date, end: last.date, peakHR: peak, averageHR: total / Double(count)))
        }
        let start = Int(max(bounds.start, night?.end ?? bounds.start).timeIntervalSince1970)
        for p in pulses where p.second >= start {
            if let last, p.second - last.second > 90 { finish() }
            if p.bpm < cutoff { continue }
            if first == nil { first = p }
            last = p
            peak = max(peak, p.bpm)
            total += p.bpm
            count += 1
        }
        if let last, !bounds.current || bounds.until.timeIntervalSince(last.date) > 90 { finish() }
        return result
    }
}
