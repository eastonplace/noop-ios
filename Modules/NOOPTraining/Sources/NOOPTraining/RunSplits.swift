import Foundation

extension TrainingRecord {
    /// Session names are editable. Only use the underlying sport to decide what to show.
    var isOutdoorRun: Bool {
        guard !isLift, sport.utf8.prefix(65).count <= 64 else { return false }
        if sport == "Running" { return true }
        switch sport.lowercased().filter({ !$0.isWhitespace && $0 != "-" && $0 != "_" }) {
        case "run", "running", "outdoorrun", "outdoorrunning", "trailrun", "trailrunning": return true
        default: return false
        }
    }
}

/// Split times use the same spherical distances as the recorder. Interpolate only
/// inside an accepted pair, subtracting pauses from the clock, never from distance.
struct RunSplit: Sendable, Equatable {
    let meters: Double
    let seconds: Double
    var speed: Double { meters / seconds }
    /// Average speed for each 1/16 of a distance unit. Use the same
    /// interpolated active clock as the split, including the measured tail.
    private(set) var profile: [Double] = []

    static func measure(_ record: TrainingRecord, units: Units) async -> [RunSplit] {
        let unit = units.unitMeters
        guard record.isOutdoorRun, record.meters > unit, record.meters <= 1_000_000,
              (2...100_000).contains(record.route.count), let periods = record.heartPeriods else { return [] }
        var pieces: [RunSplit] = []
        var period = 0
        var priorTime = 0.0
        var previous: TrainingPoint?
        var distance = 0.0
        var splitAt = 0.0
        var splitTime = 0.0
        var samples: [Double] = []
        var sampleTime = 0.0
        var sampleAt = 0.0
        let step = unit / 16
        var lastTime = 0.0
        for (i, point) in record.route.enumerated() {
            if i.isMultiple(of: 1024), Task.isCancelled { return [] }
            guard point.date.timeIntervalSinceReferenceDate.isFinite,
                  (-90...90).contains(point.latitude), (-180...180).contains(point.longitude),
                  (0...50).contains(point.accuracy) else { return [] }
            while period < periods.count && point.date > periods[period].end {
                priorTime += periods[period].duration
                period += 1
                previous = nil
            }
            guard period < periods.count, periods[period].contains(point.date) else { return [] }
            let time = priorTime + point.date.timeIntervalSince(periods[period].start)
            guard time >= lastTime, time - lastTime <= 120 else { return [] }
            if let previous {
                let duration = time - lastTime
                let leg = TrainingTrack.distance(previous, point)
                // A gap inside an active period would put its lost distance in the next split.
                guard point.segment == previous.segment, duration > 0, leg <= duration * 12 else { return [] }
                while leg > 0, distance + leg >= sampleAt + step {
                    let boundary = lastTime + duration * ((sampleAt + step - distance) / leg)
                    guard boundary > sampleTime, samples.count < 16_000 else { return [] }
                    samples.append(step / (boundary - sampleTime))
                    sampleAt += step
                    sampleTime = boundary
                }
                while leg > 0, distance + leg >= splitAt + unit {
                    let boundary = lastTime + duration * ((splitAt + unit - distance) / leg)
                    guard boundary > splitTime, pieces.count < 1000 else { return [] }
                    pieces.append(RunSplit(meters: unit, seconds: boundary - splitTime))
                    splitAt += unit
                    splitTime = boundary
                }
                distance += leg
            }
            previous = point
            lastTime = time
        }
        guard !pieces.isEmpty, record.seconds - lastTime <= 120,
              abs(distance - record.meters) <= max(1, record.meters * 0.001) else { return [] }

        // Fold a few spare meters into the last full split rather than displaying a 0.00 mi row.
        let tail = distance - splitAt
        if tail >= 10, record.seconds > splitTime {
            pieces.append(RunSplit(meters: tail, seconds: record.seconds - splitTime))
        } else if let last = pieces.popLast() {
            pieces.append(RunSplit(meters: last.meters + max(0, tail), seconds: last.seconds + max(0, record.seconds - splitTime)))
        }
        guard pieces.count > 1 else { return [] }
        if distance - sampleAt >= 10, record.seconds > sampleTime {
            samples.append((distance - sampleAt) / (record.seconds - sampleTime))
        }
        for i in pieces.indices {
            let lo = min(i * 16, samples.count)
            let hi = min(lo + 16, samples.count)
            pieces[i].profile = Array(samples[lo..<hi])
        }
        return pieces
    }
}
