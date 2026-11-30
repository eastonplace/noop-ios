import Foundation

@inline(never)
func linear(_ date: Date, _ points: [TrendPoint]) -> TrendPoint? {
    points.min {
        abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date))
    }
}

@inline(never)
func binary(_ date: Date, _ points: [TrendPoint]) -> TrendPoint? {
    nearestTrendPoint(to: date, in: points)
}

@inline(never)
func time(_ points: [TrendPoint], _ queries: [Date], _ lookup: (Date, [TrendPoint]) -> TrendPoint?) -> (Double, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    var checksum = 0.0
    for query in queries { checksum += lookup(query, points)?.value ?? -1 }
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    return (elapsed, checksum)
}

func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

var results: [[String: Any]] = []
for count in [288, 5_000] {
    let points: [TrendPoint] = (0..<count).map { i in
        let offset = Double(i * 17 + i / 9)
        let timestamp = 1_700_000_000.0 + offset
        return TrendPoint(date: Date(timeIntervalSince1970: timestamp), value: Double(i))
    }
    var seed: UInt64 = 20_261_129
    let queries = (0..<10_000).map { _ -> Date in
        seed = seed &* 6_364_136_223_846_793_005 &+ 1
        let halfTicks = Int(seed % UInt64((count * 18 + 100) * 2)) - 100
        return Date(timeIntervalSince1970: 1_700_000_000.0 + Double(halfTicks) / 2)
    }
    for query in queries {
        precondition(linear(query, points)?.value == binary(query, points)?.value)
    }
    _ = time(points, Array(queries.prefix(100)), linear)
    _ = time(points, Array(queries.prefix(100)), binary)
    var old: [Double] = []
    var new: [Double] = []
    for trial in 0..<7 {
        let before: (Double, Double)
        let after: (Double, Double)
        if trial % 2 == 0 {
            before = time(points, queries, linear)
            after = time(points, queries, binary)
        } else {
            after = time(points, queries, binary)
            before = time(points, queries, linear)
        }
        precondition(before.1 == after.1)
        old.append(before.0)
        new.append(after.0)
    }
    let oldMedian = median(old), newMedian = median(new)
    results.append([
        "points": count, "queries_per_trial": queries.count, "trials": old.count,
        "linear_median_ms": oldMedian, "binary_median_ms": newMedian,
        "ratio": oldMedian / newMedian,
        "elapsed_reduction_percent": (1 - newMedian / oldMedian) * 100,
        "linear_trials_ms": old, "binary_trials_ms": new,
        "all_queries_equal": true
    ])
}
let json = try JSONSerialization.data(withJSONObject: [
    "benchmark": "full_resolution_chart_selection",
    "operating_system": ProcessInfo.processInfo.operatingSystemVersionString,
    "method": "10,000 deterministic half-second query times; alternating order; median of seven warmed trials; no UI rendering",
    "results": results
], options: [.prettyPrinted, .sortedKeys])
print(String(decoding: json, as: UTF8.self))
