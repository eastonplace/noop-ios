import Foundation
#if DAILY
// Compiled alongside both evaluation functions in a temporary directory.
#elseif NEW
import NOOPMetrics
#else
import StrandAnalytics
import WhoopProtocol
#endif

// Offline replay only. Supply completed sleep records, not inferred phases,
// so the comparison isolates date attribution from sleep detection.
typealias Block = (raw: Int, start: Int, end: Int, nap: Bool)
typealias Point = (ts: Int, bpm: Int, ticks: Int)
func date(_ t: Int) -> Date { Date(timeIntervalSince1970: Double(t)) }
func time(_ d: Date) -> Int { Int(d.timeIntervalSince1970) }
func number(_ n: Double?) -> String { n.map { String(format: "%.6f", $0) } ?? "" }
var calendar = Calendar(identifier: .gregorian)
calendar.timeZone = TimeZone(identifier: "America/New_York")!
let labels = ["normal","late","edited","nap","short","split","missing","normal",
              "overlap","ambiguous","napOnly","midnight","early","late"]
#if DAILY
print("day,kind,date,hours,witness,current,civil,currentNoon,civilNoon,hrv,recovery")
#else
print("day,kind,date,hours,witness,from,to,steps,workouts,activity,civilSteps,civilActivity,currentDaily,gate,previewFrom,previewTo,previewActivity")
#endif
for (season, parts) in [(3,1),(10,25)].enumerated() {
    let base = calendar.date(from: DateComponents(year: 2026, month: parts.0, day: parts.1))!
    func midnight(_ i: Int) -> Int { time(calendar.date(byAdding: .day, value: i, to: base)!) }
    func at(_ i: Int, _ minute: Int) -> Int {
        let m = (minute + 1440) % 1440
        let day = date(midnight(i + (minute < 0 ? -1 : 0)))
        return time(calendar.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: day)!)
    }
    func blocks(_ i: Int) -> [Block] {
        func sleep(_ start: Int, _ end: Int, raw: Int? = nil, nap: Bool = false) -> Block {
            (at(i, raw ?? start), at(i, start), at(i, end), nap)
        }
        switch labels[(i + labels.count) % labels.count] {
        case "late": return [sleep(70, 520)]
        case "edited": return [sleep(30, 450, raw: -90)]
        case "nap": return [sleep(-60, 420), sleep(820, 855, nap: true)]
        case "short": return [sleep(90, 240)]
        case "split": return [sleep(-90, 75), sleep(95, 435)]
        case "missing": return []
        case "overlap": return [sleep(-120, 390), sleep(5, 440)]
        case "ambiguous": return [sleep(-150, 60), sleep(240, 450)]
        case "napOnly": return [sleep(760, 815, nap: true)]
        case "midnight": return [sleep(0, 415)]
        case "early": return [sleep(-150, 360)]
        default: return [sleep(-60, 420)]
        }
    }
    // One continuous timeline per season. Steps wrap at 16 bits. A short
    // effort just after midnight exposes late-onset gaps. A second bout
    // before midnight exposes overlaps. Workload increases over four weeks.
    let first = midnight(-1)
    var points = [Point](), workouts = [Int](), ticks = 65480
    for i in -1...29 {
        let early = at(i, 15), midday = at(i, 710), late = at(i, 23 * 60 + 30)
        let duration = (12 + max(i, 0)) * 60
        workouts += [early, midday, late]
        for t in stride(from: midnight(i), to: midnight(i + 1), by: 10) {
            let active = (midday..<midday + duration).contains(t)
            let edge = (early..<early + 600).contains(t) || (late..<late + 900).contains(t)
            ticks = (ticks + (active || edge ? 12 : (t % 600 == 0 ? 1 : 0))) & 65535
            points.append((t, active ? 143 + max(i, 0) : edge ? 162 : 60, ticks))
        }
    }
    #if !NEW
    let sessions = (-1...29).flatMap(blocks).map {
        #if OLD
        SleepSession(start: $0.raw, end: $0.end, efficiency: 1, stages: [], restingHR: nil, avgHRV: nil)
        #else
        SleepSession(start: $0.start, end: $0.end, efficiency: 1, stages: [], restingHR: nil, avgHRV: nil)
        #endif
    }
    #endif
    #if RYAN
    var boundaries = [PhysiologicalSteps.CycleBoundary]()
    for i in -1...29 {
        let offset = calendar.timeZone.secondsFromGMT(for: date(midnight(i)))
        let proposed = blocks(i).map { b in
            PhysiologicalSteps.SleepBlock(onset: b.raw, end: b.end, editedOnset: b.start == b.raw ? nil : b.start,
                                          kind: b.nap ? .nap : .unclassified)
        }
        let classified = PhysiologicalSteps.classifyForCycle(proposed, offsetSec: offset, habitualMidsleepSec: nil)
        if let start = classified.filter({ $0.kind == .mainSleep }).map(\.effectiveOnset).min() {
            boundaries.append(.init(sleepId: String(i), onset: start))
        }
    }
    let windows = PhysiologicalSteps.cycleWindows(boundaries, now: midnight(30))
    for (a,b) in zip(windows, windows.dropFirst()) { precondition(a.endExclusive == b.onset) }
    // Live missing-sleep fallback, separate from historical cycle construction.
    let start = at(0, -60), offset = calendar.timeZone.secondsFromGMT(for: date(start))
    let prior = DayCycleWindow(id: "test", startInclusive: start, endExclusive: midnight(1),
                               displayDay: "test", source: .detectedSleep)
    func active(_ age: Int, _ sleep: DayCycleWindow?) -> DayCycleWindow {
        DayCycleResolver.activeWindow(mode: .sleepOnset, latestSleep: sleep, now: start + age, offsetSec: offset)
    }
    precondition(active(40 * 3600 - 1, prior).startInclusive == start)
    precondition(active(40 * 3600, prior).startInclusive == midnight(1))
    precondition(active(10 * 3600, nil).startInclusive == midnight(0))
    #elseif OLD
    func onset(_ i: Int) -> Int? {
        // AN-05 uses analyzeDay's matched detections (before the edited
        // rollup), including daytime blocks when there is no overnight sleep.
        let nights = blocks(i).map { SleepStageTotals.NightBlock(start: $0.raw, end: $0.end) }
        return AnalyticsEngine.cycleStart(nights, offsetSec: calendar.timeZone.secondsFromGMT(for: date(midnight(i))))
    }
    #endif
    for i in 0..<28 {
        let day = midnight(i), next = midnight(i+1), civil = day..<next
        func rows(_ span: Range<Int>) -> ArraySlice<Point> { points[(span.lowerBound-first)/10..<(span.upperBound-first)/10] }
        func measure(_ span: Range<Int>, civilMode: Bool) -> (steps: Int?, activity: Double?) {
            let stream = rows(span)
            #if NEW
            var meter = ActivityMeter(maximumHR: 190, restingHR: 60)
            let steps = stream.map { item in
                meter.append(at: date(item.ts), bpm: Double(item.bpm))
                return StepReading(at: date(item.ts), counter: item.ticks, activityClass: 1)
            }
            return (StepCounter.steps(steps), meter.strain)
            #else
            let hr = stream.map { HRSample(ts: $0.ts, bpm: $0.bpm) }
            let steps = stream.map { StepSample(ts: $0.ts, counter: $0.ticks, activityClass: 1) }
            #if OLD
            let activity = StrainScorerV2.strain(hr, maxHR: 190, restingHR: 60, mode: .activity)
            return (SleepAwareStepCounter.stepsInWindow(steps, sleepSessions: sessions),
                    activity.map(StrainScorerV2.displayValue(fromStored:)))
            #else
            let activity = StrainScorer.strain(hr, maxHR: 190, restingHR: 60, method: .edwards,
                                                sex: "male", diag: { _ in }).map { $0 * 0.21 }
            if civilMode { return (StepsCounter.stepsInWindow(steps), activity) }
            let p = points[stream.startIndex - 1]
            let counter = SleepAwareStepCounter.Accumulator(sleepSessions: sessions, hasActivityClasses: true)
            counter.acceptPage([StepSample(ts: p.ts, counter: p.ticks, activityClass: 1)])
            counter.acceptPage(steps)
            return (counter.finish().totalTicks, activity)
            #endif
            #endif
        }
        let baseline = measure(civil, civilMode: true)
        var current: Double?
        let span: Range<Int>?
        #if NEW
        let readings = rows((day - 64800)..<next).map { MetricSample(at: date($0.ts), heartRate: Double($0.bpm)) }
        let nights = blocks(i).map { SleepWindow(start: date($0.start), end: date($0.end), isNap: $0.nap,
                                                 corrected: $0.raw != $0.start, asleepMinutes: Double($0.end - $0.start)/60) }
        let report = MetricsEngine.evaluate(.init(day: date(day), timeZone: calendar.timeZone, asOf: date(next),
            profile: .init(maximumHR: 190, restingHR: 60), samples: readings, sleep: nights,
            steps: baseline.steps, detectSleep: false))
        span = (report.sleep.map { time($0.start) } ?? day)..<next
        current = report.strain
        #elseif OLD
        let end = AnalyticsEngine.CycleEnd.next(cycleStart: onset(i+1), nextDayInterval: next..<midnight(i+2))
        span = (onset(i) ?? day)..<end
        #else
        span = windows.first { $0.sleepId == String(i) }.map { $0.onset..<$0.endExclusive }
        #endif
        let result = span.map { measure($0, civilMode: false) }
        let witness = rows(civil).reduce(0) { $0 + ($1.ts - day + 1) * ($1.bpm + $1.ticks) }
        let parts = calendar.dateComponents([.year, .month, .day], from: date(day))
        let stamp = String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
        var fields = [String(i + 28 * season), labels[i % labels.count], stamp, String(civil.count / 3600), String(witness)]
        fields += [span.map { String(($0.lowerBound - day)/60) } ?? "", span.map { String(($0.upperBound - next)/60) } ?? ""]
        #if RYAN
        fields += [result?.steps.map(String.init) ?? "", span.map { String(workouts.filter($0.contains).count) } ?? ""]
        #else
        fields += [baseline.steps.map(String.init) ?? "", String(workouts.filter(civil.contains).count)]
        #endif
        fields += [number(result?.activity), baseline.steps.map(String.init) ?? "", number(baseline.activity), number(current)]
        #if NEW
        // Review-only continuity experiment. Ambiguous or absent anchors
        // are shared midnight seams. Hold BOTH adjacent days for review.
        func seam(_ j: Int) -> (time: Int, flag: String) {
            let list = blocks(j).filter { !$0.nap }.sorted { $0.start < $1.start }
            guard let item = list.first else { return (midnight(j), "missing") }
            if list.count > 1 { return (midnight(j), item.end > list[1].start ? "overlap" : "multiple") }
            guard (3*3600...16*3600).contains(item.end-item.start) else { return (midnight(j), "duration") }
            return (item.start, "ok")
        }
        let left = seam(i), right = seam(i+1)
        let preview = left.time..<right.time
        precondition((18*3600...40*3600).contains(preview.count))
        let gate = left.flag != "ok" ? left.flag : right.flag != "ok" ? "next-" + right.flag : "paired"
        fields += [gate, String((left.time-day)/60), String((right.time-next)/60),
                   number(measure(preview, civilMode: false).activity)]
        #else
        fields += ["", "", "", ""]
        #endif
        #if DAILY
        func paired(until stop: Int) throws -> [String] {
            var samples = readings.filter { time($0.at) < stop }
            // Add measured beat intervals and a fixed synthetic baseline to
            // verify that the sleep, HRV and recovery fields remain identical.
            if let start = nights.first(where: { !$0.isNap }).map({ time($0.start) }) {
                for t in start..<min(stop, start + 600) {
                    samples.append(.init(at: date(t), rrMilliseconds: t.isMultiple(of: 2) ? 980 : 1020))
                }
            }
            let history = (1...30).map { ago in
                DayHistory(day: date(midnight(i-ago)), hrv: Double(38 + ago % 7),
                           restingHR: Double(58 + ago % 6), strain: Double(ago % 12), sleepMinutes: 420)
            }
            let input = DayInput(day: date(day), timeZone: calendar.timeZone, asOf: date(stop),
                profile: .init(maximumHR: 190, restingHR: 60), samples: samples, history: history,
                sleep: nights.filter { time($0.end) <= stop }, steps: measure(day..<stop, civilMode: true).steps,
                detectSleep: false)
            let a = MetricsEngine.evaluate(input), b = CivilEngine.evaluate(input)
            precondition(a.modelID == "noop3.0-candidate.3" && b.modelID == "noop3.0-candidate.4")
            precondition(a.sleep == b.sleep && a.hrv == b.hrv && a.recovery == b.recovery)
            let encoder = JSONEncoder()
            func fixed(_ report: DayReport) throws -> NSDictionary {
                var obj = try JSONSerialization.jsonObject(with: encoder.encode(report)) as! [String: Any]
                for key in ["modelID","strain","coverageSeconds","zoneSeconds","trainingLoad"] { obj.removeValue(forKey: key) }
                return obj as NSDictionary
            }
            let left = try fixed(a), right = try fixed(b)
            precondition(left == right)
            precondition(b.coverageSeconds == Double(stop - day - 10))
            if stop == next { precondition(a.strain == current) }
            return [number(a.strain), number(b.strain), number(b.hrv), number(b.recovery)]
        }
        let full = try paired(until: next), noon = try paired(until: at(i,720))
        print((Array(fields.prefix(5)) + full.prefix(2) + noon.prefix(2) + full.suffix(2)).joined(separator: ","))
        #else
        print(fields.joined(separator: ","))
        #endif
    }
}
