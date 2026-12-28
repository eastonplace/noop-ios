import Foundation

/// Descriptive comparison of two already-selected daily series. As in 2.0.4
/// CompareLogic, ties at the first measure's median go into the upper group.
public struct PairedTrend: Sendable {
    public enum Timing: Sendable { case sameDay, nextDay }

    public struct Split: Sendable {
        public let median: Double
        public let belowCount, upperCount: Int
        public let belowMean, upperMean: Double
    }

    public let count: Int
    public let correlation: Double?
    public let split: Split?

    public init(_ primary: SignalSeries, _ secondary: SignalSeries, timing: Timing,
                from: Date, through: Date, clock: DayClock) {
        let start = clock.start(of: from)
        let end = clock.start(of: through)
        // Keep the last observation on a local date. Restrict BOTH series before
        // shifting so the end of a historical range cannot see the following day.
        func daily(_ series: SignalSeries) -> [Date: Double] {
            var values: [Date: Double] = [:]
            for point in series.points {
                let day = clock.start(of: point.at)
                if day >= start && day <= end { values[day] = point.value }
            }
            return values
        }
        let x = daily(primary)
        let y = daily(secondary)
        var pairs: [(x: Double, y: Double)] = []
        for day in x.keys.sorted() {
            let target = timing == .sameDay ? day : clock.start(of: clock.shifted(day, by: 1))
            if let a = x[day], let b = y[target] { pairs.append((a, b)) }
        }
        count = pairs.count
        guard count >= 3 else {
            correlation = nil
            split = nil
            return
        }

        // Welford's centered sums avoid subtracting two large raw moments.
        var mx = 0.0, my = 0.0, xx = 0.0, yy = 0.0, xy = 0.0
        for (i, pair) in pairs.enumerated() {
            let dx = pair.x - mx, dy = pair.y - my
            mx += dx / Double(i + 1)
            my += dy / Double(i + 1)
            xx += dx * (pair.x - mx)
            yy += dy * (pair.y - my)
            xy += dx * (pair.y - my)
        }
        let r = xy / sqrt(xx) / sqrt(yy)
        guard xx > 0, yy > 0, xx.isFinite, yy.isFinite, r.isFinite else {
            correlation = nil
            split = nil
            return
        }
        correlation = max(-1, min(1, r))

        let values = pairs.map(\.x).sorted()
        let median = values[(count - 1) / 2] / 2 + values[count / 2] / 2
        var low = 0.0, high = 0.0, n = 0
        for pair in pairs {
            if pair.x < median { low += pair.y; n += 1 } else { high += pair.y }
        }
        guard n > 0, n < count, low.isFinite, high.isFinite else { split = nil; return }
        split = Split(median: median, belowCount: n, upperCount: count - n,
                      belowMean: low / Double(n), upperMean: high / Double(count - n))
    }
}
