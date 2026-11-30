#if !os(watchOS)
import Foundation

/// Select from the date-sorted, full-resolution readings retained by both chart initializers.
/// An equal-distance tie chooses the earlier date. Repeated dates keep their first reading, matching
/// the previous linear lookup. Drawing can omit points without changing the selected value.
func nearestTrendPoint(to date: Date, in points: [TrendPoint]) -> TrendPoint? {
    guard !points.isEmpty else { return nil }

    func lowerBound(_ date: Date, before end: Int) -> Int {
        var lower = 0
        var upper = end
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if points[middle].date < date { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }

    let after = lowerBound(date, before: points.count)
    guard after > 0 else { return points[0] }
    if after < points.count,
       points[after].date.timeIntervalSince(date) < date.timeIntervalSince(points[after - 1].date) {
        return points[after]
    }
    // The predecessor may be the last of several equal dates. A second binary search preserves
    // the original first-reading rule without scanning a long run of duplicate timestamps.
    let before = lowerBound(points[after - 1].date, before: after)
    return points[before]
}
#endif
