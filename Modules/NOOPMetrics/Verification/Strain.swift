import Foundation
#if NEW
import NOOPMetrics
#else
import StrandAnalytics
import WhoopProtocol
#endif

// This comparison runs outside the app. Feed every engine the same ordered
// integer pulse samples, without relying on that engine's window detection.
typealias Pulse = (at: Int, bpm: Int)
func date(_ second: Int) -> Date { Date(timeIntervalSince1970: Double(second)) }
func decimal(_ value: Double?) -> String {
    guard let value else { return "" }
    precondition(value.isFinite)
    return String(format: "%.8f", value)
}

#if NEW
// Experimental, verification-only implementations of Ryan 2a1de760. No
// memoization, intermediate duration array, app dependencies or persistence.
// The coefficient pair and its baseline/ceiling must always travel together.
struct Curve {
    let scale, exponent, floor, denominator: Double
    init(_ scale: Double, _ exponent: Double) {
        self.scale = scale
        self.exponent = exponent
        floor = 0.1 * scale * exp(0.1 * exponent)
        denominator = 1 + 1_440 * (scale * exp(exponent) - floor)
    }
    func net(_ fraction: Double) -> Double {
        max(0, fraction * scale * exp(exponent * fraction) - floor)
    }
}

func shadow(_ readings: [Pulse], maxHR: Int, rest: Int) -> [Double?] {
    guard maxHR > rest, readings.count >= 20,
          readings.count >= 600 || readings.last!.at - readings.first!.at >= 600 else {
        return [nil, nil, nil]
    }
    let male = Curve(0.64, 1.92), female = Curve(0.86, 1.67)
    var edwards = 0.0, men = 0.0, women = 0.0
    var seconds = 1
    for i in readings.indices {
        let row = readings[i]
        if i + 1 < readings.count {
            let gap = readings[i + 1].at - row.at
            precondition(gap >= 0)
            seconds = min(120, max(1, gap))
        }
        let minutes = Double(seconds) / 60
        let pct = Double(row.bpm - rest) / Double(maxHR - rest) * 100
        let fraction = min(1, max(0, pct / 100))
        let weight: Double
        switch pct {
        case ..<50: weight = 0
        case ..<60: weight = 1
        case ..<70: weight = 2
        case ..<80: weight = 3
        case ..<90: weight = 4
        default: weight = 5
        }
        edwards += minutes * weight
        men += minutes * male.net(fraction)
        women += minutes * female.net(fraction)
    }
    func points(_ dose: Double, _ denominator: Double) -> Double {
        // Round on the 0–100 scale, then convert, as in Ryan's public API.
        ((100 * log(1 + dose) / log(denominator)) * 100).rounded() / 100 * 0.21
    }
    return [points(edwards, 7201), points(men, male.denominator), points(women, female.denominator)]
}
#endif

var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/New_York")!
var index = 0
print("day,kind,samples,span,weightedPulse,rest,maxHR,sleep,steps,energy,activity,daily,edwards,banisterM,banisterF")
func compare(_ kind: String, _ readings: [Pulse], rest: Int = 60, maxHR: Int = 160,
             sleep: Int? = nil, steps: Int? = nil, energy: Double? = nil) {
    let stamp = kind == "spring" ? (3, 9) : kind == "fall" ? (11, 2) : (1, 1 + index % 28)
    let midnight = calendar.date(from: DateComponents(year: 2025, month: stamp.0, day: stamp.1))!
    let next = calendar.date(byAdding: .day, value: 1, to: midnight)!
    let start = Int(midnight.timeIntervalSince1970)
    let duration = Int(next.timeIntervalSince(midnight))
    precondition(readings.allSatisfy { (0..<duration).contains($0.at) && (30...240).contains($0.bpm) })
    let span = (readings.last?.at ?? 0) - (readings.first?.at ?? 0)
    let sum = readings.reduce(0) { $0 + ($1.at + 1) * $1.bpm }
    var fields = [String(index), kind, String(readings.count), String(span), String(sum),
                  String(rest), String(maxHR), sleep.map(String.init) ?? "", steps.map(String.init) ?? "", decimal(energy)]
    var activity: Double?, daily: Double?
    var upstream: [Double?] = [nil, nil, nil]
    #if NEW
    let profile = AthleteProfile(maximumHR: Double(maxHR), restingHR: Double(rest))
    var meter = ActivityMeter(maximumHR: Double(maxHR), restingHR: Double(rest))
    let samples = readings.map { point in
        let time = date(start + point.at)
        meter.append(at: time, bpm: Double(point.bpm))
        return MetricSample(at: time, heartRate: Double(point.bpm))
    }
    activity = meter.strain
    let nights = sleep.map {
        [SleepWindow(start: midnight, end: date(start + $0 * 60), asleepMinutes: Double($0))]
    } ?? []
    let report = MetricsEngine.evaluate(DayInput(day: midnight, timeZone: calendar.timeZone, asOf: next,
        profile: profile, samples: samples, sleep: nights, steps: steps, activeEnergyKcal: energy, detectSleep: false))
    if sleep != nil { precondition(report.restingHR == Double(rest)) }
    daily = report.strain
    upstream = shadow(readings, maxHR: maxHR, rest: rest)
    #else
    let samples = readings.map { HRSample(ts: start + $0.at, bpm: $0.bpm) }
    #if OLD
    let context = StrainScorerV2.DayContext(validWornSleepMinutes: sleep.map(Double.init), steps: steps,
        activeEnergyKcal: energy, hasWearCoverage: sleep != nil || !samples.isEmpty)
    func score(_ mode: StrainScorerV2.Mode) -> Double? {
        StrainScorerV2.strain(samples, maxHR: Double(maxHR), restingHR: Double(rest), mode: mode)
            .map(StrainScorerV2.displayValue(fromStored:))
    }
    activity = score(.activity)
    daily = score(.physiologicalDay(context))
    #elseif RYAN
    func score(_ method: StrainScorer.Method, _ sex: String) -> Double? {
        // Request an independent calculation rather than accepting a memo hit.
        StrainScorer.strain(samples, maxHR: Double(maxHR), restingHR: Double(rest),
                            method: method, sex: sex, diag: { _ in }).map { $0 * 0.21 }
    }
    upstream = [score(.edwards, "male"), score(.banister, "male"), score(.banister, "female")]
    precondition(score(.edwards, "female") == upstream[0])
    #endif
    #endif
    fields += ([activity, daily] + upstream).map(decimal)
    print(fields.joined(separator: ","))
    index += 1
}

// 24 profiles observed at three cadences, including a dense live workout
// surrounded by 30 s history. Withhold background floors on these rows.
for day in 0..<24 {
    let start = 14 * 3600, end = start + (20 + day % 7 * 5) * 60
    let peak = [95, 128, 165, 182, 115, 145][day % 6]
    let rest = 52 + day * 3 % 10
    let wake = [480, 450, 510, 420, 390, 540][day % 6] * 60
    let full: [Pulse] = (0..<86_400).map { t in
        let phase = Double(t) * .pi / 2700
        if t < wake { return (t, rest + Int(5 * sin(phase)) + (t % 13) / 5) }
        if t < start || t >= end { return (t, 83 + Int(6 * sin(phase)) + t % 7) }
        return (t, peak + t % 6)
    }
    compare("dense-\(day)", full, rest: rest, maxHR: 190)
    compare("sparse-\(day)", full.filter { $0.at % 30 == 0 }, rest: rest, maxHR: 190)
    compare("mixed-\(day)", full.filter { $0.at % 30 == 0 || (start..<end).contains($0.at) }, rest: rest, maxHR: 190)
}

func constant(_ count: Int, _ gap: Int = 1, _ bpm: Int = 145) -> [Pulse] {
    (0..<count).map { ($0 * gap, bpm) }
}
let knots = [10, 30, 40, 50, 60, 70, 80, 90, 100]
for reserve in [-5, 0, 5] + knots.flatMap({ [$0 - 1, $0, $0 + 1] }) {
    compare("reserve-\(reserve)", constant(61, 30, 60 + reserve))
}
for count in [0, 599, 600, 601] { compare("denseCount-\(count)", constant(count)) }
for count in [19, 20] { compare("distinct-\(count)", constant(count, 35)) }
for count in [20, 21] { compare("sparseCount-\(count)", constant(count, 30)) }
for gap in [90, 91, 119, 120, 121] { compare("gap-\(gap)", constant(21, gap)) }
compare("gapBeforeEnd", constant(601, 1, 60) + [(3500, 160)])
compare("gapAfterPeak", constant(601, 1, 60) + [(601, 160), (3500, 60)])
compare("unpairedPeak", constant(601, 1, 60) + [(601, 160)])
compare("coincident", constant(19, 35) + [(630, 160)])
compare("coincidentDense", (0..<300).flatMap { [($0, 60), ($0, 160)] })
for (kind, hours) in [("spring", 23), ("ordinary", 24), ("fall", 25)] {
    compare(kind, constant(hours * 120, 30, 160))
}
compare("stepFloor", constant(1200, 1, 60), steps: 8000)
compare("energyFloor", constant(1200, 1, 60), energy: 600)
compare("wornSleep", constant(28_800, 1, 60), sleep: 480)
compare("littleWear", constant(19, 35), steps: 8000)
compare("noWear", [], steps: 8000)
