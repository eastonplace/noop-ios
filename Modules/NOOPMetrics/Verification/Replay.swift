import Foundation
import Darwin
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

let zone = TimeZone(identifier: "America/New_York")!
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = zone
let formatter = DateFormatter()
formatter.locale = Locale(identifier: "en_US_POSIX")
formatter.timeZone = zone
formatter.dateFormat = "yyyy-MM-dd"
#if NEW
var prior = [DayHistory]()
#else
var hrvHistory = [Double?]()
var rhrHistory = [Double?]()
#endif
#if OLD || DRAFT
var timings = [SleepPerformanceV2.SleepTiming]()
var debtBalance = 0.0
#endif
func effort(_ day: Int) -> Double { Double((day * 17 + 28) % 101) }
func nap(_ day: Int) -> Double { day.isMultiple(of: 5) ? 45 : 0 }
let cadence = CommandLine.arguments.contains("--cadence")
let staging = CommandLine.arguments.contains("--staging")
let special = staging ? [] : ["empty", "invalid", "gappy", "partial", "spring", "fall"]
if staging {
    print("day,deep,rem,noRRDeep,noRRRem,need,debt,hrv,restingHR,sleepScore,recovery")
} else {
    print("day,kind,date,daySeconds,samples,hrv,restingHR,asleepMin,deepMin,remMin,sleepScore,recovery,strain,kcal,wallMS,cpuMS" + (cadence ? ",beats,overnightCoverage" : ""))
}
for day in 0..<(24 + special.count) {
    let kind = day < 24 ? "regular" : special[day - 24]
    let month = kind == "spring" ? 3 : kind == "fall" ? 11 : 1
    let number = kind == "spring" ? 9 : kind == "fall" ? 2 : day + 1
    let midnight = calendar.date(from: DateComponents(year: 2025, month: month, day: number))!
    let dateName = formatter.string(from: midnight)
    let start = Int(midnight.timeIntervalSince1970)
    let next = Int(calendar.date(byAdding: .day, value: 1, to: midnight)!.timeIntervalSince1970)
    let offset = zone.secondsFromGMT(for: midnight)
    let wake = start + [480,450,510,420,390,540][day % 6] * 60
    let until = staging ? wake : (kind == "partial" ? start + 10800 : next)
    let workout = start + 14 * 3600
    let intensity = [95, 128, 165, 182, 115, 145][day % 6]
    let finish = workout + (20 + day % 7 * 5) * 60
    let amplitude = 20 + (day * 5) % 33
    let base = 52 + (day * 3) % 10
    #if NEW
    var samples = [MetricSample]()
    #else
    var rr = [RRInterval](), hr = [HRSample](), gravity = [GravitySample]()
    #endif
    var count = 0, beatCount = 0, nextBeatMs = 0, nightMs = 0
    for t in start..<until where kind != "empty" {
        let i = t - start
        if kind == "gappy" && (i % 1800) >= 90 { continue }
        let asleep = t < wake
        let phase = Double(i) * .pi / 2700
        let dayPulse = t >= workout && t < finish ? intensity + i % 6 : 83 + Int(6 * sin(phase)) + i % 7
        let pulse = kind == "invalid" ? 0 : asleep ? base + Int(5 * sin(phase)) + (i % 13) / 5 : dayPulse
        let interval = kind == "invalid" ? 200 : Int((60_000.0 / Double(pulse)).rounded())
        let motion = asleep ? ((i % 5400) < 50 ? 0.4 : 0.001) : 0.20
        count += 1
        #if NEW
        samples.append(.init(at: date(t), heartRate: Double(pulse), motion: motion))
        #else
        hr.append(.init(ts: t, bpm: pulse))
        gravity.append(.init(ts: t, x: i % 2 == 0 ? motion/2 : -motion/2, y: 0, z: 1))
        #endif
        // Alternate interval jitter per beat, preserving every ordinal in a second.
        // Never carry unobserved beats into a later recording segment.
        var ordinal = 0
        nextBeatMs = max(i * 1000, nextBeatMs)
        repeat {
            if cadence && nextBeatMs >= (i + 1) * 1000 { break }
            let beatIndex = cadence ? beatCount : i
            let beat = kind == "invalid" ? 200 : interval + (beatIndex.isMultiple(of: 2) ? amplitude : -amplitude)
            #if NEW
            samples.append(.init(at: date(t), rrMilliseconds: Double(beat), beatOrdinal: ordinal))
            #elseif RYAN
            rr.append(.init(ts: t, rrMs: beat, ord: cadence ? ordinal : nil))
            #else
            rr.append(.init(ts: t, rrMs: beat, sourceOrdinal: cadence ? ordinal : nil))
            #endif
            if asleep { nightMs += beat }
            ordinal += 1
            beatCount += 1
            nextBeatMs += beat
        } while cadence && kind != "invalid"
    }
    if staging {
        // Supply the same confirmed window, no padding or adjacent wake, and
        // ablate RR to distinguish stage priors from spectral features.
        var fields = [String(day)]
        // Common confirmed sleep total, independent of predicted stages.
        let duration = Double(wake - start) / 60
        let slept = duration - Double(10 + (day * 7) % 23)
        var scores = [Double?]()
        for includeBeats in [true, false] {
            #if NEW
            let report = MetricsEngine.evaluate(.init(day: midnight, timeZone: zone, asOf: date(wake),
                profile: AthleteProfile(sleepGoalMinutes: 480),
                samples: includeBeats ? samples : samples.filter { $0.rrMilliseconds == nil },
                history: prior, sleep: [.init(start: midnight, end: date(wake), asleepMinutes: slept)]))
            if includeBeats {
                scores = [report.sleepNeedMinutes, report.sleepDebtMinutes, report.hrv,
                          report.restingHR, report.sleepScore, report.recovery]
                prior.append(.init(day: midnight, hrv: report.hrv, restingHR: report.restingHR,
                    strain: effort(day) * 0.21, sleepMinutes: slept, napMinutes: nap(day),
                    sleepDebtMinutes: report.sleepDebtMinutes, bedtime: midnight, wake: date(wake)))
            }
            let stages = report.sleep!.stages
            for stage in [StageInterval.Stage.deep, .rem] {
                fields.append(decimal(stages.filter { $0.stage == stage }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / 60))
            }
            #else
            let stages = SleepStagerV2.stageSession(start: start, end: wake, grav: gravity, hr: hr,
                                                   rr: includeBeats ? rr : [], resp: [])
            func seconds(_ stage: String) -> Double {
                stages.filter { $0.stage == stage }.reduce(0) { $0 + Double($1.end - $1.start) }
            }
            fields += [decimal(seconds("deep") / 60), decimal(seconds("rem") / 60)]
            if includeBeats {
                let buckets = Dictionary(grouping: rr) { ($0.ts - start) / 300 }
                let windows = buckets.keys.sorted().compactMap { index in
                    HRVAnalyzer.analyze(rawRR: buckets[index]!.map { Double($0.rrMs) }).rmssd
                }
                let hrv = windows.reduce(0, +) / Double(windows.count)
                // Verify this analytical five-minute floor against both candidate reports.
                let resting = Double(base - 3)
                let need: Double, debt: Double?, score: Double
                #if RYAN
                need = 480
                debt = nil
                score = AnalyticsEngine.Rest.composite(tstSeconds: slept * 60, inBedSeconds: duration * 60,
                    efficiency: slept / duration, restorativeSeconds: seconds("deep") + seconds("rem"),
                    needHours: 8, consistency: nil, deepSeconds: seconds("deep"))
                #else
                let baseline = SleepNeedV2.estimateBaseline(history: [], userOverrideMinutes: 480)
                let plan = SleepNeedV2.calculate(.init(baseline: baseline,
                    previousDayEffort: day == 0 ? nil : effort(day - 1), sleepDebtMinutes: debtBalance,
                    recentNapMinutes: day == 0 ? 0 : nap(day - 1)))
                debtBalance = SleepNeedV2.updateDebt(previousBalanceMinutes: debtBalance,
                    need: plan, mainSleepMinutes: slept).newBalanceMinutes
                need = plan.totalMinutes
                debt = debtBalance
                let timing = SleepPerformanceV2.SleepTiming(onsetMinute: 0, wakeMinute: Int(duration))
                let consistency = SleepPerformanceV2.consistency(current: timing, priorNights: timings)
                timings.append(timing)
                score = SleepPerformanceV2.score(.init(mainSleepMinutes: slept, need: plan,
                    efficiency: slept / duration, consistency: consistency, lowStressQuality: nil))!.score
                #endif
                let bh = Baselines.foldHistory(Array(hrvHistory.suffix(21)), cfg: Baselines.hrvCfg)
                let br = Baselines.foldHistory(Array(rhrHistory.suffix(21)), cfg: Baselines.restingHRCfg)
                let recovery = RecoveryScorer.recovery(hrv: hrv, rhr: resting, resp: nil,
                    hrvBaseline: bh.usable ? RecoveryScorer.DriverBaseline(bh) : nil,
                    rhrBaseline: br.usable ? RecoveryScorer.DriverBaseline(br) : nil,
                    respBaseline: nil, sleepPerf: score / 100, hrvBaselineUsable: bh.usable)
                hrvHistory.append(hrv)
                rhrHistory.append(resting)
                scores = [need, debt, hrv, resting, score, recovery]
            }
            #endif
        }
        print((fields + scores.map(decimal)).joined(separator: ","))
        continue
    }
    // Each special case is an independent cold start.
    if day >= 24 {
        #if NEW
        prior.removeAll()
        #else
        hrvHistory.removeAll()
        rhrHistory.removeAll()
        #endif
    }
    let tick = DispatchTime.now().uptimeNanoseconds
    let cpu = clock()
    #if NEW
    let report = MetricsEngine.evaluate(DayInput(day: midnight, timeZone: zone, asOf: date(until),
        profile: AthleteProfile(age: 25, maximumHR: 190, weightKg: 75, heightCm: 176, sex: .male, sleepGoalMinutes: 480),
        samples: samples, history: prior))
    let hrv = report.hrv, rhr = report.restingHR, strain = report.strain, kcal = report.calories
    let score = report.sleepScore, recovery = report.recovery, slept = report.sleep?.asleepMinutes
    func minutes(_ stage: StageInterval.Stage) -> Double? {
        (report.sleep?.stages.filter { $0.stage == stage }.reduce(0.0) { $0 + $1.end.timeIntervalSince($1.start) }).map { $0 / 60 }
    }
    let deep = minutes(.deep), rem = minutes(.rem)
    prior.append(.init(day: midnight, hrv: hrv, restingHR: rhr, strain: strain, sleepMinutes: slept,
                       sleepDebtMinutes: report.sleepDebtMinutes, bedtime: report.sleep?.start, wake: report.sleep?.end))
    #else
    let profile = UserProfile(weightKg: 75, heightCm: 176, age: 25, sex: "male")
    let bh = Baselines.foldHistory(Array(hrvHistory.suffix(21)), cfg: Baselines.hrvCfg)
    let br = Baselines.foldHistory(Array(rhrHistory.suffix(21)), cfg: Baselines.restingHRCfg)
    #if RYAN
    let report = AnalyticsEngine.analyzeDay(day: dateName, hr: hr, rr: rr, gravity: gravity,
        dayHr: hr, dayGravity: gravity, profile: profile, baselines: .init(hrv: bh, restingHR: br),
        maxHROverride: 190, tzOffsetSeconds: offset, sleepNeedHours: 8, useSleepStagerV2: true)
    #else
    let report = AnalyticsEngine.analyzeDay(day: dateName, hr: hr, rr: rr, gravity: gravity,
        dayHr: hr, dayGravity: gravity, profile: profile, baselines: .init(hrv: bh, restingHR: br),
        maxHROverride: 190, tzOffsetSeconds: offset, dayInterval: start..<next, nowTs: until,
        sleepNeedHours: 8, useSleepStagerV2: true)
    #endif
    let hrv = report.daily.avgHrv, rhr = report.daily.restingHr.map(Double.init)
    let strain = report.strain.map { $0 * 0.21 }, kcal = report.daily.activeKcalEst
    let score = report.restScore, recovery = report.recovery, slept = report.daily.totalSleepMin
    let deep = report.daily.deepMin, rem = report.daily.remMin
    hrvHistory.append(hrv)
    rhrHistory.append(rhr)
    #endif
    let used = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - tick) / 1_000_000
    let fields: [Double?] = [hrv, rhr, slept, deep, rem, score, recovery, strain, kcal, elapsed, used]
    let observed = Double(min(until, wake) - start) * 1000
    let extra = cadence ? [String(beatCount), decimal(Double(nightMs) / observed)] : []
    print(([String(day),kind,dateName,String(next-start),String(count)] + fields.map(decimal) + extra).joined(separator: ","))
}
