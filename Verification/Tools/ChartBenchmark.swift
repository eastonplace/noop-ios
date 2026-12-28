import Foundation
import Darwin

/// Equivalent to the 2.0.4 TrendChart.nearestPoint lookup at 7130e770, lines 195–197.
/// Both closures operate on the very same point and date buffers.
@inline(never) private func baseline(_ points: [SignalPoint], date: Date) -> SignalPoint? {
    points.min(by: { abs($0.at.timeIntervalSince(date)) < abs($1.at.timeIntervalSince(date)) })
}

private func measure(_ block: () -> Double) -> (Double, Double, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let before = clock()
    let total = block()
    let cpuMS = Double(clock() - before) * 1000 / Double(CLOCKS_PER_SEC)
    return (Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000, cpuMS, total)
}

@main enum ChartBenchmark {
    static func main() {
        print("count,trial,baseline_ms,current_ms,baseline_cpu_ms,current_cpu_ms,queries")
        for count in [7, 30, 288, 5000] {
            let epoch = Date(timeIntervalSince1970: 1_765_000_000)
            let points = (0..<count).map { i in
                SignalPoint(epoch.addingTimeInterval(Double(i - (i % 19 == 1 ? 1 : 0))), Double(i))
            }
            let dates = (0..<10_000).map { i in
                epoch.addingTimeInterval(Double(((i * 4639) % (10 * count + 100)) - 50) / 10)
            }
            let oracle = SignalSeries(points)
            for date in dates { precondition(oracle.nearest(to: date) == baseline(points, date: date)) }
            let old = { measure { dates.reduce(0) { $0 + (baseline(points, date: $1)?.value ?? -1) } } }
            let current = { measure {
                let series = SignalSeries(points)
                return dates.reduce(0) { $0 + (series.nearest(to: $1)?.value ?? -1) }
            } }
            for i in 0...15 {
                let first = i.isMultiple(of: 2)
                let a = first ? old() : current()
                let b = first ? current() : old()
                precondition(a.2 == b.2 && b.2 > 0)
                if i != 0 {
                    print("\(count),\(i),\(first ? a.0 : b.0),\(first ? b.0 : a.0),\(first ? a.1 : b.1),\(first ? b.1 : a.1),\(dates.count)")
                }
            }
        }
    }
}
