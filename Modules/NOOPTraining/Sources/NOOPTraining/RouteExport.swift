import Foundation

/// Older imports have no pause clock. For those only the workout bounds are known.
struct RouteTimeline {
    private let periods: [DateInterval]
    private let gapLimit: TimeInterval

    init(_ record: TrainingRecord) throws {
        guard record.start.timeIntervalSince1970.isFinite, record.end.timeIntervalSince1970.isFinite,
            record.start <= record.end else { throw TrainingRouteExport.Failure.invalid }
        periods = record.workingPeriods.isEmpty
            ? [DateInterval(start: record.start, end: record.end)] : record.workingPeriods
        var end = record.start
        for period in periods {
            guard period.start.timeIntervalSince1970.isFinite, period.end.timeIntervalSince1970.isFinite,
                period.start >= end, period.end >= period.start, period.end <= record.end else {
                throw TrainingRouteExport.Failure.invalid
            }
            end = period.end
        }
        gapLimit = try Self.samplingInterval(record)
    }

    /// A legacy track can have a regular sampling cadence slower than the recorder's
    /// two-minute cutoff. Require two matching intervals at the fastest observed cadence.
    /// Allow one second for timestamp quantization in FIT. A lone gap is never evidence.
    private static func samplingInterval(_ record: TrainingRecord) throws -> TimeInterval {
        guard record.recordedByNOOP != true, record.workingPeriods.isEmpty else { return 120 }
        var shortest = Double.infinity, second = Double.infinity
        for i in record.route.indices.dropFirst() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            let previous = record.route[i - 1], point = record.route[i]
            guard previous.segment == point.segment, previous.date >= record.start,
                point.date <= record.end else { continue }
            let interval = point.date.timeIntervalSince(previous.date)
            guard interval > 120 else { return 120 }
            if interval < shortest {
                second = shortest
                shortest = interval
            } else {
                second = min(second, interval)
            }
        }
        return second.isFinite && second - shortest <= 1 ? shortest + 1 : 120
    }

    /// Locate a sample before rounding its timestamp. Pulse samples need not arrive in order.
    func period(at date: Date) -> Int? {
        guard date.timeIntervalSince1970.isFinite else { return nil }
        var lo = 0, hi = periods.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if periods[mid].end < date { lo = mid + 1 } else { hi = mid }
        }
        return lo < periods.count && periods[lo].contains(date) ? lo : nil
    }

    /// Match the recorder's lost-fix threshold and fastest outdoor mode for imported tracks.
    func connectedMeters(_ from: TrainingPoint, _ to: TrainingPoint) -> Double? {
        let seconds = to.date.timeIntervalSince(from.date)
        guard from.segment == to.segment, seconds > 0, seconds <= gapLimit else { return nil }
        let meters = TrainingTrack.distance(from, to)
        return meters <= 40 * seconds ? meters : nil
    }
}

private struct ExportLocation {
    let point: TrainingPoint
    let startsSegment: Bool
    let meters: Double
    let bpm: UInt8?
}

public enum TrainingRouteExport {
    public enum Format: String, CaseIterable, Sendable { case gpx, fit }
    public enum Failure: Error, LocalizedError {
        case missing, invalid, tooLarge, fitRange
        public var errorDescription: String? {
            switch self {
            case .missing: "A route needs at least two consecutive locations."
            case .invalid: "Locations or timestamps are invalid. The route couldn’t be exported."
            case .tooLarge: "This route exceeds the export limit."
            case .fitRange: "This route falls outside the FIT time or distance range. Try GPX."
            }
        }
    }

    private struct Match: Hashable {
        let period: Int
        let second: Int64
    }

    /// Check the full track before offering it in workout detail or Shortcuts. Do not read pulse values
    /// or build a file here. The selected format is validated again after confirmation.
    public static func hasRoute(in record: TrainingRecord) async throws -> Bool {
        do {
            let timeline = try checkedTimeline(record)
            _ = try scan(record, timeline: timeline, pulse: [:]) { _ in }
            return true
        } catch is Failure {
            return false
        }
    }

    private static func checkedTimeline(_ record: TrainingRecord) throws -> RouteTimeline {
        try Task.checkCancellation()
        guard record.route.count <= 100_000, record.heartRate.count <= 300_000,
            record.workingPeriods.count <= 100_000 else { throw Failure.tooLarge }
        guard !record.route.isEmpty else { throw Failure.missing }
        return try RouteTimeline(record)
    }

    /// Explicit user export only. Omit the workout title, private notes and all unrelated health data.
    public static func data(for record: TrainingRecord, format: Format) throws -> Data {
        let timeline = try checkedTimeline(record)
        var pulse: [Match: UInt8] = [:]
        for (i, sample) in record.heartRate.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            if (30...240).contains(sample.bpm), let period = timeline.period(at: sample.date),
                let second = Int64(exactly: sample.date.timeIntervalSince1970.rounded(.down)) {
                pulse[Match(period: period, second: second)] = UInt8(sample.bpm)
            }
        }
        var route: [ExportLocation] = []
        route.reserveCapacity(record.route.count)
        let active = try scan(record, timeline: timeline, pulse: pulse) { route.append($0) }
        switch format {
        case .gpx: return try xml(route, sport: record.sport)
        case .fit:
            var writer = FITWriter()
            return try writer.activity(route, sportName: record.sport, active: active)
        }
    }

    private static func scan(
        _ record: TrainingRecord, timeline: RouteTimeline, pulse: [Match: UInt8], visit: (ExportLocation) -> Void
    ) throws -> TimeInterval {
        var previous: TrainingPoint?
        var previousPeriod: Int?
        var distance = 0.0
        var active = 0.0
        for (i, point) in record.route.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard point.date.timeIntervalSince1970.isFinite, (-90...90).contains(point.latitude),
                (-180...180).contains(point.longitude), point.accuracy.isFinite, point.accuracy >= 0,
                point.altitude?.isFinite != false
            else { throw Failure.invalid }
            guard let period = timeline.period(at: point.date) else {
                previousPeriod = nil
                continue
            }
            var starts = true
            if let previous {
                guard previous.date < point.date, previous.segment <= point.segment else { throw Failure.invalid }
                if previousPeriod == period, let meters = timeline.connectedMeters(previous, point) {
                    active += point.date.timeIntervalSince(previous.date)
                    distance += meters
                    starts = false
                }
            }
            guard let second = Int64(exactly: point.date.timeIntervalSince1970.rounded(.down)) else { throw Failure.invalid }
            visit(ExportLocation(point: point, startsSegment: starts, meters: distance,
                                 bpm: pulse[Match(period: period, second: second)]))
            previous = point
            previousPeriod = period
        }
        guard active > 0 else { throw Failure.missing }
        return active
    }

    private static func xml(_ route: [ExportLocation], sport: String) throws -> Data {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let title = sport.unicodeScalars.filter { $0.value >= 32 && $0.value != 0xFFFE && $0.value != 0xFFFF }
        let escaped = String(title.prefix(80)).replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        var data = Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <gpx version="1.1" creator="NOOP" xmlns="http://www.topografix.com/GPX/1/1" xmlns:gpxtpx="http://www.garmin.com/xmlschemas/TrackPointExtension/v1">
            <trk><type>\(escaped)</type>
            """.utf8)
        for (i, location) in route.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            let fix = location.point
            if location.startsSegment {
                if i > 0 { data.append(contentsOf: "</trkseg>".utf8) }
                data.append(contentsOf: "<trkseg>".utf8)
            }
            guard let second = Int64(exactly: fix.date.timeIntervalSince1970.rounded(.down)),
                (-62_135_596_800...253_402_300_799).contains(second)
            else { throw Failure.invalid }
            var row = "<trkpt lat=\"\(decimal(fix.latitude))\" lon=\"\(decimal(fix.longitude))\">"
            if let altitude = fix.altitude { row += "<ele>\(decimal(altitude))</ele>" }
            row += "<time>\(iso.string(from: fix.date))</time>"
            if let hr = location.bpm {
                row +=
                    "<extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>\(hr)</gpxtpx:hr></gpxtpx:TrackPointExtension></extensions>"
            }
            data.append(contentsOf: (row + "</trkpt>\n").utf8)
        }
        data.append(contentsOf: "</trkseg></trk></gpx>".utf8)
        return data
    }

    private static func decimal(_ value: Double) -> String {
        // GPX decimal excludes exponent notation.
        let text = String(value)
        return text.contains("e") ? String(format: "%.10f", locale: Locale(identifier: "en_US_POSIX"), value) : text
    }
}

/// Standard little-endian FIT activity records. No developer fields or sensor identifiers.
struct FITWriter {
    var bytes = Data()
    typealias Failure = TrainingRouteExport.Failure

    enum Wire: UInt8 {
        case code = 0
        case u8 = 2
        case u16 = 0x84
        case i32 = 0x85
        case u32 = 0x86
        var size: UInt8 {
            switch self {
            case .code, .u8: 1
            case .u16: 2
            case .i32, .u32: 4
            }
        }
    }

    mutating func declare(_ local: UInt8, _ number: UInt16, _ schema: [(UInt8, Wire)]) {
        bytes.append(contentsOf: [0x40 | local, 0, 0])
        bytes.put(number)
        bytes.append(UInt8(schema.count))
        for (id, wire) in schema { bytes.append(contentsOf: [id, wire.size, wire.rawValue]) }
    }

    func scaled(_ value: Double) throws -> UInt32 {
        guard let result = UInt32(exactly: value.rounded()), result != .max else { throw Failure.fitRange }
        return result
    }

    func timestamp(_ date: Date) throws -> UInt32 {
        try scaled(date.timeIntervalSince1970.rounded(.down) - 631_065_600)
    }

    func coordinate(_ degrees: Double) -> Int32 {
        // +180° and −180° are the same meridian. 0x7fffffff is the missing-value marker.
        let signed = (degrees * 2_147_483_648 / 180).rounded()
        return signed >= Double(Int32.max) ? Int32.min : Int32(signed)
    }

    mutating func event(at date: Date, start: Bool) throws {
        bytes.append(1)
        bytes.put(try timestamp(date))
        bytes.append(contentsOf: [0, start ? 0 : 4])
    }

    private func sport(_ name: String) -> UInt8 {
        switch name.lowercased() {
        case "run", "running", "trail running": 1
        case "ride", "cycling", "biking", "mountain biking": 2
        case "swimming", "open water swimming", "open-water swim": 5
        case "walk", "walking": 11
        case "rowing": 15
        case "hike", "hiking": 17
        default: 0
        }
    }

    fileprivate mutating func activity(_ route: [ExportLocation], sportName: String, active: Double) throws -> Data {
        guard let start = route.first?.point.date, let last = route.last else { throw Failure.missing }
        let end = last.point.date
        let first = try timestamp(start)
        let finish = try timestamp(end)
        guard first < finish else { throw Failure.fitRange }
        let timer = try scaled(active * 1000)
        let elapsed = try scaled(end.timeIntervalSince(start) * 1000)
        let total = try scaled(last.meters * 100)
        let kind = sport(sportName)
        bytes.reserveCapacity(512 + 21 * route.count)
        begin(first: first)
        declare(2, 20, [(253, .u32), (0, .i32), (1, .i32), (2, .u16), (3, .u8), (5, .u32), (31, .u8)])
        for (i, location) in route.enumerated() {
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            let fix = location.point
            if location.startsSegment {
                if i > 0 { try event(at: route[i - 1].point.date, start: false) }
                try event(at: fix.date, start: true)
            }
            let time = try timestamp(fix.date)
            bytes.append(2)
            bytes.put(time)
            bytes.put(coordinate(fix.latitude))
            bytes.put(coordinate(fix.longitude))
            bytes.put(fix.altitude.flatMap { UInt16(exactly: (($0 + 500) * 5).rounded()) } ?? UInt16.max)
            bytes.append(location.bpm ?? 255)
            bytes.put(try scaled(location.meters * 100))
            bytes.append(fix.accuracy > 0 ? UInt8(exactly: fix.accuracy.rounded()) ?? 255 : 255)
        }
        try event(at: end, start: false)
        return finishActivity(first: first, finish: finish, elapsed: elapsed, timer: timer, total: total, kind: kind)
    }

    mutating func begin(first: UInt32) {
        declare(0, 0, [(0, .code), (1, .u16), (4, .u32)])
        bytes.append(contentsOf: [0, 4])
        bytes.put(UInt16(255))
        bytes.put(first)
        declare(1, 21, [(253, .u32), (0, .code), (1, .code)])
    }

    mutating func finishActivity(
        first: UInt32, finish: UInt32, elapsed: UInt32, timer: UInt32, total: UInt32, kind: UInt8, subSport: UInt8? = nil
    ) -> Data {
        let base: [(UInt8, Wire)] = [
            (254, .u16), (253, .u32), (0, .code), (1, .code), (2, .u32), (7, .u32), (8, .u32), (9, .u32),
        ]
        for local in [UInt8(3), UInt8(4)] {
            let lap = local == 3
            var fields = base + (lap ? [(25, .code)] : [(5, .code), (25, .u16), (26, .u16)])
            if subSport != nil { fields.append((lap ? 39 : 6, .code)) }
            declare(local, lap ? 19 : 18, fields)
            bytes.append(local)
            bytes.put(UInt16(0))
            bytes.put(finish)
            bytes.append(contentsOf: [lap ? 9 : 8, 1])
            for value in [first, elapsed, timer, total] { bytes.put(value) }
            bytes.append(kind)
            if !lap {
                bytes.put(UInt16(0))
                bytes.put(UInt16(1))
            }
            if let subSport { bytes.append(subSport) }
        }
        declare(5, 34, [(253, .u32), (0, .u32), (1, .u16), (2, .code), (3, .code), (4, .code)])
        bytes.append(5)
        bytes.put(finish)
        bytes.put(timer)
        bytes.put(UInt16(1))
        bytes.append(contentsOf: [0, 26, 1])
        var file = Data([14, 0x20])
        file.put(UInt16(2100))
        file.put(UInt32(bytes.count))
        file.append(contentsOf: ".FIT".utf8)
        file.put(Self.crc(file))
        file.append(bytes)
        file.put(Self.crc(file))
        return file
    }

    private static let table = (0...255).map { index -> UInt16 in
        var crc = UInt16(index)
        for _ in 0..<8 { crc = (crc >> 1) ^ ((crc & 1) == 0 ? 0 : 0xa001) }
        return crc
    }

    private static func crc(_ data: Data) -> UInt16 {
        data.reduce(UInt16(0)) { ($0 >> 8) ^ table[Int(($0 ^ UInt16($1)) & 255)] }
    }
}

extension Data {
    mutating func put<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}
