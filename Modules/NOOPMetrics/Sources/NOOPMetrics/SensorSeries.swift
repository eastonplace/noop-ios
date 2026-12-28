import Foundation

extension Double {
    func limited(_ bounds: ClosedRange<Double>) -> Double {
        min(bounds.upperBound, max(bounds.lowerBound, self))
    }
    var hundredths: Double { (self * 100).rounded() / 100 }
}

extension Optional where Wrapped == Double {
    func valid(_ bounds: ClosedRange<Double>) -> Double? {
        guard let x = self, bounds.contains(x) else { return nil }
        return x
    }
}

extension Array where Element == Double {
    var average: Double? { isEmpty ? nil : reduce(0, +) / Double(count) }
    func percentile(_ fraction: Double) -> Double? {
        guard !isEmpty else { return nil }
        let ordered = sorted()
        let position = fraction.limited(0...1) * Double(count - 1)
        let index = Int(position)
        let lower = ordered[index]
        return lower + (ordered[Swift.min(index + 1, count - 1)] - lower) * (position - Double(index))
    }
}

/// Bounded civil and physiological day. All spans are half open. Do not use a
/// constant offset across a daylight-saving boundary, even for the previous night.
struct DayBounds {
    let calendar: Calendar
    let start, next, until, earliest: Date
    let current: Bool

    init(_ inputs: DayInput) {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = inputs.timeZone
        calendar = c
        let valid = inputs.day.isTimelineDate && inputs.asOf.isTimelineDate
        let midnight = c.startOfDay(for: valid ? inputs.day : Date(timeIntervalSince1970: 0))
        start = midnight
        next = c.date(byAdding: .day, value: 1, to: midnight) ?? midnight
        until = valid ? min(next, max(midnight, inputs.asOf)) : midnight
        earliest = midnight.addingTimeInterval(-18 * 3600)
        current = valid && inputs.asOf >= midnight && inputs.asOf < next
    }

    func offset(_ days: Int) -> Date { calendar.date(byAdding: .day, value: days, to: start) ?? start }
    func daysAgo(_ date: Date) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: start).day ?? Int.max
    }
}

extension Date {
    var isTimelineDate: Bool {
        (0...32_503_680_000).contains(timeIntervalSince1970)
    }
}

struct Beat {
    let second: Int
    let milliseconds: Double
    let ordinal: Int?
}

struct Pulse {
    let second: Int
    let bpm: Double
    var date: Date { Date(timeIntervalSince1970: Double(second)) }
}

struct Series {
    let ordered: [MetricSample]
    let pulses: [Pulse]
    let beats: [Beat]
    let lower: Int
    let upper: Int

    init(_ raw: [MetricSample], in bounds: DayBounds) {
        let start = bounds.earliest, end = bounds.until
        var valid = raw.filter { $0.at.isTimelineDate && $0.at >= start && $0.at < end && end > bounds.start }
        func earlier(_ lhs: MetricSample, _ rhs: MetricSample) -> Bool {
            if lhs.at != rhs.at { return lhs.at < rhs.at }
            return (lhs.beatOrdinal ?? -1) < (rhs.beatOrdinal ?? -1)
        }
        if zip(valid.dropFirst(), valid).contains(where: { earlier($0, $1) }) {
            valid.sort(by: earlier)
        }
        ordered = valid
        lower = Int(start.timeIntervalSince1970)
        upper = Int(end.timeIntervalSince1970.rounded(.up))

        var hr: [Pulse] = []
        var rr: [Beat] = []
        hr.reserveCapacity(min(160_000, valid.count))
        rr.reserveCapacity(min(160_000, valid.count))
        for sample in valid {
            let sec = Int(sample.at.timeIntervalSince1970)
            if let value = sample.heartRate.valid(30...240) {
                if let last = hr.last, last.second == sec {
                    if value > last.bpm { hr[hr.count - 1] = Pulse(second: sec, bpm: value) }
                } else {
                    hr.append(Pulse(second: sec, bpm: value))
                }
            }
            // Preserve rejected intervals to keep discontinuities visible to RMSSD.
            if let value = sample.rrMilliseconds {
                if let ordinal = sample.beatOrdinal, let last = rr.last,
                   last.second == sec, last.ordinal == ordinal { continue }
                rr.append(Beat(second: sec, milliseconds: value, ordinal: sample.beatOrdinal))
            }
        }
        pulses = hr
        beats = rr
    }
}

/// Gap-aware RMSSD. A five-beat neighborhood is a fixed-size calculation.
/// Only neighbors of the central beat contribute to its artifact test.
public enum BeatAnalysis {
    public static func rmssd(milliseconds: [Double]) -> Double? {
        let beats = milliseconds.enumerated().map { Beat(second: $0.offset, milliseconds: $0.element, ordinal: nil) }
        return rmssd(beats[...])
    }

    private static func middlePairMean(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
        (max(min(a, b), min(c, d)) + min(max(a, b), max(c, d))) / 2
    }

    static func rmssd(_ beats: ArraySlice<Beat>) -> Double? {
        guard beats.count >= 20 else { return nil }
        var indices: [Int] = []
        indices.reserveCapacity(beats.count)
        for i in beats.indices where (300...2000).contains(beats[i].milliseconds) {
            indices.append(i)
        }
        guard indices.count >= 20 else { return nil }
        var previous: Int?
        var total = 0.0, pairs = 0, kept = 0
        func interval(_ at: Int) -> Double { beats[indices[at]].milliseconds }
        for (position, index) in indices.enumerated() {
            let value = beats[index].milliseconds
            let median: Double
            if position >= 2 && position + 2 < indices.count {
                median = middlePairMean(interval(position - 2), interval(position - 1),
                                        interval(position + 1), interval(position + 2))
            } else {
                let neighbors = (max(0, position-2)...min(indices.count-1, position+2))
                    .compactMap { $0 == position ? nil : interval($0) }
                median = neighbors.percentile(0.5) ?? value
            }
            guard abs(value - median) / median <= 0.20 else { continue }
            if let old = previous, old + 1 == index, beats[index].second - beats[old].second <= 3 {
                let delta = value - beats[old].milliseconds
                total += delta * delta
                pairs += 1
            }
            previous = index
            kept += 1
        }
        guard kept >= 20, pairs > 0 else { return nil }
        return (total / Double(pairs)).squareRoot()
    }

    static func nightly(_ beats: [Beat], from start: Int, until stop: Int) -> Double? {
        // A single advancing cursor avoids the old repeated whole-night scan.
        var cursor = 0
        while cursor < beats.count, beats[cursor].second < start { cursor += 1 }
        var total = 0.0, count = 0
        for t in stride(from: start, to: stop, by: 300) {
            let begin = cursor, limit = min(t + 300, stop)
            while cursor < beats.count, beats[cursor].second < limit { cursor += 1 }
            if let score = rmssd(beats[begin..<cursor]) {
                total += score
                count += 1
            }
        }
        return count == 0 ? nil : total / Double(count)
    }

    static func resting(_ hr: [Pulse], from start: Int, until stop: Int) -> Double? {
        var low: Double?
        var count = 0, sum = 0.0, bin = 0
        func consider() {
            guard count >= 5 else { return }
            low = min(low ?? .infinity, sum / Double(count))
        }
        for sample in hr where sample.second >= start && sample.second < stop {
            let slot = (sample.second - start) / 300
            if bin != slot {
                consider()
                count = 0
                sum = 0
                bin = slot
            }
            sum += sample.bpm
            count += 1
        }
        consider()
        return low?.rounded()
    }
}
