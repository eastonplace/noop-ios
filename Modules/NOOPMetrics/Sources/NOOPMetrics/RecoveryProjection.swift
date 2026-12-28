import Foundation

/// Shared 2.0.4 / Ryan v1 point projection and uncertainty band. The band is a
/// heuristic based on recent variation, not a confidence interval. This type
/// cannot overwrite measured Recovery.
public struct RecoveryProjection: Equatable, Sendable {
    public let estimate, spread: Double
    public var lower: Double { max(0, estimate - spread) }
    public var upper: Double { min(100, estimate + spread) }
    public let nights: Int

    /// Values are oldest first. Strain inputs use the app's displayed 0...21 scale.
    public init?(recentRecovery: [Double], recentStrain: [Double], lastStrain: Double?,
                 sleepMinutes: Double, needMinutes: Double) {
        let scores = recentRecovery.suffix(14)
        let strain = recentStrain.suffix(14)
        guard scores.count >= 5, scores.allSatisfy({ (0...100).contains($0) }),
              strain.allSatisfy({ (0...21).contains($0) }),
              (0...1080).contains(sleepMinutes), (1...1080).contains(needMinutes) else { return nil }
        nights = scores.count
        let count = Double(scores.count)
        let mean = scores.reduce(0, +) / count
        var squared = 0.0, covariance = 0.0
        for (i, value) in scores.enumerated() {
            let dy = value - mean
            squared += dy * dy
            covariance += dy * (Double(i) - (count - 1) * 0.5)
        }
        let slope = 12 * covariance / (count * (count * count - 1))
        let sleep = 14 * (sleepMinutes / needMinutes - 1).limited(-1...0.25)
        var exercise = 0.0
        if let lastStrain {
            guard (0...21).contains(lastStrain) else { return nil }
            if !strain.isEmpty {
                let average = strain.reduce(0, +) / Double(strain.count)
                exercise = ((average - lastStrain) * 9 / (12 * 0.21)).limited(-12...12)
            }
        }
        estimate = (mean + exercise + sleep - slope.limited(-8...8)).limited(0...100).rounded()
        spread = (max(8, (squared / (count - 1)).squareRoot()) + (scores.count < 10 ? 6 : 0)).rounded()
    }
}

extension History {
    /// The estimate is displayable at five nights, but early waking requires
    /// the reference's solid-confidence tier and an observed prior load.
    func wakeBound(sleep: Double, need: Double) -> Double? {
        guard sleep >= 0.8 * need else { return nil }
        let recent = recoveryRows.filter { $0.ago <= 14 && !$0.row.imported }
        let scores = recent.compactMap { $0.row.recovery.valid(0...100) }
        let duration = recent.compactMap { $0.row.sleepMinutes.valid(1...1080) }
        let strain = recent.compactMap { $0.row.strain.valid(0...21) }
        guard scores.count >= 10, duration.count >= 7, strain.count >= 7,
              let yesterday = recent.last, yesterday.ago == 1,
              let load = yesterday.row.strain.valid(0...21) else { return nil }
        return RecoveryProjection(recentRecovery: scores, recentStrain: strain, lastStrain: load,
                                  sleepMinutes: sleep, needMinutes: need)?.lower
    }
}
