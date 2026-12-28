import Foundation

/// One continuous scale of observed active time. Never assign missing seconds to Rest.
struct ZoneDistribution: Sendable {
    let times: [Double]
    let observed: Double
    let displayedSeconds: [Int]
    let maximum: Int?

    init?(times: [Double], maximum: Int?) {
        guard times.count == 6, times.allSatisfy({ $0.isFinite && $0 >= 0 }) else { return nil }
        let observed = times.reduce(0, +)
        guard observed > 0, observed < 1e10 else { return nil }
        // Distribute only the whole seconds shown by the total clock. Rounding
        // each zone in isolation can add or remove several seconds from a run.
        var whole = times.map { Int($0) }
        let remainder = Int(observed) - whole.reduce(0, +)
        if remainder > 0 {
            let fractions = times.map { $0 - $0.rounded(.down) }
            let ranked = times.indices.sorted { fractions[$0] > fractions[$1] }
            for index in ranked.prefix(remainder) { whole[index] += 1 }
        }
        displayedSeconds = whole
        self.times = times
        self.observed = observed
        self.maximum = maximum.flatMap { (80...245).contains($0) ? $0 : nil }
    }

    /// Use half-open intervals so zero-width zones never intercept taps, including at the ends.
    func zone(at fraction: Double) -> Int? {
        guard fraction.isFinite else { return nil }
        let target = min(1, max(0, fraction)) * observed
        var end = 0.0
        for i in times.indices where times[i] > 0 {
            end += times[i]
            if target < end { return i }
        }
        return times.lastIndex { $0 > 0 }
    }

    /// The classifier uses integer division, so 50% of a 191 BPM maximum begins at 96.
    static func bpm(_ index: Int, maximum: Int?) -> ClosedRange<Int>? {
        guard let maximum, (80...245).contains(maximum), (0...5).contains(index) else { return nil }
        func threshold(_ i: Int) -> Int { ((4 + i) * maximum + 9) / 10 }
        return (index == 0 ? 0 : threshold(index))...(index == 5 ? 250 : threshold(index + 1) - 1)
    }

    func rangeLabel(_ index: Int) -> String? {
        guard let range = Self.bpm(index, maximum: maximum) else { return nil }
        if index == 0 { return "<\(range.upperBound + 1) bpm" }
        if index == 5 { return "\(range.lowerBound)+ bpm" }
        return "\(range.lowerBound)–\(range.upperBound) bpm"
    }

    // Match the floor-based active clock. The gap plus coverage then adds
    // back to the duration visible on the receipt, including fractional starts.
    var clock: String { observed < 1 ? "<1s" : Units.clock(observed) }

    func missingSeconds(active: Double) -> Double {
        guard active.isFinite, active >= observed else { return 0 }
        return active.rounded(.down) - observed.rounded(.down)
    }

    func share(_ index: Int) -> Double { times[index] / observed }

    func time(_ index: Int) -> String {
        if times[index] > 0 && displayedSeconds[index] == 0 { return "<1s" }
        return Units.clock(Double(displayedSeconds[index]))
    }
}
