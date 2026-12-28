import Foundation

/// Encodes an already authorized local run in memory. No notes, device ID, title or derived health scores.
/// https://developers.strava.com/docs/uploads/ • https://developer.garmin.com/fit/file-types/activity
public enum StravaRun {
    public enum Failure: LocalizedError, Equatable {
        case invalidRun, missingSamples
        public var errorDescription: String? {
            switch self {
            case .invalidRun: "This run doesn’t have a valid recorded duration or distance."
            case .missingSamples: "This run has no distance or shared measurements to send to Strava."
            }
        }
    }

    public static func isEligible(_ record: TrainingRecord) -> Bool {
        guard record.recordedByNOOP == true, !record.isLift, record.reviewedLegacyWorkout != true,
            record.sport == "Running" || record.sport == "Treadmill run",
            record.start.timeIntervalSince1970.isFinite, record.end.timeIntervalSince1970.isFinite,
            record.seconds >= 1, record.seconds <= record.end.timeIntervalSince(record.start) + 0.001,
            record.meters.isFinite, record.meters >= 0
        else { return false }
        return true
    }

    public static func data(
        for record: TrainingRecord, includeRoute: Bool = false, includeHeartRate: Bool = false
    ) throws -> Data {
        try Task.checkCancellation()
        guard isEligible(record) else { throw Failure.invalidRun }
        let outdoor = record.sport == "Running"
        let route = outdoor && includeRoute ? record.route : []
        let pulse = includeHeartRate ? record.heartRate : []
        guard route.count <= 100_000, pulse.count <= 300_000, record.workingPeriods.count <= 100_000 else {
            throw TrainingRouteExport.Failure.tooLarge
        }
        let periods = try activePeriods(record)
        var fit = FITWriter()
        let first = try fit.timestamp(record.start)
        let last = try fit.timestamp(record.end)
        let elapsed = try fit.scaled(record.end.timeIntervalSince(record.start) * 1000)
        let timer = try fit.scaled(record.seconds * 1000)
        guard first >= 0x10000000, first < last, timer <= elapsed else { throw Failure.invalidRun }
        let total = try fit.scaled(record.meters * 100)

        // FIT resolves timestamps to seconds. Coalesce coincident measurements without
        // borrowing a heart rate or position from another second, including across pauses.
        var points: [UInt32: Sample] = [:]
        if total > 0 {
            points[first] = Sample(distance: 0)
            points[last] = Sample(distance: total)
        }
        var index = 0
        var previous: TrainingPoint?
        var distance = 0.0
        for (i, fix) in route.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard fix.date.timeIntervalSince1970.isFinite, fix.date >= record.start, fix.date <= record.end else { continue }
            if fix.date > periods[index].end {
                while index + 1 < periods.count && fix.date > periods[index].end { index += 1 }
                previous = nil
            }
            guard periods[index].contains(fix.date), (-90...90).contains(fix.latitude),
                (-180...180).contains(fix.longitude), (0...50).contains(fix.accuracy)
            else { previous = nil; continue }
            let time = try fit.timestamp(fix.date)
            if let previous, previous.segment == fix.segment {
                let delta = fix.date.timeIntervalSince(previous.date)
                let meters = TrainingTrack.distance(previous, fix)
                if (1...120).contains(delta), meters <= 12 * delta { distance += meters }
            }
            points[time, default: Sample()].fix = fix
            if time != last, total > 0, distance <= record.meters {
                points[time]?.distance = try fit.scaled(distance * 100)
            }
            previous = fix
        }
        index = 0
        for (i, sample) in pulse.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard (30...240).contains(sample.bpm), sample.date.timeIntervalSince1970.isFinite,
                sample.date >= record.start, sample.date <= record.end else { continue }
            while index + 1 < periods.count && sample.date > periods[index].end { index += 1 }
            if periods[index].contains(sample.date) {
                let time = try fit.timestamp(sample.date)
                points[time, default: Sample()].bpm = UInt8(sample.bpm)
            }
        }
        guard points.count >= 2 else { throw Failure.missingSamples }

        // Omit disabled fields from the definition itself. For intermittent signals
        // FIT's invalid values preserve gaps without inventing zeroes.
        fit.bytes.reserveCapacity(512 + 20 * points.count)
        fit.begin(first: first)
        var fields: [(UInt8, FITWriter.Wire)] = [(253, .u32)]
        if total > 0 { fields.append((5, .u32)) }
        if !route.isEmpty { fields += [(0, .i32), (1, .i32), (2, .u16)] }
        if !pulse.isEmpty { fields.append((3, .u8)) }
        fit.declare(2, 20, fields)
        var times = points.keys.sorted().makeIterator()
        var next = times.next()
        for period in periods {
            try fit.event(at: period.start, start: true)
            let stop = try fit.timestamp(period.end)
            while let time = next, time <= stop, let sample = points[time] {
                if time.isMultiple(of: 1024) { try Task.checkCancellation() }
                fit.bytes.append(2)
                fit.bytes.put(time)
                if total > 0 { fit.bytes.put(sample.distance ?? UInt32.max) }
                if !route.isEmpty {
                    fit.bytes.put(sample.fix.map { fit.coordinate($0.latitude) } ?? Int32.max)
                    fit.bytes.put(sample.fix.map { fit.coordinate($0.longitude) } ?? Int32.max)
                    fit.bytes.put(sample.altitude ?? UInt16.max)
                }
                if !pulse.isEmpty { fit.bytes.append(sample.bpm ?? UInt8.max) }
                next = times.next()
            }
            try fit.event(at: period.end, start: false)
        }
        try Task.checkCancellation()
        return fit.finishActivity(
            first: first, finish: last, elapsed: elapsed, timer: timer,
            total: total > 0 ? total : .max, kind: 1, subSport: outdoor ? 0 : 1)
    }

    /// GPS and pulse segments also break at sensor dropouts. Only the session clock can declare a pause.
    private static func activePeriods(_ record: TrainingRecord) throws -> [DateInterval] {
        let periods = record.workingPeriods.isEmpty
            ? [DateInterval(start: record.start, end: record.end)] : record.workingPeriods
        var end = record.start
        var duration = 0.0
        for period in periods {
            guard period.start >= end, period.end <= record.end, period.duration >= 0 else { throw Failure.invalidRun }
            duration += period.duration
            end = period.end
        }
        guard periods.first?.start == record.start, end == record.end,
            abs(duration - record.seconds) <= 0.001 else { throw Failure.invalidRun }
        return periods
    }

    private struct Sample {
        var distance: UInt32?
        var fix: TrainingPoint?
        var bpm: UInt8?
        var altitude: UInt16? {
            guard let fix, let accuracy = fix.verticalAccuracy, accuracy.isFinite, accuracy >= 0,
                  let meters = fix.altitude else { return nil }
            return UInt16(exactly: ((meters + 500) * 5).rounded())
        }
    }
}
