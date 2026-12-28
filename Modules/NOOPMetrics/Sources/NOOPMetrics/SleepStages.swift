import Foundation

/// The V2 model uses a four-state hidden Markov chain. Its constants and
/// feature definitions follow the two reference engines pinned in Verification.
/// Gaps restart the chain. Relative stage estimates require actual signal variation.
enum SleepStages {
    private typealias Stage = StageInterval.Stage
    private typealias Weights = SIMD4<Double>
    private static let labels: [Stage] = [.deep, .rem, .light, .awake]
    private static let prior = Weights(log(0.18), log(0.22), log(0.50), log(0.10))
    private static let transitions = [
        Weights(0.86, 0.007, 0.126, 0.007), Weights(0.005, 0.88, 0.10, 0.015),
        Weights(0.06, 0.06, 0.85, 0.03), Weights(0.01, 0.02, 0.27, 0.70)
    ].map { row in Weights(log(row[0]), log(row[1]), log(row[2]), log(row[3])) }

    private struct Moments {
        var sum = 0.0, squared = 0.0, count = 0
        mutating func add(_ x: Double) { sum += x; squared += x * x; count += 1 }
        var mean: Double { count > 0 ? sum / Double(count) : 0 }
        var deviation: Double { max(0, squared / Double(max(1, count)) - mean * mean).squareRoot() }
        func z(_ value: Double?) -> Double {
            guard let value, deviation > 1e-9 else { return 0 }
            return (value - mean) / deviation
        }
    }

    private struct Bin {
        var hr = Moments()
        var movements = [Double]()
        var active = 0.0
        var variability = 0.0, flatness = 0.0
        var breathing: Double?
        var validBeats = 0
        var observed: Bool { hr.count >= 5 && (movements.count >= 2 || validBeats >= 10) }
    }

    static func infer(_ night: SleepWindow, series: Series) -> [StageInterval] {
        let start = Int(night.start.timeIntervalSince1970.rounded(.up))
        let end = Int(night.end.timeIntervalSince1970.rounded(.up))
        let duration = end - start
        guard duration > 0 && duration <= 18 * 3600 else { return [] }
        var bins = Array(repeating: Bin(), count: (duration + 29) / 30)
        for p in series.pulses where p.second >= start && p.second < end {
            bins[(p.second - start) / 30].hr.add(p.bpm)
        }
        var motion: [Double] = []
        for sample in series.ordered where sample.at >= night.start && sample.at < night.end {
            guard let value = sample.motion.valid(0...1) else { continue }
            let second = Int(sample.at.timeIntervalSince1970) - start
            guard second >= 0 && second % 30 != 0 else { continue }
            bins[second / 30].movements.append(value)
            motion.append(value)
        }
        let floor = motion.percentile(0.5) ?? 0
        let rr = BeatGrid(series.beats, start: start, end: end, bins: &bins)
        var spectrum = RespiratorySpectrum()
        var bpm = Moments(), variation = Moments(), movement = Moments(), respiration = Moments()
        var flatness = [Double]()
        func spread(_ index: Int, before: Int, after: Int) -> Double {
            var moments = Moments()
            for j in max(0, index - before)...min(bins.count - 1, index + after) {
                let h = bins[j].hr
                moments.sum += h.sum
                moments.squared += h.squared
                moments.count += h.count
            }
            return moments.deviation
        }
        for i in bins.indices where bins[i].observed {
            var bin = bins[i]
            bin.variability = spread(i, before: 5, after: 5)
            bin.flatness = spread(i, before: 11, after: 12)
            if !bin.movements.isEmpty {
                bin.active = Double(bin.movements.reduce(0) { $0 + ($1 > 38 * floor ? 1 : 0) }) / Double(bin.movements.count)
            }
            let seconds = max(0, i * 30 - 90)..<min(duration, i * 30 + 120)
            if bin.validBeats >= 10 {
                bin.breathing = rr.concentration(seconds, using: &spectrum)
                if let value = bin.breathing { respiration.add(value) }
            }
            bpm.add(bin.hr.mean)
            variation.add(bin.variability)
            movement.add(bin.active)
            flatness.append(bin.flatness)
            bins[i] = bin
        }
        flatness.sort()
        func rank(_ value: Double) -> Double {
            var lo = 0, hi = flatness.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if flatness[mid] > value { hi = mid } else { lo = mid + 1 }
            }
            return Double(lo) / Double(flatness.count)
        }

        var result = Array(repeating: Stage.unknown, count: bins.count)
        var emissions = [Weights]()
        for i in 0...bins.count {
            guard i < bins.count, bins[i].observed else {
                if !emissions.isEmpty {
                    decode(emissions, result: &result, end: i)
                    emissions.removeAll(keepingCapacity: true)
                }
                continue
            }
            let bin = bins[i]
            if bpm.deviation < 0.5 || bpm.count < 20 {
                let isMoving = bin.movements.average.map { $0 > 0.18 } ?? false
                result[i] = isMoving ? .awake : .asleep
                continue
            }
            let v = variation.z(bin.variability), m = movement.z(bin.active)
            let h = bpm.z(bin.hr.mean), b = respiration.z(bin.breathing)
            let time = min(1, Double(i * 30 + 15) / Double(duration))
            let burst = (bin.movements.max() ?? 0) > floor * 55
            let arousal = 0.8 * v + 0.4 * h
            let cardiac = burst || bin.active > 0 ? arousal : min(0, arousal)
            let penalty = 5 * max(0, rank(bin.flatness) - 0.25)
            let deep = 1.2 * max(0, 1 - time / 0.55) - penalty - 1.1 * v - 0.5 * m + 0.6 * b
            let rem = time - (time < 0.12 ? 3 : 0) + 0.6 * v - 0.6 * m + 0.4 * h - 0.6 * b
            emissions.append(prior + Weights(deep, rem, 0, m + cardiac + (burst ? 2 : 0)))
        }
        var intervals = [StageInterval]()
        for (i, label) in result.enumerated() {
            let left = i == 0 ? night.start : Date(timeIntervalSince1970: Double(start + 30 * i))
            let right = min(Date(timeIntervalSince1970: Double(start + 30 * (i + 1))), night.end)
            if let last = intervals.last, last.stage == label {
                intervals[intervals.count - 1] = .init(start: last.start, end: right, stage: label)
            } else {
                intervals.append(.init(start: left, end: right, stage: label))
            }
        }
        return intervals
    }

    /// The V2 stage feature sorts simultaneous beats by interval length.
    /// At an exact second it uses the shortest interval and to its right
    /// it interpolates from the longest. RMSSD still uses wire order.
    private struct BeatGrid {
        private let values, jumps: [Double]
        private let observed: [Bool]

        init(_ beats: [Beat], start: Int, end: Int, bins: inout [Bin]) {
            var incoming = Array(repeating: 0.0, count: end - start)
            var outgoing = incoming
            for beat in beats where beat.second >= start && beat.second < end && (300...2000).contains(beat.milliseconds) {
                let t = beat.second - start
                if incoming[t] == 0 {
                    bins[t / 30].validBeats += 1
                    incoming[t] = beat.milliseconds
                }
                incoming[t] = min(incoming[t], beat.milliseconds)
                outgoing[t] = max(outgoing[t], beat.milliseconds)
            }
            observed = incoming.map { $0 > 0 }
            var last = -1
            for t in incoming.indices where observed[t] {
                if last >= 0, (2...3).contains(t - last) {
                    let slope = (incoming[t] - outgoing[last]) / Double(t - last)
                    for k in (last + 1)..<t {
                        incoming[k] = outgoing[last] + slope * Double(k - last)
                        outgoing[k] = incoming[k]
                    }
                }
                last = t
            }
            values = incoming
            jumps = zip(outgoing, incoming).map(-)
        }

        func concentration(_ window: Range<Int>, using spectrum: inout RespiratorySpectrum) -> Double? {
            // Anchor each transform to observed beats. A sub-60 bpm rhythm
            // often has no beat at one of the requested endpoints.
            guard let first = observed[window].firstIndex(of: true),
                  let last = observed[window].lastIndex(of: true),
                  first - window.lowerBound <= 2, window.upperBound - last <= 3 else { return nil }
            let section = values[first...last]
            guard !section.contains(0) else { return nil }
            let delta = jumps[first...last]
            return spectrum.concentration(section, jumps: delta.contains(where: { $0 > 0 }) ? delta : nil)
        }
    }

    private static func decode(_ emissions: [Weights], result: inout [Stage], end: Int) {
        var weights = emissions[0]
        var back = Array(repeating: SIMD4<UInt8>.zero, count: emissions.count)
        for i in 1..<emissions.count {
            var best = transitions[0] + weights[0]
            for j in 1...3 {
                let candidate = transitions[j] + weights[j]
                for lane in 0...3 where candidate[lane] > best[lane] {
                    best[lane] = candidate[lane]
                    back[i][lane] = UInt8(j)
                }
            }
            weights = best + emissions[i]
        }
        var lane = 0
        for j in 1...3 where weights[j] > weights[lane] { lane = j }
        for index in emissions.indices.reversed() {
            result[end - emissions.count + index] = labels[lane]
            lane = Int(back[index][lane])
        }
    }
}
