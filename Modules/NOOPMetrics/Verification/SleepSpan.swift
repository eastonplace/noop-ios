// Synthetic detector and edit comparison. Compile separately against each
// pinned host analytics package, or with -D NEW against NOOPMetrics sources.
import Foundation
#if !NEW
import WhoopProtocol
import StrandAnalytics
#endif

let midnight = 1_735_689_600
for minutes in [480, 570, 960, 961, 970] {
    let onset = midnight - 3600
    let wake = onset + minutes * 60
    #if NEW
    var samples = [MetricSample]()
    func date(_ t: Int) -> Date { Date(timeIntervalSince1970: Double(t)) }
    #else
    var pulse = [HRSample](), gravity = [GravitySample]()
    #endif
    for t in (onset - 3600)..<(wake + 3600) {
        let quiet = t >= onset && t < wake
        let bpm = quiet ? 55 + (t / 60) % 3 : 82
        let movement = quiet ? 0.004 : 0.2
        #if NEW
        samples.append(.init(at: date(t), heartRate: Double(bpm), motion: movement))
        #else
        pulse.append(.init(ts: t, bpm: bpm))
        let x = t.isMultiple(of: 2) ? movement / 2 : -movement / 2
        gravity.append(.init(ts: t, x: x, y: 0, z: 1))
        #endif
    }
    #if NEW
    let report = MetricsEngine.evaluate(.init(day: date(midnight), timeZone: .gmt,
                                asOf: date(wake + 3600), profile: .init(), samples: samples))
    print(minutes, report.sleep.map { $0.end.timeIntervalSince($0.start) / 60 } as Any)
    #else
    let nights = SleepStager.detectSleep(hr: pulse, gravity: gravity, useSleepStagerV2: true, traceSink: { _ in })
    print(minutes, nights.map { Double($0.end - $0.start) / 60 })
    #endif
}
#if !NEW
let clip = SleepWindowReclip.reclip(stagesJSON: #"[{"start":10000,"end":17200,"stage":"light"}]"#,
                                   sessionStart: 10000, oldEnd: 17200, newStart: 10000, newEnd: 38800)
print("Extended", clip as Any)
#endif
