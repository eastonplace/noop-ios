import Foundation
import Darwin
#if NEW
import NOOPMetrics
#else
import StrandAnalytics
import WhoopProtocol
#endif

func decimal(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "" }
    return String(format: "%.6f", value)
}

func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(second)) }
let utc = TimeZone(secondsFromGMT: 0)!
#if NEW
var prior = [DayHistory]()
#else
var hrvHistory = [Double?]()
var rhrHistory = [Double?]()
#endif

print("day,seconds,hrv,restingHR,deepMin,remMin,sleepScore,recovery,strain,projection,lowerBound,wallMS,cpuMS")
for day in 0..<24 {
    let start = 1_735_689_600 + day * 86_400
    let end = start + [480,450,510,420,390,540][day % 6] * 60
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
    for t in start..<finish where t < end || t >= workout {
        let i = t - start
        let asleep = t < end
        let phase = Double(i) * .pi / 2700
        let pulse = asleep ? base + Int(5 * sin(phase)) + (i % 13) / 5 : intensity + i % 6
        let beat = Int((60_000.0 / Double(pulse)).rounded()) + (i % 2 == 0 ? amplitude : -amplitude)
        let motion = (i % 5400) < 50 ? 0.4 : 0.001
        #if NEW
        samples.append(.init(at: date(t), heartRate: Double(pulse), rrMilliseconds: asleep ? Double(beat) : nil,
                             motion: asleep ? motion : nil))
        #else
        hr.append(HRSample(ts: t, bpm: pulse))
        if asleep {
            rr.append(RRInterval(ts: t, rrMs: beat))
            gravity.append(GravitySample(ts: t, x: i % 2 == 0 ? motion/2 : -motion/2, y: 0, z: 1))
        }
        #endif
    }
    let tick = DispatchTime.now().uptimeNanoseconds
    let cpu = clock()
    #if NEW
    let report = MetricsEngine.evaluate(DayInput(day: date(start), timeZone: utc, asOf: date(start+86400),
        profile: AthleteProfile(age: 25, maximumHR: 190, weightKg: 75, heightCm: 176, sex: .male, sleepGoalMinutes: 480),
        samples: samples, history: prior, sleep: [.init(start: date(start), end: date(end))]))
    let hrv = report.hrv, rhr = report.restingHR, strain = report.strain
    let score = report.sleepScore, recovery = report.recovery
    func minutes(_ stage: StageInterval.Stage) -> Double {
        (report.sleep?.stages ?? []).filter { $0.stage == stage }.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / 60
    }
    let deep = minutes(.deep), rem = minutes(.rem)
    prior.append(.init(day: date(start), hrv: hrv, restingHR: rhr))
    #else
    let stages = SleepStagerV2.stageSession(start: start, end: end, grav: gravity, hr: hr, rr: rr, resp: [])
    func seconds(_ stage: String) -> Double {
        stages.filter { $0.stage == stage }.reduce(0.0) { $0 + Double($1.end - $1.start) }
    }
    let deep = seconds("deep") / 60, rem = seconds("rem") / 60
    let duration = Double(end - start), slept = duration - seconds("wake")
    let windows = stride(from: 0, to: rr.count, by: 300).compactMap { i in
        HRVAnalyzer.analyze(rawRR: rr[i..<min(i+300, rr.count)].map { Double($0.rrMs) }).rmssd
    }
    let hrv: Double? = windows.isEmpty ? nil : windows.reduce(0, +) / Double(windows.count)
    // Fixed RHR for both reference paths, equal to the lowest 5-minute mean for this fixture.
    let rhr: Double? = Double(base - 3)
    let score: Double?
    let strain: Double?
    #if RYAN
    score = AnalyticsEngine.Rest.composite(tstSeconds: slept, inBedSeconds: duration, efficiency: slept/duration,
        restorativeSeconds: (deep+rem)*60, needHours: 8, consistency: nil, deepSeconds: deep*60)
    strain = StrainScorer.strain(hr, maxHR: 190, restingHR: rhr!).map { $0 * 0.21 }
    #else
    let baseline = SleepNeedV2.estimateBaseline(history: [], userOverrideMinutes: 480)
    let need = SleepNeedV2.calculate(.init(baseline: baseline, previousDayEffort: nil, sleepDebtMinutes: 0, recentNapMinutes: 0))
    score = SleepPerformanceV2.score(.init(mainSleepMinutes: slept/60, need: need, efficiency: slept/duration,
        consistency: nil, lowStressQuality: nil))?.score
    let context = StrainScorerV2.DayContext(validWornSleepMinutes: slept/60, steps: nil, activeEnergyKcal: nil, hasWearCoverage: true)
    strain = StrainScorerV2.strain(hr, maxHR: 190, restingHR: rhr!, mode: .physiologicalDay(context)).map { $0 * 0.21 }
    #endif
    let bh = Baselines.foldHistory(Array(hrvHistory.suffix(21)), cfg: Baselines.hrvCfg)
    let br = Baselines.foldHistory(Array(rhrHistory.suffix(21)), cfg: Baselines.restingHRCfg)
    let recovery = hrv.flatMap {
        RecoveryScorer.recovery(hrv: $0, rhr: rhr!, resp: nil,
            hrvBaseline: bh.usable ? RecoveryScorer.DriverBaseline(bh) : nil,
            rhrBaseline: br.usable ? RecoveryScorer.DriverBaseline(br) : nil, respBaseline: nil,
            sleepPerf: score.map { $0 / 100 }, hrvBaselineUsable: bh.usable)
    }
    hrvHistory.append(hrv)
    rhrHistory.append(rhr)
    #endif
    let scores = (0..<day).map { 68 + Double(($0 * 7) % 22) }
    let efforts = (0..<day).map { 20 + Double(($0 * 9) % 47) }
    let hours = Double(end - start) / 3600
    #if NEW
    let estimate = RecoveryProjection(recentRecovery: scores, recentStrain: efforts.map { $0 * 0.21 },
        lastStrain: efforts.last.map { $0 * 0.21 }, sleepMinutes: hours * 60, needMinutes: 480)
    let projection = estimate?.estimate, lower = estimate?.lower
    #else
    let estimate = RecoveryForecaster.forecast(recentCharge: scores, recentEffort: efforts, todayEffort: efforts.last,
                                               plannedSleepHours: hours, needHours: 8, needNights: day)
    let projection = estimate?.charge, lower = estimate?.low
    #endif
    let used = Double(clock() - cpu) * 1000 / Double(CLOCKS_PER_SEC)
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - tick) / 1_000_000
    let fields: [Double?] = [hrv, rhr, deep, rem, score, recovery, strain, projection, lower, elapsed, used]
    print(([String(day),String(end-start)] + fields.map(decimal)).joined(separator: ","))
}
