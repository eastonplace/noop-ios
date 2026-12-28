import Foundation
#if NEW
import NOOPMetrics
#else
import StrandAnalytics
import WhoopProtocol
#endif

// Detector-level comparisons only. Zero gravity rows and no prior sessions
// reach Ryan's HR-only detector. No stored nights are offered to any model.
let names = ["overnight", "thinMotion", "hrDense", "hrSparse", "hrUniform", "hrInterrupted",
             "hrTruncated", "truncated", "nap19", "nap20", "nap60", "nap90", "napHR", "desk"]
print("day,kind,samples,motion,sessions,review")
for (i, name) in names.enumerated() {
    let anchor = 1_735_689_600 + i * 86_400
    func date(_ at: Int) -> Date { Date(timeIntervalSince1970: Double(at)) }
    func span(_ a: Int, _ b: Int) -> String { "\(a - anchor):\(b - anchor)" }
    let cadence = name == "hrSparse" || name == "thinMotion" ? 30 : 1
    let hasMotion = !name.hasPrefix("hr") && name != "napHR"
    let cutoff = name.lowercased().hasSuffix("truncated") ? 420 : 1080
    let napLength = Int(name.dropFirst(3)) ?? (name == "napHR" || name == "desk" ? 90 : 0)
    #if NEW
    var rows = [MetricSample]()
    #else
    var hr = [HRSample]()
    var gravity = [GravitySample]()
    #endif
    var count = 0
    for offset in stride(from: -120 * 60, to: cutoff * 60, by: cadence) {
        if name == "hrInterrupted" && (150 * 60..<210 * 60).contains(offset) { continue }
        let ts = anchor + offset
        let night = (-60 * 60..<420 * 60).contains(offset)
        let afternoon = (840 * 60..<(840 + napLength) * 60).contains(offset)
        let low = night || (afternoon && name != "desk") || name == "hrUniform"
        let bpm = low ? 55 + abs(offset) / 60 % 3 : 82
        let movement = (night || afternoon) ? 0.004 : 0.2
        #if NEW
        rows.append(.init(at: date(ts), heartRate: Double(bpm), motion: hasMotion ? movement : nil))
        #else
        hr.append(.init(ts: ts, bpm: bpm))
        if hasMotion {
            let x = count.isMultiple(of: 2) ? movement / 2 : -movement / 2
            gravity.append(.init(ts: ts, x: x, y: 0, z: 1))
        }
        #endif
        count += 1
    }
    var sessions = [String](), reviews = [String]()
    #if NEW
    var request = DayInput(day: date(anchor), timeZone: .gmt, asOf: date(anchor + cutoff * 60),
                           profile: .init(), samples: rows)
    let before = MetricsEngine.evaluate(request)
    if let night = before.sleep {
        sessions.append(span(Int(night.start.timeIntervalSince1970), Int(night.end.timeIntervalSince1970)))
        request.sleep.append(night)
    }
    precondition(before.napMinutes == 0)
    precondition(!MetricsEngine.sleepReview(request, optedIn: false).eligible)
    for review in MetricsEngine.sleepReview(request, optedIn: true).candidates {
        reviews.append(review.kind.rawValue + "/" + span(Int(review.start.timeIntervalSince1970),
                                                        Int(review.end.timeIntervalSince1970)))
    }
    #else
    let detected: [SleepSession]
    #if RYAN
    if !hasMotion {
        detected = SleepStager.hrOnlySessions(day: String(format: "2025-01-%02d", i + 1),
                                              hr: hr, rr: [], resp: [])
    } else {
        detected = SleepStager.detectSleep(hr: hr, gravity: gravity, useSleepStagerV2: true, traceSink: { _ in })
    }
    #else
    detected = SleepStager.detectSleep(hr: hr, gravity: gravity, useSleepStagerV2: true, traceSink: { _ in })
    #endif
    sessions = detected.map { span($0.start, $0.end) }
    #endif
    print([String(i), name, String(count), String(hasMotion ? count : 0),
           sessions.joined(separator: "|"), reviews.joined(separator: "|")].joined(separator: ","))
}
