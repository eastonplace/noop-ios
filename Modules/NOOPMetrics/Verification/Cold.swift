import Foundation
#if NEW
import NOOPMetrics
#else
import StrandAnalytics
#endif

// Isolate baseline availability with a fixed, observed night, uniform 55 bpm,
// alternating 1,065/1,115 ms intervals, an 80% sleep input and no later history.
let day = Date(timeIntervalSince1970: 1_735_689_600)
func at(_ seconds: Int) -> Date { day.addingTimeInterval(Double(seconds)) }
// The final four scenarios follow the same person returning after a 14-night gap.
let scenarios = [(0, 0, 0), (1, 0, 0), (3, 0, 0), (4, 0, 0), (14, 0, 0), (4, 13, 0),
                 (4, 15, 0), (4, 14, 0), (4, 14, 1), (4, 14, 2), (4, 14, 3)]
#if NEW
let samples = (0..<28800).map { t in
    MetricSample(at: at(t), heartRate: 55, rrMilliseconds: t.isMultiple(of: 2) ? 1065 : 1115)
}
#endif
print("day,valid,missing,resumed,hrv,restingHR,sleepScore,recovery")
for (index, pair) in scenarios.enumerated() {
    let (valid, missing, resumed) = pair
    #if NEW
    let history = (0..<(valid + missing + resumed)).map { i -> DayHistory in
        let gap = (resumed..<(resumed + missing)).contains(i)
        return DayHistory(day: at(-86400 * (i + 1)), hrv: gap ? nil : 50, restingHR: gap ? nil : 55)
    }
    let report = MetricsEngine.evaluate(.init(day: day, timeZone: .gmt, asOf: at(86400),
        profile: .init(sleepGoalMinutes: 480), samples: samples, history: history,
        sleep: [.init(start: day, end: at(28800), asleepMinutes: 480)]))
    let score = report.recovery
    let hrv = report.hrv!, rest = report.restingHR!, sleep = report.sleepScore!
    #else
    func sequence(_ n: Double) -> [Double?] {
        Array(repeating: n, count: valid) + Array(repeating: nil, count: missing) + Array(repeating: n, count: resumed)
    }
    let h = Baselines.foldHistory(sequence(50), cfg: Baselines.hrvCfg)
    let r = Baselines.foldHistory(sequence(55), cfg: Baselines.restingHRCfg)
    let hrv = 50.0, rest = 55.0, sleep = 80.0
    let score = RecoveryScorer.recovery(hrv: hrv, rhr: rest, resp: nil,
        hrvBaseline: h.usable ? RecoveryScorer.DriverBaseline(h) : nil,
        rhrBaseline: r.usable ? RecoveryScorer.DriverBaseline(r) : nil, respBaseline: nil,
        sleepPerf: sleep / 100, hrvBaselineUsable: h.usable)
    #endif
    let result = score.map { String(format: "%.6f", $0) } ?? ""
    print("\(index),\(valid),\(missing),\(resumed),\(hrv),\(rest),\(sleep),\(result)")
}
