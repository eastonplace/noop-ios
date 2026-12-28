import Foundation
#if NEW
import NOOPMetrics
#else
import StrandAnalytics
import WhoopProtocol
#endif

func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(second)) }
func decimal(_ value: Double?) -> String {
    guard let value else { return "" }
    precondition(value.isFinite)
    return String(format: "%.6f", value)
}

let formatter = DateFormatter()
formatter.locale = Locale(identifier: "en_US_POSIX")
formatter.timeZone = .gmt
formatter.dateFormat = "yyyy-MM-dd"
let extra = ["empty", "single", "sparse", "invalid", "rrGaps", "exercise", "movement", "flat", "late"]
let hours = 6..<22
let header = ["day", "kind", "loadCase", "acute", "chronic"] + hours.map { "hour\($0)" }
print(header.joined(separator: ","))
for day in 0..<33 {
    let start = 1_735_689_600 + day * 86_400
    let kind = day < 24 ? ["pulse", "beats", "personal"][day / 8] : extra[day - 24]
    let personal = kind == "personal"
    let cases = ["dense", "oneMissing", "twoMissing", "threeMissing", "primingGap",
                 "measuredZero", "thirteen", "fourteen", "missingTarget", "restarted", "dense90"]
    let loadCase = cases[day % cases.count]
    let span = loadCase == "dense90" ? 90 : (loadCase == "thirteen" ? 13 : (loadCase == "fourteen" ? 14 : 42))
    var loads = [(Date, Double?)]()
    for i in (0..<span).reversed() {
        let gap = ["oneMissing": 1, "twoMissing": 2, "threeMissing": 3][loadCase] ?? 0
        let skip = (6..<(6 + gap)).contains(i) || (loadCase == "primingGap" && i == 39)
            || (loadCase == "missingTarget" && i == 0) || (loadCase == "restarted" && (18...20).contains(i))
        let zero = i == 0 || (loadCase == "measuredZero" && i == 6)
        let value = zero ? 0 : Double(7 + ((i * 7 + day) % 31)) / 2
        loads.append((date(start - i * 86_400), skip ? nil : value))
    }
    let baseline = (0..<30).map { Double(62 + ((day + $0 * 3) % 8)) }
    #if NEW
    let history = loads.dropLast().map { DayHistory(day: $0.0, strain: $0.1) }
    // This separate call isolates load from the stress experiment. Twelve minutes
    // at resting rate give measured zero, an empty stream is a missing target.
    let trace: [MetricSample] = loads.last!.1 == nil ? [] : (0..<720).map {
        MetricSample(at: date(start + $0), heartRate: 60)
    }
    let load = MetricsEngine.evaluate(.init(day: date(start), timeZone: .gmt, asOf: date(start+86400),
        profile: AthleteProfile(maximumHR: 190, restingHR: 60), samples: trace, history: history)).trainingLoad
    let acute = load?.acute, chronic = load?.chronic
    var samples = [MetricSample]()
    #else
    let load = TrainingLoadEngine.evaluate(days: loads.map {
        .init(day: formatter.string(from: $0.0), load: $0.1)
    })
    let acute = load.acuteLoad, chronic = load.chronicLoad
    var hr = [HRSample](), rr = [RRInterval]()
    #if RYAN
    var gravity = [GravitySample]()
    #endif
    #endif

    for hour in hours where kind != "empty" && (kind != "single" || hour == 7) {
        let high = (kind == "exercise" || kind == "movement") && hour == 13
        let base = kind == "flat" ? 70 : (high ? 140 : 62 + (day * 5 + hour * 7) % 26)
        var beatTime = 0, index = 0
        for i in 0..<3600 {
            let second = start + 3600 * hour + i
            let bpm = kind == "invalid" && hour == 9 ? 0 : base + i % 3
            if kind == "sparse" && i >= 299 { continue }
            #if NEW
            samples.append(.init(at: date(second), heartRate: Double(bpm),
                                 motion: kind == "movement" && high ? 0.5 : nil))
            #else
            hr.append(.init(ts: second, bpm: bpm))
            #if RYAN
            if kind == "movement" {
                let x = high ? (i.isMultiple(of: 2) ? 0.25 : -0.25) : 0
                gravity.append(.init(ts: second, x: x, y: 0, z: 1))
            }
            #endif
            #endif
            guard ["beats", "rrGaps", "late"].contains(kind) else { continue }
            var ordinal = 0
            while beatTime < (i+1)*1000 {
                let amplitude = 20 + (day + hour) % 19
                let beat = 60000 / base + (index.isMultiple(of: 2) ? amplitude : -amplitude)
                beatTime += beat
                index += 1
                if kind == "rrGaps" && i % 10 != 0 { continue }
                #if NEW
                samples.append(.init(at: date(second), rrMilliseconds: Double(beat), beatOrdinal: ordinal))
                #elseif RYAN
                rr.append(.init(ts: second, rrMs: beat, ord: ordinal))
                #else
                rr.append(.init(ts: second, rrMs: beat, sourceOrdinal: ordinal))
                #endif
                ordinal += 1
            }
        }
    }
    var scores = [Int: Double]()
    #if NEW
    if kind == "late" { samples.reverse() }
    let prior = baseline.enumerated().map {
        DayHistory(day: date(start - (30 - $0.offset) * 86400), daytimeHR: $0.element)
    }
    let sessions: [TrainingInterval] = kind == "exercise" ?
        [.init(start: date(start + 13 * 3600), end: date(start + 14 * 3600))] : []
    let report = MetricsEngine.evaluate(.init(day: date(start), timeZone: .gmt, asOf: date(start+86400),
        profile: AthleteProfile(), samples: samples, history: prior, workouts: sessions,
        detectSleep: false, personalStress: personal))
    precondition(report.usesPersonalStress == personal)
    for point in report.stressHistory { scores[(Int(point.at.timeIntervalSince1970) - start) / 3600] = point.score }
    #else
    if kind == "late" { hr.reverse(); rr.reverse() }
    let state = Baselines.foldHistory(baseline.map { Optional($0) }, cfg: Baselines.daytimeHRCfg)
    let mode: DaytimeStress.ScoringMode = personal ? .baselineRelative(hr: state, rmssd: nil) : .dayRelative
    #if RYAN
    let result = DaytimeStress.analyze(hr: hr, rr: rr, gravity: gravity, mode: mode)
    #else
    let result = DaytimeStress.analyze(hr: hr, rr: rr, mode: mode)
    #endif
    for point in result.scored { scores[point.hour] = point.level }
    #endif
    let row = [String(day), kind, loadCase, decimal(acute), decimal(chronic)] + hours.map { decimal(scores[$0]) }
    print(row.joined(separator: ","))
}
