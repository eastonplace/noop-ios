import Foundation
import NOOPStorage
import NOOPTraining

/// File imports only. Completed working sets count toward volume. No synthetic strain or calories.
enum LiftHistory {
    private typealias Object = [String: Any]
    private static let lb = 0.45359237
    private struct Session {
        let title: String
        let start: Date
        let end: Date?
        var sets = [TrainingSet]()

        func workout(origin: String, now: Date) throws -> StoredWorkout {
            // A point event needs a nonempty SQLite interval. Report zero measured seconds.
            let stop = end ?? start.addingTimeInterval(0.001)
            guard start.timeIntervalSince1970 >= 0, stop > start, stop <= now,
                  stop.timeIntervalSince(start) <= 86400, title.utf8.count <= 512,
                  (1...2000).contains(sets.count) else { throw ImportIssue.malformed }
            let id = workoutID("Strength Training", start)
            let note = "\(title) · \(sets.count) working sets" + (end == nil ? " · End time unavailable" : "")
            var record = TrainingRecord(id: id, title: title, sport: "Strength Training", start: start, end: stop,
                                        seconds: end?.timeIntervalSince(start) ?? 0, note: note, isLift: true)
            record.sets = sets
            return StoredWorkout(id: id, start: start, end: stop, sport: record.sport,
                                 origin: "import." + origin.lowercased(), duration: end?.timeIntervalSince(start),
                                 notes: note, payload: try PropertyListEncoder().encode(record))
        }
    }

    static func hevy(_ data: Data, now: Date) throws -> Parsed {
        var result = Parsed(origin: "Hevy")
        var sessions = [Date: Session]()
        let formats = ["d MMM yyyy, HH:mm","yyyy-MM-dd HH:mm","yyyy/MM/dd HH:mm:ss","MM/dd/yyyy HH:mm:ss"].map {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = .current
            formatter.dateFormat = $0
            return formatter
        }
        var cache = [String:Date]()
        func date(_ text: String) throws -> Date {
            if let cached = cache[text] { return cached }
            guard text.utf8.count <= 48, let value = (try? Timestamp.parse(text, .current))
                    ?? formats.lazy.compactMap({ $0.date(from: text) }).first else { throw ImportIssue.malformed }
            cache[text] = value
            return value
        }
        try CSVRow.read(data) { row in
            guard row.has("exercisetitle"), row.has("starttime"), row.has("reps") else {
                throw ImportIssue.unsupported
            }
            let type = row.text("settype")?.lowercased().filter(\.isLetter)
            guard type != "warmup", let raw = row.text("starttime"), let name = row.text("exercisetitle"),
                  let reps = try row.number("reps", within: 0...10000), reps >= 1, reps == reps.rounded() else {
                result.skipped += 1
                return
            }
            let start = try date(raw)
            let end = try row.text("endtime").map(date)
            let kg = try row.number("weightkg","weightkgs","weight") ?? (row.number("weightlb","weightlbs","weightlbf") ?? 0) * lb
            let title = row.text("title") ?? "Hevy"
            if let prior = sessions[start], prior.title != title || prior.end != end { throw ImportIssue.duplicate }
            guard let set = TrainingSet.imported(exercise: name, kg: kg, reps: Int(reps), rpe: try row.number("rpe"),
                                                warmup: false, at: start, note: row.text("exercisenotes","notes") ?? "")
            else { throw ImportIssue.malformed }
            sessions[start, default: Session(title: title, start: start, end: end)].sets.append(set)
            guard sessions.count <= 60000, (sessions[start]?.sets.count ?? 0) <= 2000 else { throw ImportIssue.tooMany }
        }
        for start in sessions.keys.sorted() {
            try Task.checkCancellation()
            if let value = sessions[start] { result.history.workouts.append(try value.workout(origin: result.origin, now: now)) }
        }
        return result
    }

    static func liftosaur(_ data: Data, now: Date) throws -> Parsed {
        guard data.count <= 12 << 20 else { throw ImportIssue.bounds }
        let root = try JSONSerialization.jsonObject(with: data)
        let object = root as? Object
        guard let records = root as? [Any] ?? object?["history"] as? [Any]
                ?? (object?["storage"] as? Object)?["history"] as? [Any], records.count <= 60000
        else { throw ImportIssue.unsupported }
        func number(_ value: Any?) -> Double? {
            if let raw = value as? String, let n = Double(raw), n.isFinite { return n }
            if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite { return n.doubleValue }
            return nil
        }
        func date(_ raw: Any?) -> Date? {
            if let n = number(raw) {
                let seconds = n >= 100_000_000_000 ? n/1000 : n
                guard (0...now.timeIntervalSince1970).contains(seconds) else { return nil }
                return Date(timeIntervalSince1970: seconds)
            }
            return try? Timestamp.parse(raw as? String, .current)
        }
        var result = Parsed(origin: "Liftosaur")
        var seen = Set<Date>()
        var count = 0
        for raw in records {
            try Task.checkCancellation()
            guard let record = raw as? Object, let start = date(record["startTime"] ?? record["date"] ?? record["ts"]),
                  let entries = record["entries"] as? [Object] else { result.skipped += 1; continue }
            let end = date(record["endTime"])
            if record["endTime"] != nil && !(record["endTime"] is NSNull) && end == nil { throw ImportIssue.malformed }
            let title = record["dayName"] as? String ?? record["name"] as? String ?? "Liftosaur"
            var workout = Session(title: title, start: start, end: end)
            for (index, entry) in entries.enumerated() {
                let exercise = entry["exercise"] as? Object
                let name = entry["name"] as? String ?? exercise?["name"] as? String ?? exercise?["id"] as? String
                    ?? entry["exerciseId"] as? String ?? "Exercise \(index + 1) · \(start.ISO8601Format().prefix(16))"
                for item in entry["sets"] as? [Object] ?? [] {
                    count += 1
                    guard count <= 150000 else { throw ImportIssue.tooMany }
                    guard let reps = number(item["completedReps"]), (1...10000).contains(reps), reps == reps.rounded(),
                          item["isWarmup"] as? Bool != true else { result.skipped += 1; continue }
                    let weight = item["weight"] ?? item["weightValue"]
                    let detail = weight as? Object
                    let unit = (detail?["unit"] as? String ?? entry["unit"] as? String ?? "kg").lowercased()
                    let rawWeight = number(detail?["value"] ?? weight)
                    guard rawWeight != nil || weight == nil || weight is NSNull, ["lb","lbs","kg","kgs"].contains(unit),
                          let set = TrainingSet.imported(exercise: name, kg: (rawWeight ?? 0) * (unit.hasPrefix("lb") ? lb : 1),
                                                        reps: Int(reps), rpe: number(item["completedRpe"]), warmup: false,
                                                        at: start, note: item["notes"] as? String ?? "")
                    else { throw ImportIssue.malformed }
                    workout.sets.append(set)
                    guard workout.sets.count <= 2000 else { throw ImportIssue.tooMany }
                }
            }
            guard !workout.sets.isEmpty else { continue }
            guard seen.insert(start).inserted else { throw ImportIssue.duplicate }
            result.history.workouts.append(try workout.workout(origin: result.origin, now: now))
        }
        return result
    }
}
