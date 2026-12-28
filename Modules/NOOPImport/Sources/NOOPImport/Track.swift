import Foundation
import NOOPStorage
import NOOPTraining

struct Track {
    var start: Date?
    var end: Date?
    var title: String?
    var sport = "Workout"
    var meters: Double?
    var energy: Double?
    var duration: TimeInterval?
    var averageHR: Int?
    var peakHR: Int?
    var segment = 0
    var points = [TrainingPoint]()
    var beats = [TrainingPulse]()
    private var measuredDistance = 0.0
    private var last: Date?
    private var first: Date?

    mutating func add(at date: Date, lat: Double?, lon: Double?, altitude: Double?, bpm: Int?) throws {
        guard points.count < 100_000, beats.count < 300_000, last.map({ date >= $0 }) ?? true else {
            throw ImportIssue.bounds
        }
        first = first ?? date
        last = date
        if let bpm, (30...240).contains(bpm) {
            beats.append(TrainingPulse(date: date, bpm: bpm, segment: segment))
        }
        guard let lat, let lon else { return }
        guard (-90...90).contains(lat), (-180...180).contains(lon), abs(altitude ?? 0) < 20_000 else {
            throw ImportIssue.malformed
        }
        if let previous = points.last, previous.segment == segment {
            let k = Double.pi / 180
            let a = pow(sin((lat - previous.latitude) * k / 2), 2)
                + cos(previous.latitude * k) * cos(lat * k) * pow(sin((lon - previous.longitude) * k / 2), 2)
            measuredDistance += 12_742_000 * asin(sqrt(min(1, max(0, a))))
        }
        points.append(.init(date: date, latitude: lat, longitude: lon, altitude: altitude, segment: segment, accuracy: 0))
    }

    func stored(_ format: String, now: Date) throws -> StoredWorkout {
        guard let start = start ?? first, let end = end ?? last, start < end, end <= now,
              end.timeIntervalSince(start) <= 7 * 86400, (first ?? start) >= start, (last ?? end) <= end,
              (0...2_000_000).contains(meters ?? measuredDistance) else { throw ImportIssue.malformed }
        let id = workoutID(sport, start)
        var record = TrainingRecord(id: id, title: title ?? sport, sport: sport, start: start, end: end,
                                    seconds: duration, meters: meters ?? measuredDistance, averageBPM: averageHR, maxBPM: peakHR)
        record.route = points
        record.energyKcal = energy
        if !beats.isEmpty {
            record.averageBPM = averageHR ?? (beats.reduce(0) { $0 + $1.bpm } / beats.count)
            record.maxBPM = peakHR ?? beats.map(\.bpm).max()
            let step = (beats.count + 1999) / 2000
            record.heartRate = stride(from: 0, to: beats.count, by: step).map { beats[$0] }
        }
        return StoredWorkout(id: id, start: start, end: end, sport: sport, origin: "import." + format,
                             duration: duration ?? end.timeIntervalSince(start), energyKcal: energy, averageHR: record.averageBPM,
                             maxHR: record.maxBPM, distanceM: record.meters > 0 ? record.meters : nil,
                             payload: try PropertyListEncoder().encode(record))
    }
}

final class TrackXML: NSObject, XMLParserDelegate {
    private struct Point {
        var date: Date?
        var lat, lon, altitude: Double?
        var hr: Int?
    }

    private var track = Track()
    private var rows = [StoredWorkout]()
    private var element = ""
    private var stack = [String]()
    private var point: Point?
    private var error: Error?
    private let kind: String
    private let now: Date
    private var count = 0
    private var active = false

    private init(_ format: String, now: Date) { kind = format; self.now = now }

    static func read(_ bytes: Data, kind: String, now: Date) throws -> Parsed {
        guard !bytes.contains(0), bytes.range(of: Data("<!ENTITY".utf8)) == nil else {
            throw ImportIssue.malformed
        }
        let delegate = TrackXML(kind, now: now)
        let parser = XMLParser(data: bytes)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let complete = parser.parse()
        if let error = delegate.error { throw error }
        guard complete, !delegate.rows.isEmpty else { throw ImportIssue.malformed }
        var output = Parsed(origin: kind.uppercased())
        output.history.workouts = delegate.rows
        return output
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String]) {
        do {
            if stack.count >= 64 || attributes.count > 64 { throw ImportIssue.bounds }
            if stack.isEmpty && name != (kind == "tcx" ? "TrainingCenterDatabase" : "gpx") { throw ImportIssue.unsupported }
            stack.append(name)
            element = ""
            switch name {
            case "Activity", "trk":
                guard !active else { throw ImportIssue.malformed }
                active = true
                track = Track()
                track.sport = attributes["Sport"] ?? (kind == "gpx" ? "Outdoor workout" : "Workout")
            case "Track", "trkseg": track.segment += 1
            case "trkpt" where active, "Trackpoint" where active:
                count += 1
                guard count <= 100_000 else { throw ImportIssue.tooMany }
                if count.isMultiple(of: 512) { try Task.checkCancellation() }
                point = Point(lat: attributes["lat"].flatMap(Double.init), lon: attributes["lon"].flatMap(Double.init))
            default: break
            }
        } catch { self.error = error; parser.abortParsing() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard element.utf8.count + string.utf8.count <= 65_536 else {
            error = ImportIssue.bounds
            parser.abortParsing()
            return
        }
        element += string
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { element = ""; _ = stack.popLast() }
        guard active else { return }
        let value = element.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = stack.dropLast().last
        do {
            switch name {
            case "name" where parent == "trk": track.title = value
            case "type" where parent == "trk": track.sport = value
            case "LatitudeDegrees": point?.lat = Double(value)
            case "LongitudeDegrees": point?.lon = Double(value)
            case "ele", "AltitudeMeters": point?.altitude = Double(value)
            case "hr": point?.hr = Int(value)
            case "Value" where parent == "HeartRateBpm": point?.hr = Int(value)
            case "time", "Time": point?.date = try Timestamp.parse(value)
            case "Calories" where parent == "Lap":
                if let calories = Double(value), (0...100_000).contains(calories) { track.energy = (track.energy ?? 0) + calories }
            case "DistanceMeters" where parent == "Lap":
                if let meters = Double(value), meters >= 0 { track.meters = (track.meters ?? 0) + meters }
            case "trkpt", "Trackpoint":
                guard let point, let date = point.date else { throw ImportIssue.malformed }
                try track.add(at: date, lat: point.lat, lon: point.lon, altitude: point.altitude, bpm: point.hr)
                self.point = nil
            case "trk", "Activity":
                guard rows.count < 128 else { throw ImportIssue.tooMany }
                rows.append(try track.stored(kind, now: now))
                active = false
            default: break
            }
        } catch { self.error = error; parser.abortParsing() }
    }
}
