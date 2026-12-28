import Foundation
#if NEW
import NOOPMetrics
#else
import StrandAnalytics
import WhoopProtocol
#endif

// Input is the digest-checked 2.0.4 demo only. Ignore all precomputed scores,
// sessions, workouts and other sources. Use one fixed test profile.
func instant(_ time: Int) -> Date { Date(timeIntervalSince1970: Double(time)) }
func text(_ value: Double?) -> String {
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

let file = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
var pulses = [(time: Int, value: Int)](), beats = pulses, days = [String]()
for line in file.split(separator: "\n") {
    let row = line.split(separator: ",")
    switch row[0] {
    case "D": days.append(String(row[1]))
    case "H": pulses.append((Int(row[1])!, Int(row[2])!))
    case "R": beats.append((Int(row[1])!, Int(row[2])!))
    default: preconditionFailure("Bad input")
    }
}
precondition(days.count == 120 && pulses.count == 40389 && beats.count == 3738)
let through = max(pulses.last!.time, beats.last!.time) + 1
#if NEW
var prior = [DayHistory]()
#else
var hrvHistory = [Double?]()
var rhrHistory = [Double?]()
#endif
print("day,date,dayHR,dayRR,asleepMin,restingHR,hrv,recovery,strain,fixedStrain")
for (day, key) in days.enumerated() {
    let midnight = formatter.date(from: key)!
    let start = Int(midnight.timeIntervalSince1970)
    let next = Int(calendar.date(byAdding: .day, value: 1, to: midnight)!.timeIntervalSince1970)
    let until = min(next, through)
    let window = (start - 30 * 3600)..<until
    let night = pulses.filter { window.contains($0.time) }
    let intervals = beats.filter { window.contains($0.time) }
    let civil = night.filter { $0.time >= start }
    let countRR = intervals.filter { $0.time >= start }.count
    #if NEW
    let samples = night.map { MetricSample(at: instant($0.time), heartRate: Double($0.value)) }
        + intervals.map { MetricSample(at: instant($0.time), rrMilliseconds: Double($0.value), beatOrdinal: 0) }
    let report = MetricsEngine.evaluate(.init(day: midnight, timeZone: zone, asOf: instant(until),
        profile: AthleteProfile(age: 25, maximumHR: 190, weightKg: 75, heightCm: 176, sex: .male, sleepGoalMinutes: 480),
        samples: samples, history: prior))
    let slept = report.sleep?.asleepMinutes, rhr = report.restingHR, hrv = report.hrv
    let strain = report.strain, recovery = report.recovery
    var meter = ActivityMeter(maximumHR: 190, restingHR: 60)
    for pulse in civil { meter.append(at: instant(pulse.time), bpm: Double(pulse.value)) }
    let fixed = meter.strain
    prior.append(.init(day: midnight, hrv: hrv, restingHR: rhr, strain: strain, sleepMinutes: slept,
                       sleepDebtMinutes: report.sleepDebtMinutes, bedtime: report.sleep?.start, wake: report.sleep?.end))
    #else
    let hr = night.map { HRSample(ts: $0.time, bpm: $0.value) }
    let dayHR = civil.map { HRSample(ts: $0.time, bpm: $0.value) }
    let rr = intervals.map { RRInterval(ts: $0.time, rrMs: $0.value) }
    let bh = Baselines.foldHistory(Array(hrvHistory.suffix(21)), cfg: Baselines.hrvCfg)
    let br = Baselines.foldHistory(Array(rhrHistory.suffix(21)), cfg: Baselines.restingHRCfg)
    let profile = UserProfile(weightKg: 75, heightCm: 176, age: 25, sex: "male")
    let offset = zone.secondsFromGMT(for: midnight)
    #if RYAN
    let report = AnalyticsEngine.analyzeDay(day: key, hr: hr, rr: rr, gravity: [],
        dayHr: dayHR, dayGravity: [], profile: profile, baselines: .init(hrv: bh, restingHR: br),
        maxHROverride: 190, tzOffsetSeconds: offset, sleepNeedHours: 8, useSleepStagerV2: true)
    let raw = StrainScorer.strain(dayHR, maxHR: 190, restingHR: 60)
    #else
    let report = AnalyticsEngine.analyzeDay(day: key, hr: hr, rr: rr, gravity: [],
        dayHr: dayHR, dayGravity: [], profile: profile, baselines: .init(hrv: bh, restingHR: br),
        maxHROverride: 190, tzOffsetSeconds: offset, dayInterval: start..<next, nowTs: until,
        sleepNeedHours: 8, useSleepStagerV2: true)
    let raw = StrainScorerV2.strain(dayHR, maxHR: 190, restingHR: 60, mode: .activity)
    #endif
    let slept = report.daily.totalSleepMin, rhr = report.daily.restingHr.map(Double.init), hrv = report.daily.avgHrv
    let strain = report.strain.map { $0 * 0.21 }, recovery = report.recovery, fixed = raw.map { $0 * 0.21 }
    hrvHistory.append(hrv)
    rhrHistory.append(rhr)
    #endif
    let fields: [Double?] = [slept, rhr, hrv, recovery, strain, fixed]
    print(([String(day), key, String(civil.count), String(countRR)] + fields.map(text)).joined(separator: ","))
}
