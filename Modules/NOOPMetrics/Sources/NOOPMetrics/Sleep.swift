import Foundation

public extension SleepWindow {
    /// For clipped, non-overlapping stages. Missing segments (including an
    /// edited extension) and explicit unknown stages carry no measurement.
    /// An independently supplied total, including zero, bypasses this estimate.
    static func measuredMinutes(in stages: [StageInterval], elapsed: TimeInterval) -> Double? {
        var known = 0.0, asleep = 0.0
        for row in stages where row.stage != .unknown {
            let seconds = row.end.timeIntervalSince(row.start)
            known += seconds
            if row.stage != .awake { asleep += seconds }
        }
        guard asleep > 0, elapsed - known <= elapsed * 0.35 else { return nil }
        return asleep / 60
    }
}

/// The stager has two responsibilities: reconstruct evidence inside a known
/// window, and suggest an overnight window only when stillness and heart rate
/// agree. Missing epochs stay visible gaps. This is not clinical sleep staging.
struct SleepAnalysis {
    // Match the maximum elapsed main sleep span in both iPhone stagers.
    private static let maxMainSleepSeconds = 16 * 3600

    private struct Epoch {
        var pulseSum = 0.0
        var pulses = 0
        var movement = 0.0, motionSamples = 0
        var bpm: Double? { pulses >= 5 ? pulseSum / Double(pulses) : nil }
        var motion: Double? { motionSamples >= 2 ? movement / Double(motionSamples) : nil }
        func quiet(below threshold: Double) -> Bool {
            guard let bpm, let motion else { return false }
            return motion <= 0.04 && bpm <= threshold
        }
    }

    private let series: Series
    private let epochs: [Epoch]
    private let origin: Int
    private let bounds: DayBounds

    init(_ series: Series, bounds: DayBounds) {
        self.series = series
        origin = series.lower
        self.bounds = bounds
        var bins = Array(repeating: Epoch(), count: max(0, (series.upper - series.lower + 29) / 30))
        for pulse in series.pulses {
            let slot = (pulse.second - series.lower) / 30
            bins[slot].pulses += 1
            bins[slot].pulseSum += pulse.bpm
        }
        for sample in series.ordered {
            guard let movement = sample.motion.valid(0...1) else { continue }
            let slot = (Int(sample.at.timeIntervalSince1970) - series.lower) / 30
            bins[slot].motionSamples += 1
            bins[slot].movement += movement
        }
        epochs = bins
    }

    private func time(_ slot: Int) -> Date { Date(timeIntervalSince1970: Double(origin + slot * 30)) }

    /// Require a terminal wake witness. A sync cutoff or the end of a recording
    /// cannot finish the night, and an afternoon nap cannot stand in for it.
    private func detect(resting: Double?, input: DayInput) -> SleepWindow? {
        let restingEstimate = resting ?? epochs.compactMap(\.bpm).percentile(0.2)
        guard let restingEstimate else { return nil }
        let workouts = input.sleepExclusions
        let limit = min(90, restingEstimate + 12)
        var candidate: SleepWindow?
        var first: Int?, last = 0, count = 0, active = 0

        func finish() {
            defer { first = nil; count = 0; active = 0 }
            guard let start = first, active >= 6, count >= 120,
                  (last - start + 1) * 30 <= Self.maxMainSleepSeconds,
                  Double(count) / Double(last - start + 1) >= 0.70 else { return }
            let onset = time(start), wake = time(last + 1)
            let hour = bounds.calendar.component(.hour, from: onset)
            guard wake >= bounds.start, wake < bounds.next, hour >= 17 || hour < 7,
                  !input.reservedNights.contains(where: { $0.overlaps(onset..<wake) }),
                  !workouts.contains(where: { $0.start < wake && $0.end > onset }) else { return }
            if let prior = candidate, prior.end.timeIntervalSince(prior.start) >= wake.timeIntervalSince(onset) { return }
            candidate = SleepWindow(start: onset, end: wake)
        }

        for (i, epoch) in epochs.enumerated() {
            if first != nil, i - last > 30 { finish() }
            if epoch.quiet(below: limit) {
                if first == nil { first = i }
                last = i
                count += 1
                active = 0
            } else if first != nil, let bpm = epoch.bpm, (epoch.motion ?? 0) > 0.08 || bpm > limit + 4 {
                active += 1
            }
        }
        finish()
        return candidate
    }

    static func recordedNight(_ windows: [SleepWindow], bounds: DayBounds) -> SleepWindow? {
        Self.valid(windows, bounds: bounds).filter { !$0.isNap }.max {
            if $0.corrected != $1.corrected { return $1.corrected }
            return $0.end.timeIntervalSince($0.start) < $1.end.timeIntervalSince($1.start)
        }
    }

    func main(input: DayInput, resting: Double?) -> SleepWindow? {
        let selected = Self.recordedNight(input.sleep, bounds: bounds)
        let canDetect = input.detectSleep && !Self.valid(input.sleep, bounds: bounds).contains {
            $0.isNap && $0.end >= bounds.start && $0.end < bounds.next &&
            (bounds.calendar.component(.hour, from: $0.start) < 7 || $0.start < bounds.start)
        }
        guard let window = selected ?? (canDetect ? detect(resting: resting, input: input) : nil)
        else { return nil }
        let stages = window.stages.isEmpty ? infer(window) : clipped(window)
        let elapsed = window.end.timeIntervalSince(window.start)
        let minutes = window.asleepMinutes.valid(0...(elapsed / 60))
            ?? SleepWindow.measuredMinutes(in: stages, elapsed: elapsed)
        return SleepWindow(start: window.start, end: window.end, corrected: window.corrected,
                           stages: stages, asleepMinutes: minutes)
    }

    func naps(_ windows: [SleepWindow], excluding night: SleepWindow?) -> Double {
        let sorted = Self.valid(windows, bounds: bounds).filter(\.isNap).sorted { $0.start < $1.start }
        var end: Date?
        var total = 0.0
        for nap in sorted {
            if let night, nap.start < night.end && night.start < nap.end { continue }
            if let end, end > nap.start { continue }
            let value = nap.asleepMinutes.valid(0...(nap.end.timeIntervalSince(nap.start) / 60))
                ?? duration(nap.stages.isEmpty ? infer(nap) : clipped(nap))
            if value > 0 {
                total += value
                end = nap.end
            }
        }
        return total
    }

    private static func valid(_ windows: [SleepWindow], bounds: DayBounds) -> [SleepWindow] {
        windows.filter {
            $0.start >= bounds.earliest && $0.end <= bounds.until && $0.end >= bounds.start &&
            $0.end < bounds.next && $0.start < $0.end && $0.end.timeIntervalSince($0.start) <= 18 * 3600
        }
    }

    private func duration(_ stages: [StageInterval]) -> Double {
        stages.reduce(0) {
            $1.stage == .awake || $1.stage == .unknown ? $0 : $0 + $1.end.timeIntervalSince($1.start)
        } / 60
    }

    private func clipped(_ window: SleepWindow) -> [StageInterval] {
        var result = [StageInterval](), cursor = window.start
        for segment in window.stages.sorted(by: { $0.start < $1.start }) {
            guard segment.start.isTimelineDate, segment.end.isTimelineDate else { continue }
            let left = max(cursor, segment.start), right = min(segment.end, window.end)
            guard right > left else { continue }
            if left > cursor { result.append(.init(start: cursor, end: left, stage: .unknown)) }
            result.append(.init(start: left, end: right, stage: segment.stage))
            cursor = right
        }
        if window.end > cursor { result.append(.init(start: cursor, end: window.end, stage: .unknown)) }
        return result
    }

    private func infer(_ window: SleepWindow) -> [StageInterval] {
        SleepStages.infer(window, series: series)
    }
}
