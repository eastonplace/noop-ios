import Foundation

/// Source selection is the caller's responsibility. Deduplicate by local day,
/// prefer measured over imported values, and never use today as its own baseline.
struct History {
    let bounds: DayBounds
    let days: [Int: DayHistory]
    let personalHR: Double?
    let recoveryRows: [(ago: Int, row: DayHistory)]
    init(_ input: DayInput, bounds: DayBounds) {
        self.bounds = bounds
        var byDay = [Int: DayHistory]()
        let earliest = bounds.offset(-90)
        for day in input.history where day.day >= earliest && day.day < bounds.start {
            let offset = bounds.daysAgo(day.day)
            if byDay[offset]?.imported == false && day.imported { continue }
            byDay[offset] = day
        }
        days = byDay
        let cutoff = input.baselineReset.flatMap {
            $0.isTimelineDate && $0 < bounds.until ? bounds.calendar.startOfDay(for: $0) : nil
        }
        var daytime = Baseline(minimumSpread: 3)
        if input.personalStress {
            for i in (1...30).reversed() {
                guard let row = byDay[i], !row.imported, row.day >= (cutoff ?? earliest),
                      let bpm = row.daytimeHR.valid(35...160) else { continue }
                daytime.append(bpm, age: i)
            }
        }
        personalHR = daytime.usable ? daytime.mean : nil
        let retireImports = byDay.values.filter {
            !$0.imported && $0.hrv.valid(5...250) != nil && $0.day >= (cutoff ?? earliest)
        }.count >= 14
        recoveryRows = (1...21).reversed().compactMap { i in
            guard let row = byDay[i], row.day >= (cutoff ?? earliest),
                  !retireImports || !row.imported else { return nil }
            return (i, row)
        }
    }

    func baseline(_ key: KeyPath<DayHistory, Double?>, _ range: ClosedRange<Double>, floor: Double) -> Baseline {
        var state = Baseline(minimumSpread: floor)
        for (i, row) in recoveryRows {
            if let value = row[keyPath: key].valid(range) { state.append(value, age: i) }
        }
        return state
    }

    func load(through current: Double? = nil) -> TrainingLoad? {
        TrainingLoad.estimate(from: current == nil ? 1 : 0) { $0 == 0 ? current : days[$0]?.strain }.0
    }

    func trainingTarget(recovery: Double?, sleep: Double?, need: Double) -> Double? {
        guard let score = recovery, let sleep, sleep > 0 else { return nil }
        let recent = (1...14).compactMap { days[$0]?.strain.valid(0...21) }
        guard recent.count >= 7, (1...3).contains(where: { days[$0]?.strain.valid(0...21) != nil }),
              let usual = recent.percentile(0.5) else { return nil }
        let band = score.rounded() < 34 ? 0.6 : (score.rounded() < 67 ? 0.85 : 1.05)
        var target = usual * band * (0.7 + 0.3 * min(1, sleep / need))
        if let trend = load(), trend.chronic > 0.021, trend.acute > trend.chronic * 1.2 {
            target *= max(0.7, trend.chronic * 1.2 / trend.acute)
        }
        return min(target, 21)
    }

    func sleepPlan(profile: AthleteProfile, night: SleepWindow?) -> SleepPlan {
        let recent = (1...14).compactMap { days[$0]?.sleepDebtMinutes.valid(0...300) }
        var debt = recent.first ?? 0
        // Accept stores with no recorded debt by replaying up to fourteen dated nights.
        let goal = profile.sleepGoalMinutes.valid(1...1440)?.limited(420...570)
        let learned = (1...42).compactMap { i -> Double? in
            guard let row = days[i], let previous = days[i+1],
                  row.efficiency.valid(0.85...1) != nil, previous.strain.valid(0...7.35) != nil,
                  previous.sleepDebtMinutes.valid(0...30) != nil else { return nil }
            return row.sleepMinutes.valid(240...720)
        }
        let base = goal ?? (learned.count >= 7 ? (learned.percentile(0.75) ?? 480).limited(480...570) : 480)
        func core(_ prior: DayHistory?) -> Double {
            SleepPlan.core(base: base, strain: prior?.strain, napMinutes: prior?.napMinutes)
        }
        func balance(_ sleep: Double?, _ core: Double) -> Double {
            guard let sleep = sleep.valid(1...1080) else { return debt }
            return (debt + max(-90, core.hundredths - sleep)).limited(0...300).hundredths
        }
        if recent.isEmpty {
            for i in (1...14).reversed() { debt = balance(days[i]?.sleepMinutes, core(days[i + 1])) }
        }
        let coreSleep = core(days[1])
        let need = min(630, coreSleep + 0.25 * debt).hundredths
        let nextDebt = balance(night?.asleepMinutes, coreSleep)
        guard let window = night, let asleep = window.asleepMinutes, asleep > 0 else {
            return SleepPlan(need: need, debt: nextDebt, score: nil)
        }
        let efficiency = min(1, 60 * asleep / window.end.timeIntervalSince(window.start))
        let regularity = consistency(night: window)
        let coverage = regularity == nil ? 0.80 : 0.90
        // No unvalidated low-stress quality input. The V2 coverage ceiling applies.
        let logScore = 0.70 * log(min(1, asleep / need)) + 0.10 * log(efficiency) + 0.10 * log(regularity ?? 1)
        let score = 100 * min(coverage, exp(logScore / coverage))
        return SleepPlan(need: need, debt: nextDebt, score: score.hundredths)
    }

    private func consistency(night: SleepWindow) -> Double? {
        let times = (1...14).compactMap { i -> (Date, Date)? in
            guard let row = days[i], let start = row.bedtime, let end = row.wake, start.isTimelineDate,
                  end > start, end < bounds.start, bounds.calendar.isDate(row.day, inSameDayAs: end) else { return nil }
            return (start, end)
        }.prefix(4)
        guard times.count == 4 else { return nil }
        func angle(_ d: Date) -> Double {
            let c = bounds.calendar
            let minutes = 60 * c.component(.hour, from: d) + c.component(.minute, from: d)
            return Double(minutes) * .pi / 720
        }
        func distance(_ current: Date, _ prior: [Date]) -> Double {
            let a = prior.map(angle)
            let mean = atan2(a.map(sin).reduce(0,+), a.map(cos).reduce(0,+))
            return (angle(current) - mean).remainder(dividingBy: 2 * .pi) * 720 / .pi
        }
        let onset = distance(night.start, times.map(\.0))
        let wake = distance(night.end, times.map(\.1))
        return (10_000 * exp(-(onset*onset + wake*wake) / (4*90*90))).rounded() / 10_000
    }
}

extension MetricsEngine {
    /// Same equation as scored sleep, evaluated one wake day ahead. A goal
    /// outside the model's baseline range stays a user goal, never clamped
    /// into a different recommendation. Missing load is not a rest day.
    public static func estimatedSleepMinutes(goal: Double, strain: Double, napMinutes: Double,
                                             debt: Double) -> Int? {
        guard (420...570).contains(goal), (0...21).contains(strain), (0...1440).contains(napMinutes),
              (0...300).contains(debt) else { return nil }
        let core = SleepPlan.core(base: goal, strain: strain, napMinutes: napMinutes)
        return Int(min(630, core + 0.25 * debt).hundredths.rounded())
    }
}

struct SleepPlan {
    static func core(base: Double, strain: Double?, napMinutes: Double?) -> Double {
        func response(_ value: Double) -> Double { 1 / (1 + exp((62 - value) / 11.5)) }
        let extra = strain.valid(0...21).map {
            60 * (response($0 / 0.21) - response(0)) / (response(100) - response(0))
        } ?? 0
        let credit = min(90, 0.8 * (napMinutes.valid(0...1440) ?? 0))
        // V2 rounds the combined need once. Its debt ledger separately
        // consumes the rounded core from the published breakdown.
        return (base + extra - credit).limited(390...630)
    }

    let need, debt: Double
    let score: Double?
}

/// Personal 21-calendar-day baseline. Clamp large single jumps, reopen the
/// adaptation window after three successive outliers in the same direction.
struct Baseline {
    private let floor: Double
    private var streak = 0, acceptedAge = Int.max
    private(set) var mean = 0.0, spread: Double, count = 0
    var usable: Bool { count >= 4 && acceptedAge <= 14 }
    // The historical Recovery fold stops before today. Yesterday is age 1
    // with zero intervening nights. Wake and stress still use literal age.
    var usableForRecovery: Bool { count >= 4 && acceptedAge - 1 <= 14 }
    init(minimumSpread: Double) { floor = minimumSpread; spread = minimumSpread }

    mutating func append(_ value: Double, age: Int) {
        let delta = value - mean
        if count >= 8, abs(delta) > spread * 5 {
            streak = delta > 0 ? max(0, streak)+1 : min(0, streak)-1
            guard abs(streak) >= 3 else { return }
            count = 4
        }
        streak = 0
        if count == 0 {
            mean = value
        } else {
            let cap = spread * (count < 8 ? 7.5 : 3)
            mean += delta.limited((-cap)...cap) * (1 - exp2(-1 / (count < 8 ? 3.0 : 14.0)))
            spread = max(floor, spread + (abs(value - mean) - spread) * (1 - exp2(-1.0 / 21)))
        }
        count += 1
        acceptedAge = age
    }

    func z(_ value: Double) -> Double { (value - mean) / (1.253 * spread) }
}

struct Readiness {
    let score: Double?
    let nights: Int
    let drivers: [RecoveryDriver]

    init(history: History, hrv: Double?, resting: Double?, respiration: Double?, temperature: Double?, sleep: Double?) {
        let h = history.baseline(\.hrv, 5...250, floor: 5)
        nights = h.count
        guard h.usableForRecovery, let hrv = hrv.valid(5...250), let rest = resting.valid(30...120) else {
            score = nil
            drivers = []
            return
        }
        let r = history.baseline(\.restingHR, 30...120, floor: 2)
        let b = history.baseline(\.respiratoryRate, 4...40, floor: 0.5)
        let t = history.baseline(\.skinTemperature, 20...42, floor: 0.3)
        var terms = [RecoveryDriver(metric: .hrv, deviation: h.z(hrv), weight: 0.55)]
        if r.usableForRecovery { terms.append(.init(metric: .restingHR, deviation: -r.z(rest), weight: 0.20)) }
        if b.usableForRecovery, let respiration {
            terms.append(.init(metric: .respiratoryRate, deviation: -b.z(respiration), weight: 0.05))
        }
        if t.usableForRecovery, let temperature {
            terms.append(.init(metric: .skinTemperature, deviation: -abs(temperature - t.mean), weight: 0.05))
        }
        if let sleep {
            terms.append(.init(metric: .sleep, deviation: (sleep - 85) / 12, weight: 0.15))
        }
        drivers = terms
        let average = terms.reduce(0.0) { $0 + $1.deviation * $1.weight } / terms.reduce(0.0) { $0 + $1.weight }
        score = 100 / (1 + exp(-1.6 * (average + 0.2)))
    }
}
