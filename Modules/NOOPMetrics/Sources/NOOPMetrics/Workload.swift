import Foundation

/// Append chronological readings for live feedback. Equal-second readings use
/// the highest valid BPM. Late data belongs to the next batch evaluation.
public struct ActivityMeter: Sendable, Equatable {
    public let maximumHR, restingHR: Double
    public private(set) var coverageSeconds = 0.0
    public private(set) var zoneSeconds = Array(repeating: 0.0, count: 6)
    public private(set) var readingCount = 0
    public private(set) var load = 0.0
    private var lastTime: Int?
    private var lastHR = 0.0
    private var paused = false

    public init(maximumHR: Double, restingHR: Double) {
        self.maximumHR = maximumHR
        self.restingHR = restingHR
    }

    public mutating func append(at date: Date, bpm: Double, workout: Bool = false) {
        guard date.isTimelineDate, (30...240).contains(bpm) else { return }
        add(Pulse(second: Int(date.timeIntervalSince1970), bpm: bpm), workout: workout)
    }

    mutating func add(_ pulse: Pulse, workout: Bool = false) {
        guard (80...240).contains(maximumHR), (30...120).contains(restingHR), maximumHR > restingHR else { return }
        if let lastTime {
            let elapsed = pulse.second - lastTime
            if elapsed < 0 { return }
            if elapsed == 0 {
                if !paused { lastHR = max(lastHR, pulse.bpm) }
                return
            }
            if elapsed <= 90, !paused {
                let seconds = Double(elapsed)
                let reserve = (lastHR - restingHR) / (maximumHR - restingHR)
                coverageSeconds += seconds
                zoneSeconds[zone(for: lastHR)] += seconds
                let rate = workout ? Self.trainingDose(reserve) : Self.dose(reserve)
                load += rate * seconds / 60
            }
        }
        lastHR = pulse.bpm
        lastTime = pulse.second
        paused = false
        readingCount += 1
    }

    /// Break the interval before the next accepted reading.
    public mutating func pause() { paused = true }

    public func zone(for bpm: Double) -> Int {
        guard (30...240).contains(bpm), (80...240).contains(maximumHR) else { return 0 }
        for edge in (5...9).reversed() where bpm >= maximumHR * (Double(edge) / 10) {
            return edge - 4
        }
        return 0
    }

    /// Fork V2 linear interpolation, expressed as slopes to avoid per-sample allocations.
    static func dose(_ reserve: Double) -> Double {
        switch reserve {
        case ...0.30: 0
        case ..<0.40: (reserve - 0.30) * 0.5
        case ..<0.60: (reserve - 0.40) * 0.75 + 0.05
        case ..<0.80: (reserve - 0.60) * 2.5 + 0.20
        case ..<0.90: (reserve - 0.80) * 3 + 0.70
        default: 1
        }
    }

    // A recorded session is stronger evidence of sustained work than an
    // incidental elevated pulse. Keep the resting cutoff and hard efforts.
    static func trainingDose(_ reserve: Double) -> Double {
        switch reserve {
        case ...0.30: 0
        case ..<0.60: reserve - 0.30
        case ..<0.80: 0.30 + (reserve - 0.60) * 2
        default: dose(reserve)
        }
    }

    static func display(_ load: Double) -> Double { -21 * expm1(-load / 32) }

    public var strain: Double? {
        readingCount >= 20 && coverageSeconds >= 600 ? Self.display(load) : nil
    }

    func daily(slept: Double?, steps: Int?, active: Double?, strength: Double) -> Double? {
        let steps = steps.flatMap { (0...200_000).contains($0) ? $0 : nil }
        let active = active.valid(0...30_000)
        guard strain != nil || (readingCount >= 20 && (slept != nil || steps != nil || active != nil)) else { return nil }
        let sleepDose = min(-32 * log1p(-4.0 / 21), (slept ?? 0) * 0.014)
        // Steps and calories are alternatives to pulse load. Neither captures
        // resistance, so combine the logged sets once, after choosing a baseline.
        let pulse = Self.display((strain == nil ? 0 : load) + sleepDose)
        let base = max(pulse, -7 * expm1(-Double(steps ?? 0) / 6000), -7 * expm1(-(active ?? 0) / 500))
        return StrengthLoad.combined(strain: base, muscularLoad: strength)
    }
}

extension ActivityMeter: Codable {
    /// Training sessions resume at the last observed instant. Reject invalid
    /// checkpoints before they can index a missing zone or overflow a timestamp.
    public init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        maximumHR = try data.decode(Double.self, forKey: .maximumHR)
        restingHR = try data.decode(Double.self, forKey: .restingHR)
        coverageSeconds = try data.decode(Double.self, forKey: .coverageSeconds)
        zoneSeconds = try data.decode([Double].self, forKey: .zoneSeconds)
        readingCount = try data.decode(Int.self, forKey: .readingCount)
        load = try data.decode(Double.self, forKey: .load)
        lastTime = try data.decodeIfPresent(Int.self, forKey: .lastTime)
        lastHR = try data.decode(Double.self, forKey: .lastHR)
        paused = try data.decode(Bool.self, forKey: .paused)
        let last = lastTime ?? 0
        guard (80...240).contains(maximumHR), (30...120).contains(restingHR), maximumHR > restingHR,
              (0...32_503_680_000).contains(last), (0...last + 1).contains(readingCount),
              (readingCount == 0) == (lastTime == nil), readingCount == 0 ? lastHR == 0 : (30...240).contains(lastHR),
              (0...Double(last)).contains(coverageSeconds), zoneSeconds.count == 6,
              zoneSeconds.allSatisfy({ $0 >= 0 && $0.rounded() == $0 }), zoneSeconds.reduce(0, +) == coverageSeconds,
              load >= 0, load <= coverageSeconds / 60 + 1e-6 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid activity meter"))
        }
    }
}

public struct StrengthSet: Sendable, Equatable {
    public let repetitions: Int
    public let effectiveWeightKg, massFactor: Double
    public let rpe: Double?
    public let warmup: Bool

    /// Pass actual resistance including assistance or bodyweight contribution.
    public init(repetitions: Int, effectiveWeightKg: Double, massFactor: Double = 0.6,
                rpe: Double? = nil, warmup: Bool = false) {
        self.repetitions = repetitions
        self.effectiveWeightKg = effectiveWeightKg
        self.massFactor = massFactor
        self.rpe = rpe
        self.warmup = warmup
    }
}

public enum StrengthLoad {
    public static func muscular(sets: [StrengthSet], bodyweightKg: Double?) -> Double {
        let weight = bodyweightKg.valid(30...250) ?? 75
        var volume = 0.0
        for set in sets where !set.warmup && (1...100).contains(set.repetitions)
        && (0...500).contains(set.effectiveWeightKg) && (0...1.4).contains(set.massFactor) {
            let rpe = set.rpe.valid(0.01...10)?.limited(5...10) ?? 8
            let effort = 30 / (40 - rpe + Double(min(12, set.repetitions)))
            volume += Double(min(15, set.repetitions)) * set.effectiveWeightKg * set.massFactor * effort
        }
        return -36 * expm1(-volume / (weight * 70))
    }

    public static func combined(strain: Double?, muscularLoad: Double) -> Double? {
        guard let strain = strain.valid(0...21) else { return nil }
        guard muscularLoad.isFinite && muscularLoad > 0 else { return strain }
        return strain - (21 - strain) * expm1(-min(36, muscularLoad) / 32)
    }
}

/// Revised Harris–Benedict at rest, Keytel above the activity threshold.
/// Integrate only observed active seconds. The single basal term includes gaps.
struct EnergyModel {
    let basalPerSecond: Double
    private let offset, slope, maximum, gate: Double

    init?(profile: AthleteProfile, maxHR: Double, rest: Double, workout: Bool = false) {
        guard let years = profile.age.valid(1...120), let kg = profile.weightKg.valid(10...400),
              let height = profile.heightCm.valid(50...275) else { return nil }
        let male = 88.362 + 13.397 * kg + 4.799 * height - 5.677 * years
        let female = 447.593 + 9.247 * kg + 3.098 * height - 4.33 * years
        let first = 0.1988 * kg + 0.2017 * years - 55.0969
        let second = -0.1263 * kg + 0.074 * years - 20.4022
        func selected(_ man: Double, _ woman: Double) -> Double {
            switch profile.sex {
            case .male: man
            case .female: woman
            case .unspecified: (man + woman) / 2
            }
        }
        basalPerSecond = max(0, selected(male, female) / 86_400)
        slope = selected(0.6309, 0.4472)
        offset = selected(first, second)
        maximum = maxHR
        gate = rest + (maxHR - rest) * (workout ? 0.30 : 0.50)
    }

    func activeIncrement(bpm: Double) -> Double {
        guard bpm >= gate else { return 0 }
        return max(0, (min(bpm, maximum) * slope + offset) / (4.184 * 60) - basalPerSecond)
    }

    static func dayTotal(_ input: DayInput, _ bounds: DayBounds, _ pulses: [Pulse], maxHR: Double, rest: Double) -> Double? {
        let seconds = bounds.until.timeIntervalSince(bounds.start)
        guard seconds > 0 else { return nil }
        let model = EnergyModel(profile: input.profile, maxHR: maxHR, rest: rest)
        let active = input.activeEnergyKcal.valid(0...30_000)
        let basal = input.basalEnergyKcal.valid(0...10_000)
        var seen = 0, increment = 0.0
        let dayStart = Int(bounds.start.timeIntervalSince1970)
        for pulse in pulses where pulse.second >= dayStart {
            seen += 1
            increment += model?.activeIncrement(bpm: pulse.bpm) ?? 0
        }
        if let active, let basal, model == nil || Double(seen) < seconds * 0.5 {
            return active + basal
        }
        guard let model else { return nil }
        if seen == 0 && active == nil { return nil }
        return model.basalPerSecond * seconds + (seen == 0 ? (active ?? 0) : increment)
    }
}

extension AthleteProfile {
    public var effectiveRestingHR: Double {
        guard let rest = restingHR.valid(30...120), rest < effectiveMaximumHR else { return 60 }
        return rest
    }

    public var effectiveMaximumHR: Double {
        maximumHR.valid(80...240) ?? (208 - 0.7 * (age.valid(1...120) ?? 30))
    }
}
