import Foundation

/// A review prompt only. Intentionally separate from SleepWindow. Its interval
/// includes observed quiet time and is never an estimate of minutes asleep.
public struct SleepSuggestion: Sendable, Equatable {
    public enum Kind: String, Sendable { case nap, overnight }
    public let kind: Kind
    public let start, end: Date
    /// Fraction of the observed minutes in the low pulse band, not probability.
    public let coverage, averageHR: Double
    public let usesMotion: Bool
    public let reasons: [String]
}

public struct SleepReview: Sendable, Equatable {
    public enum Issue: String, Sendable {
        case optInRequired, insufficientCoverage, noRestingBaseline, noVerifiedTransition, overlap, alreadyRecorded
    }
    public let candidates: [SleepSuggestion]
    public let issues: [Issue]
    public var eligible: Bool { !candidates.isEmpty }

    fileprivate static func unavailable(_ issue: Issue) -> Self {
        Self(candidates: [], issues: [issue])
    }
}

extension MetricsEngine {
    /// Call off the main actor with one WHOOP's on-wrist HR and movement,
    /// existing sleep windows (including generated ones), and workout spans.
    /// Exclude imported and external HR before dropping source identifiers.
    /// This entry point never scores, schedules, saves, or modifies its input.
    public static func sleepReview(_ input: DayInput, optedIn: Bool, automaticNaps: Bool = false) -> SleepReview {
        guard optedIn else { return .unavailable(.optInRequired) }
        guard input.day.isTimelineDate, input.asOf.isTimelineDate else { return .unavailable(.insufficientCoverage) }
        let bounds = DayBounds(input)
        guard bounds.until > bounds.start else { return .unavailable(.insufficientCoverage) }
        let series = Series(input.samples, in: bounds)
        let slots = Int(bounds.until.timeIntervalSince(bounds.earliest)) / 60
        var minutes = Array(repeating: QuietMinute(), count: slots)
        for p in series.pulses {
            let i = (p.second - series.lower) / 60
            if i < slots { minutes[i].add(p) }
        }
        for sample in series.ordered {
            guard let movement = sample.motion.valid(0...1) else { continue }
            let second = Int(sample.at.timeIntervalSince1970)
            let i = (second - series.lower) / 60
            if i < slots { minutes[i].add(movement, second: second) }
        }
        let medians = minutes.map(\.median)
        let observed = medians.compactMap { $0 }.sorted()
        guard observed.count >= 120 else { return .unavailable(.insufficientCoverage) }
        // Ryan's HR-only anchor, weighted once per observed minute so a
        // change from history to live delivery cannot dominate the baseline.
        let low = observed[(observed.count - 1) / 10]
        guard (35...85).contains(low), let high = observed.last, high >= low + 12 else { return .unavailable(.noRestingBaseline) }
        let threshold = low * 1.05
        func date(_ i: Int) -> Date { bounds.earliest.addingTimeInterval(Double(i * 60)) }
        func elevated(_ indices: Range<Int>) -> Bool {
            indices.allSatisfy { (medians[$0] ?? 0) >= low + 12 }
        }
        let mainRecorded = input.sleep.contains {
            !$0.isNap && $0.end > $0.start && $0.end >= bounds.start && $0.end < bounds.next
        }
        var reasons = [SleepReview.Issue]()
        var suggestions = [SleepSuggestion]()
        func reject(_ reason: SleepReview.Issue) {
            if !reasons.contains(reason) { reasons.append(reason) }
        }
        func consider(_ run: Range<Int>, quiet: Int) {
            guard run.count >= 20 else { return }
            let a = run.lowerBound, b = run.upperBound
            let start = date(a), end = date(b)
            guard end >= bounds.start, end < bounds.next else { return }
            let onset = bounds.calendar.component(.hour, from: start)
            let wake = bounds.calendar.component(.hour, from: end)
            let nap = automaticNaps
                ? NapReview.allows(run, start: start, end: end, input: input, bounds: bounds,
                                   baseline: observed[observed.count / 2], medians: medians)
                : start >= bounds.start && onset >= 9 && wake < 19 && (20...120).contains(run.count)
            let overnight = !automaticNaps && (onset >= 18 || onset < 5) && (3...12).contains(wake) && (180...780).contains(run.count)
            guard nap || overnight else { return }
            if overnight && (mainRecorded || !input.detectSleep) { return reject(.alreadyRecorded) }
            if input.sleep.contains(where: { $0.start < end && $0.end > start }) { return reject(.alreadyRecorded) }
            guard a >= 5, b + 5 <= slots else { return reject(.insufficientCoverage) }
            if input.workouts.contains(where: { $0.start < date(b + 5) && $0.end > date(a - 5) }) {
                return reject(.overlap)
            }
            guard elevated(a - 5..<a), elevated(b..<b + 5) else { return reject(.noVerifiedTransition) }
            let coverage = Double(quiet) / Double(run.count)
            let window = minutes[run]
            guard coverage >= 0.90 else { return reject(.insufficientCoverage) }
            if nap {
                // Low pulse at a desk is ambiguous. Require a still period
                // bounded by movement on both sides of a daytime suggestion.
                guard window.allSatisfy(\.still),
                      minutes[a - 5..<a].contains(where: \.active),
                      minutes[b..<b + 5].contains(where: \.active) else { return reject(.insufficientCoverage) }
            } else {
                // Do not route conflicting or sparse movement through HR-only mode.
                guard window.allSatisfy({ $0.motionCount == 0 }) else { return reject(.insufficientCoverage) }
            }
            let sum = window.reduce(0.0) { $0 + $1.pulses.reduce(0, +) }
            let count = window.reduce(0) { $0 + $1.pulses.count }
            let why = nap ? "Low heart rate and little movement between active periods."
                : "Overnight heart rate stayed low between higher readings. No movement data was available."
            suggestions.append(.init(kind: nap ? .nap : .overnight, start: start, end: end,
                                     coverage: coverage, averageHR: sum / Double(count), usesMotion: nap,
                                     reasons: [why, "Quiet rest can look like sleep. Review the times before saving."]))
        }
        // At most two observed, slightly elevated minutes can separate quiet
        // minutes. An uncovered minute always ends the run, never a wake witness.
        var first: Int?, last = 0, quiet = 0
        for i in 0..<slots {
            if let bpm = medians[i], bpm <= threshold {
                if first == nil { first = i }
                last = i
                quiet += 1
            } else if let a = first, (medians[i] ?? .infinity) >= low + 12 || i - last > 2 {
                consider(a..<last + 1, quiet: quiet)
                first = nil
                quiet = 0
            }
        }
        if let a = first { consider(a..<last + 1, quiet: quiet) }
        if suggestions.filter({ $0.kind == .overnight }).count > 1 {
            suggestions.removeAll { $0.kind == .overnight }
            reject(.noVerifiedTransition)
        }
        if suggestions.isEmpty && reasons.isEmpty { reject(.noVerifiedTransition) }
        return SleepReview(candidates: suggestions, issues: reasons)
    }
}

private struct QuietMinute {
    var pulses = [Double]()
    var first = Int.max, last = Int.min
    var motionCount = 0, lastMotionSecond = Int.min
    var motionSum = 0.0, peak = 0.0

    mutating func add(_ pulse: Pulse) {
        first = min(first, pulse.second)
        last = pulse.second
        pulses.append(pulse.bpm)
    }
    mutating func add(_ motion: Double, second: Int) {
        peak = max(peak, motion)
        guard lastMotionSecond != second else { return }
        lastMotionSecond = second
        motionSum += motion
        motionCount += 1
    }
    var median: Double? {
        guard pulses.count >= 2, last - first >= 20 else { return nil }
        return pulses.percentile(0.5)
    }
    var still: Bool { motionCount >= 6 && peak < 0.2 && motionSum <= Double(motionCount) * 0.04 }
    var active: Bool { motionCount >= 6 && motionSum >= Double(motionCount) * 0.06 }
}
