import Foundation

/// Weekly fitness age estimate, using the fork's Nes coefficients and strain
/// proxy. Activity is inferred from the last seven completed local days.
public struct FitnessEstimate: Sendable, Equatable, Codable {
    public let age: Double
    public let estimatedVO2Max: Double?
    public let restingHRYears, activityYears: Double
    public let coveredDays: Int

    init?(history: History, profile: AthleteProfile) {
        guard let years = profile.age.valid(20...80), profile.sex != .unspecified else { return nil }
        let recent = (1...7).compactMap { history.days[$0] }
        let hr = recent.compactMap { $0.restingHR.valid(30...120) }
        let load = recent.compactMap { $0.strain.valid(0...21) }
        coveredDays = min(hr.count, load.count)
        guard coveredDays >= 4, let typical = hr.percentile(0.5) else { return nil }
        let active = load.filter { $0 >= 6.3 }
        let frequency = [0, 0.5, 1, 2.5, 2.5, 5][min(active.count, 5)]
        let activity = frequency * min(3, (active.average ?? 0) / 6.3)
        let male = profile.sex == .male
        let ageFactor = male ? 0.296 : 0.247
        let rateFactor = male ? 0.155 : 0.114
        let activityFactor = male ? 0.226 : 0.198
        restingHRYears = (typical - 65) * rateFactor / ageFactor
        activityYears = (5 - activity) * activityFactor / ageFactor
        age = (years + restingHRYears + activityYears).limited(20...80)
        if let waist = profile.waistCm.valid(40...200) {
            let base = (male ? 100.27 : 74.74) - ageFactor * years - (male ? 0.369 : 0.259) * waist
            let oxygen = base + activityFactor * activity - rateFactor * typical
            estimatedVO2Max = oxygen > 0 ? oxygen : nil
        } else {
            estimatedVO2Max = nil
        }
    }
}

/// Seven-night geometric mean against the longer distribution of log RMSSD.
public struct HRVTrend: Sendable, Equatable, Codable {
    public enum Tier: String, Sendable, Codable { case normal, primed, suppressed }
    public let tier: Tier
    public let baseline, low, high: Double
    public let overreachingWatch: Bool

    init?(history: History, tonight: Double?, reset: Date?) {
        guard let value = tonight.valid(5...250) else { return nil }
        let previous = (1...89).reversed().compactMap { i -> Double? in
            guard let day = history.days[i], reset.map({ $0 <= day.day }) != false else { return nil }
            return day.hrv.valid(5...250)
        }
        let data = (previous + [value]).map { log($0) }
        guard data.count >= 14 else { return nil }
        func stats(_ group: ArraySlice<Double>) -> (Double, Double) {
            let mean = group.reduce(0, +) / Double(group.count)
            let squared = group.reduce(0.0) { $0 + ($1 - mean) * ($1 - mean) }
            return (mean, (squared / Double(group.count - 1)).squareRoot())
        }
        let (center, spread) = stats(data.suffix(data.count >= 60 ? 60 : 30))
        let (week, _) = stats(data.suffix(7))
        let radius = max(spread, 1e-9) / 2
        tier = week > center + radius ? .primed : week < center - radius ? .suppressed : .normal
        baseline = exp(week)
        low = exp(center - radius)
        high = exp(center + radius)
        let indices = max(6, data.count - 28)..<data.count
        let midpoint = Double(indices.lowerBound + indices.upperBound - 1) / 2
        var covariance = 0.0
        for index in indices {
            let (mean, deviation) = stats(data[(index - 6)...index])
            covariance += (Double(index) - midpoint) * deviation / mean
        }
        overreachingWatch = covariance < -1e-10 && week < center - 1e-10
    }
}
