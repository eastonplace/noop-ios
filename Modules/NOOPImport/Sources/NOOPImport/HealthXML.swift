import CryptoKit
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

/// Streams only the requested XML file. Hash the same bytes the parser consumes and reject
/// entity declarations, even when a declaration spans provider reads. Health exports contain a DTD.
private final class ExportStream: InputStream {
    private let file: FileHandle
    private var suffix = Data()
    private var sha = SHA256()
    private var status = Stream.Status.notOpen
    private(set) var failure: Error?
    private(set) var remaining: Int
    init(_ url: URL, size: Int) throws {
        file = try FileHandle(forReadingFrom: url)
        remaining = size
        super.init(data: Data())
    }
    override var streamStatus: Stream.Status { status }
    override var streamError: Error? { failure }
    override var hasBytesAvailable: Bool { status == .open && remaining > 0 }
    override func open() { status = .open }
    override func close() { try? file.close(); status = .closed }
    override func getBuffer(_ buffer: UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>,
                            length len: UnsafeMutablePointer<Int>) -> Bool { false }
    override func read(_ buffer: UnsafeMutablePointer<UInt8>, maxLength len: Int) -> Int {
        guard remaining > 0 else { status = .atEnd; return 0 }
        do {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount: min(len, remaining, 1 << 20)), !chunk.isEmpty else {
                throw ImportIssue.malformed
            }
            let bytes = suffix + chunk
            guard !chunk.contains(0), bytes.range(of: Data("<!ENTITY".utf8)) == nil else { throw ImportIssue.malformed }
            suffix = Data(bytes.suffix(7))
            remaining -= chunk.count
            sha.update(data: chunk)
            chunk.copyBytes(to: buffer, count: chunk.count)
            return chunk.count
        } catch {
            failure = error
            status = .error
            return -1
        }
    }
    func digest() -> String { sha.finalize().map { String(format: "%02x", $0) }.joined() }
}

final class HealthXML: NSObject, XMLParserDelegate {
    private struct Totals {
        var active = [String: Double]()
        var basal = [String: Double]()
        var steps = [String: Double]()
        var weight: (String, Double)?
    }

    private var totals = [String: Totals]()
    private var records = 0
    private var currentWorkout: Int?
    private var depth = 0
    private var error: Error?
    private var output = Parsed(origin: "Apple Health XML")
    private let now: Date
    private let clock = DayClock()
    private let today: String
    private init(now: Date) { self.now = now; today = DayClock().key(now) }

    static func read(_ url: URL, size: Int, now: Date) throws -> (Parsed, String) {
        let stream = try ExportStream(url, size: size)
        defer { stream.close() }
        let parser = XMLParser(stream: stream)
        let delegate = HealthXML(now: now)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        let ok = parser.parse()
        if let issue = delegate.error ?? stream.failure { throw issue }
        guard ok, stream.remaining == 0 else { throw ImportIssue.malformed }
        return try (delegate.finish(), stream.digest())
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes values: [String: String]) {
        do {
            depth += 1
            guard depth < 64, values.count <= 128 else { throw ImportIssue.bounds }
            if depth == 1, name != "HealthData" { throw ImportIssue.unsupported }
            if depth == 3, name == "WorkoutStatistics", let index = currentWorkout {
                updateWorkout(index, values)
                return
            }
            guard depth == 2, name == "Record" || name == "Workout" else { return }
            records += 1
            guard records <= 12_000_000 else { throw ImportIssue.tooMany }
            let source = values["sourceName"] ?? "Unknown"
            guard source.utf8.count < 512 else { throw ImportIssue.bounds }
            if source.localizedCaseInsensitiveContains("Apple Watch") || values["device"]?.contains("Watch") == true { return }
            if name == "Workout" {
                try workout(values)
                return
            }
            guard let type = values["type"], let raw = values["value"], let stamp = values["startDate"],
                  let unit = values["unit"], let value = Double(raw), value.isFinite, value >= 0 else { return }
            let key = String(stamp.prefix(10))
            guard key <= today, key >= "1970-01-01" else { return }
            switch type {
            case "HKQuantityTypeIdentifierBodyMass":
                let kg: Double
                switch unit {
                case "kg": kg = value
                case "lb", "lbs": kg = value * 0.45359237
                case "g": kg = value / 1000
                default: return
                }
                guard (1...700).contains(kg) else { return }
                if let previous = totals[key]?.weight, previous.0 >= stamp { return }
                totals[key, default: Totals()].weight = (stamp, kg)
            case "HKQuantityTypeIdentifierStepCount":
                guard unit == "count", value <= 1_000_000 else { return }
                totals[key, default: Totals()].steps[source, default: 0] += value
            case "HKQuantityTypeIdentifierActiveEnergyBurned", "HKQuantityTypeIdentifierBasalEnergyBurned":
                guard unit == "kcal" || unit == "kJ", value <= 1_000_000 else { return }
                let kcal = unit == "kJ" ? value / 4.184 : value
                if type.hasSuffix("ActiveEnergyBurned") { totals[key, default: Totals()].active[source, default: 0] += kcal }
                else { totals[key, default: Totals()].basal[source, default: 0] += kcal }
            default: return
            }
            guard totals.count <= 20_000, let day = totals[key], day.active.count + day.basal.count + day.steps.count <= 48
            else { throw ImportIssue.tooMany }
        } catch { self.error = error; parser.abortParsing() }
    }

    private func workout(_ row: [String: String]) throws {
        guard output.history.workouts.count < 10_000 else { throw ImportIssue.tooMany }
        guard let start = try Timestamp.parse(row["startDate"]), let end = try Timestamp.parse(row["endDate"]),
              start < end, end <= now, end.timeIntervalSince(start) <= 604800 else { output.skipped += 1; return }
        let sport = row["workoutActivityType"]?.replacingOccurrences(of: "HKWorkoutActivityType", with: "") ?? "Workout"
        var item = StoredWorkout(id: workoutID(sport,start), start: start, end: end, sport: sport,
                                 origin: "import.apple", duration: end.timeIntervalSince(start))
        if let distance = row["totalDistance"].flatMap(Double.init), (0...1_000_000).contains(distance),
           let factor = ["m": 1.0,"km": 1000.0,"mi": 1609.344][row["totalDistanceUnit"] ?? ""] {
            item.distanceM = distance * factor
        }
        if let energy = row["totalEnergyBurned"].flatMap(Double.init), (0...100_000).contains(energy),
           row["totalEnergyBurnedUnit"] == "kcal" { item.energyKcal = energy }
        currentWorkout = output.history.workouts.count
        output.history.workouts.append(item)
    }

    private func updateWorkout(_ index: Int, _ row: [String: String]) {
        let type = row["type"] ?? ""
        let unit = row["unit"] ?? ""
        if type == "HKQuantityTypeIdentifierHeartRate" {
            if let average = row["average"].flatMap(Double.init), (30...240).contains(average) {
                output.history.workouts[index].averageHR = Int(average.rounded())
            }
            if let peak = row["maximum"].flatMap(Double.init), (30...240).contains(peak) {
                output.history.workouts[index].maxHR = Int(peak.rounded())
            }
            return
        }
        guard let sum = row["sum"].flatMap(Double.init), (0...1_000_000).contains(sum) else { return }
        if type.hasPrefix("HKQuantityTypeIdentifierDistance"),
           let factor = ["m": 1.0,"km": 1000.0,"mi": 1609.344][unit] {
            output.history.workouts[index].distanceM = sum * factor
        } else if type == "HKQuantityTypeIdentifierActiveEnergyBurned", unit == "kcal" || unit == "kJ" {
            output.history.workouts[index].energyKcal = unit == "kJ" ? sum / 4.184 : sum
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if depth == 2, name == "Workout" { currentWorkout = nil }
        depth -= 1
    }

    private func finish() throws -> Parsed {
        for (key, values) in totals {
            guard clock.start(key) != nil else { throw ImportIssue.malformed }
            // Exports lack HealthKit's source priority. Do not sum competing device totals.
            let total = HealthTotals(active: values.active.values.max(), basal: values.basal.values.max(),
                                     weight: values.weight?.1, steps: values.steps.values.max().map { Int($0.rounded()) })
            output.history.healthTotals[key] = try JSONEncoder().encode(total)
        }
        return output
    }
}
