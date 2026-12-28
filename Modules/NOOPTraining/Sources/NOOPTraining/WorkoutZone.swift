import Foundation
import NOOPMetrics

extension TrainingRecord {
    /// Only complete, plausible arrays of observed seconds belong in a
    /// measured breakdown. Exported percentages are presented separately.
    public var measuredZoneTimes: [Double]? {
        guard importedZones == nil, seconds.isFinite, end.timeIntervalSince(start).isFinite, zoneTimes.count == 6,
              zoneTimes.allSatisfy({ (0...31_536_000).contains($0) }) else { return nil }
        let covered = zoneTimes.reduce(0, +)
        guard covered > 0, covered <= seconds + 0.001, covered <= end.timeIntervalSince(start) + 0.001 else { return nil }
        return zoneTimes
    }

    /// A duration shorter than the wall clock without recorded pause bounds
    /// cannot identify which seconds were active.
    public var heartPeriods: [DateInterval]? {
        guard start < end, end.timeIntervalSince(start) <= 604_800, seconds > 0, seconds <= 604_800,
              workingPeriods.count <= 100_000 else { return nil }
        let periods = workingPeriods.isEmpty ? [DateInterval(start: start, end: end)] : workingPeriods
        var boundary = start
        var duration = 0.0
        for period in periods {
            guard period.start >= boundary, period.end <= end, period.duration >= 0 else { return nil }
            duration += period.duration
            boundary = period.end
        }
        guard abs(duration - seconds) <= 0.001 else { return nil }
        return periods
    }
}

/// A read-only supplement to an existing workout. Never persisted or sent
/// to an exporter. Only adjacent source seconds within one active period
/// contribute time. The saved, reduced chart is never an input.
public struct WorkoutHeartDetails: Sendable {
    public let recovery: PulseRecovery?
    public private(set) var heartRate: [TrainingPulse] = []
    public private(set) var averageBPM: Int?
    public private(set) var maxBPM: Int?
    public private(set) var maximumBPM: Int?
    public private(set) var zoneTimes: [Double]?
    public private(set) var estimated = false

    public init(record: TrainingRecord, samples: [MetricSample], currentMaximum: Int, recovery: PulseRecovery?) throws {
        self.recovery = recovery
        guard let periods = record.heartPeriods else { return }
        let maximum = record.zoneMaximumBPM ?? currentMaximum
        let canClassify = (80...245).contains(maximum) && record.importedZones == nil
            && record.zoneTimes.count == 6 && record.zoneTimes.allSatisfy { $0 == 0 }
        var times = Array(repeating: 0.0, count: 6)
        var period = 0, segment = 0, seen = 0, sum = 0, highest = 0
        var previous: TrainingPulse?
        var latest: TrainingPulse?
        // Bound chart density separately from statistics. A new segment must
        // never connect to an earlier one, even if a pause was very short.
        let stride = max(1, Int(ceil(record.seconds / 2_000)))
        for (index, sample) in samples.enumerated() {
            if index.isMultiple(of: 2048) { try Task.checkCancellation() }
            while period < periods.count, sample.at >= periods[period].end {
                period += 1
                previous = nil
            }
            guard period < periods.count else { break }
            guard sample.at >= periods[period].start, latest.map({ sample.at > $0.date }) ?? true,
                  let value = sample.heartRate,
                  (30...240).contains(value) else { continue }
            if let previous, sample.at.timeIntervalSince(previous.date) == 1 {
                if canClassify { times[TrainingHeart.zone(previous.bpm, maxHR: maximum)] += 1 }
            } else {
                segment += 1
            }
            let bpm = Int(value.rounded())
            let pulse = TrainingPulse(date: sample.at, bpm: bpm, segment: segment)
            seen += 1
            sum += bpm
            highest = max(highest, bpm)
            if (seen - 1).isMultiple(of: stride) { heartRate.append(pulse) }
            previous = pulse
            latest = pulse
        }
        if let latest, heartRate.last?.date != latest.date { heartRate.append(latest) }
        if seen > 0 {
            averageBPM = Int((Double(sum) / Double(seen)).rounded())
            maxBPM = highest
        }
        if times.contains(where: { $0 > 0 }) {
            zoneTimes = times
            maximumBPM = maximum
            estimated = record.zoneMaximumBPM == nil
        }
    }
}

extension TrainingModel {
    /// Only a pulse the active recorder accepted. Use its frozen maximum and
    /// the same boundaries as the workout chart, even after a profile edit.
    public func recordedZone(at date: Date) -> (workout: UUID, segment: Date, zone: Int)? {
        guard isReady, isActive, !busy, !restoring, let session = measuredSession,
              !session.ending, !session.isManual, session.interruptedReview != true,
              let start = session.currentStart, date >= start,
              (session.restUntil ?? .distantPast) <= date,
              let pulse = session.heart.previous, pulse.date == date,
              (80...245).contains(session.maxHR) else { return nil }
        return (session.id, start, TrainingHeart.zone(pulse.bpm, maxHR: session.maxHR))
    }
}
