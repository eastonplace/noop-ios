import Foundation
import NOOPLogic
import NOOPStorage

struct WhoopCSV {
    private var parsed = Parsed(origin: "WHOOP")
    private var cycles = [String: DaySummary]()
    private var nights = [Date: (String, StoredSleep)]()
    private var wakeDays = [Date: String]()
    private var answers = [(Date, String, String?, JournalAnswer, String?)]()
    private let now: Date

    static func parse(_ documents: [Data], now: Date) throws -> Parsed {
        var parser = Self(now: now)
        for file in documents {
            do { try CSVRow.read(file) { try parser.accept($0) } }
            catch ImportIssue.unsupported where documents.count > 1 { parser.parsed.skipped += 1 }
        }
        return try parser.finish()
    }

    private mutating func accept(_ row: CSVRow) throws {
        guard parsed.history.workouts.count + cycles.count + nights.count < 60_000, answers.count < 150_000 else {
            throw ImportIssue.tooMany
        }
        let zone = try Timestamp.offset(row.text("cycletimezone", "timezone"))
        let clock = DayClock(zone)
        let start = try Timestamp.parse(row.text("cyclestarttime"), zone)
        if row.has("workoutstarttime") {
            guard let from = try Timestamp.parse(row.text("workoutstarttime"), zone),
                  let to = try Timestamp.parse(row.text("workoutendtime"), zone),
                  from < to, to.timeIntervalSince(from) <= 7 * 86400, to <= now else { parsed.skipped += 1; return }
            let sport = row.text("activityname") ?? "Workout"
            var workout = StoredWorkout(id: workoutID(sport, from), start: from, end: to, sport: sport,
                                        origin: "import.whoop", duration: to.timeIntervalSince(from))
            workout.energyKcal = try row.number("energyburnedcal","energyburnedkcal")
            workout.averageHR = try row.number("averagehrbpm","averageheartratebpm", within: 1...255).map { Int($0.rounded()) }
            workout.maxHR = try row.number("maxhrbpm","maxheartratebpm", within: 1...255).map { Int($0.rounded()) }
            workout.strain = try row.number("activitystrain", within: 0...21).map { $0 * 100 / 21 }
            workout.strainVersion = 2
            workout.distanceM = try row.number("distancemeters","distancemeter")
            workout.notes = row.text("notes")
            var zones = [Double](repeating: 0, count: 6)
            for i in 1...5 {
                if let pct = try row.number("hrzone\(i)","zone\(i)", within: 0...100) {
                    zones[i] = to.timeIntervalSince(from) * pct / 100
                }
            }
            if zones.contains(where: { $0 > 0 }) {
                workout.zonesJSON = String(decoding: try JSONEncoder().encode(zones), as: UTF8.self)
            }
            parsed.history.workouts.append(workout)
            return
        }
        if row.has("questiontext") || row.has("question") {
            guard let start, start <= now else { parsed.skipped += 1; return }
            let question = row.text("questiontext","question")
            let yes = try row.bool("answeredyesno","answer","answertext")
            let note = row.text("daynote")
            guard (question != nil && yes != nil) || note != nil else { parsed.skipped += 1; return }
            let answer = JournalAnswer(yes: yes ?? false, value: try row.number("quantity", within: -1e9...1e9),
                                       note: row.text("notes"))
            answers.append((start, clock.key(start), yes == nil ? nil : question, answer, note))
            return
        }
        guard row.has("sleeponset") || row.has("recoveryscore") || row.has("daystrain")
                || row.has("recoveryscorepct") || row.has("wakeonset") else { throw ImportIssue.unsupported }
        let bedtime = try Timestamp.parse(row.text("sleeponset"), zone)
        let wake = try Timestamp.parse(row.text("wakeonset"), zone)
        let end = try Timestamp.parse(row.text("cycleendtime"), zone)
        let nap = try row.bool("nap") ?? false
        guard let date = wake ?? end ?? start, date <= now else { parsed.skipped += 1; return }
        let day = clock.key(date)
        if let start, !nap { wakeDays[start] = day }
        let fraction = try row.number("sleepefficiency", within: 0...100).map { $0 / 100 }
        if let bedtime, let wake {
            guard wake > bedtime, wake.timeIntervalSince(bedtime) <= 36 * 3600 else { throw ImportIssue.malformed }
            var night = StoredSleep(start: bedtime, end: wake, origin: nap ? "nap" : "import.whoop")
            night.efficiency = fraction
            if let prior = nights[bedtime] {
                guard prior.1.end == wake, prior.1.origin == night.origin else { throw ImportIssue.duplicate }
                if night.efficiency == nil { night.efficiency = prior.1.efficiency }
            }
            nights[bedtime] = (day, night)
        }
        guard !nap, day < clock.key(now) else { return }
        var score = cycles[day] ?? DaySummary(day: day, model: "import.whoop", timeZoneID: zone.identifier,
                                              strainVersion: 2)
        func set(_ key: WritableKeyPath<DaySummary, Double?>, _ value: Double?) throws {
            guard let value else { return }
            if let prior = score[keyPath: key], prior != value { throw ImportIssue.duplicate }
            score[keyPath: key] = value
        }
        try set(\.recovery, row.number("recoveryscore","recoveryscorepct", within: 0...100))
        try set(\.strain, row.number("daystrain", within: 0...21).map { $0 * 100 / 21 })
        try set(\.sleepScore, row.number("sleepperformance", within: 0...100))
        try set(\.hrv, row.number("heartratevariabilityms","heartratevariabilityrmssdms"))
        try set(\.efficiency, fraction)
        try set(\.totalSleepMin, row.number("asleepdurationmin"))
        try set(\.deepMin, row.number("deepswsdurationmin","deepsleepdurationmin"))
        try set(\.lightMin, row.number("lightsleepdurationmin"))
        try set(\.remMin, row.number("remdurationmin"))
        try set(\.respiration, row.number("respiratoryraterpm","respiratoryrate"))
        try set(\.spo2, row.number("bloodoxygen","bloodoxygenpct", within: 0...100))
        try set(\.calories, row.number("energyburnedcal","energyburnedkcal"))
        if let value = try row.number("restingheartratebpm","restingheartrate", within: 1...255) {
            score.restingHR = Int(value.rounded())
        }
        let temperature = try row.number("skintempcelsius", within: -40...60)
            ?? row.number("skintempf", within: -40...140).map { ($0 - 32) * 5 / 9 }
        let metrics = try [
            "bedtime": bedtime?.timeIntervalSince1970, "wake": wake?.timeIntervalSince1970, "temperatureC": temperature,
            "sleepNeed": row.number("sleepneedmin"), "sleepDebt": row.number("sleepdebtmin"),
            "sleepConsistency": row.number("sleepconsistency"), "inBedMinutes": row.number("inbeddurationmin"),
            "awakeMinutes": row.number("awakedurationmin"), "daytimeHR": row.number("averagehrbpm"),
            "maxHR": row.number("maxhrbpm")
        ]
        score.metrics.merge(metrics.compactMapValues { $0 }, uniquingKeysWith: { old, _ in old })
        if score.recovery != nil || score.strain != nil || score.sleepScore != nil || score.totalSleepMin != nil ||
           score.restingHR != nil || score.hrv != nil {
            cycles[day] = score
        }
    }

    private mutating func finish() throws -> Parsed {
        var journal = [String: JournalEntry]()
        for (start, fallback, question, answer, note) in answers {
            let day = wakeDays[start] ?? fallback
            if let question {
                if let previous = journal[day]?.answers[question], previous != answer { throw ImportIssue.duplicate }
                journal[day, default: JournalEntry(day: day)].answers[question] = answer
            }
            if let note { journal[day, default: JournalEntry(day: day)].note = note }
        }
        parsed.history.journal = journal.values.sorted { $0.day < $1.day }
        parsed.history.sleep = nights.values.sorted { $0.1.start < $1.1.start }
        parsed.history.summaries = cycles.values.sorted { $0.day < $1.day }
        return parsed
    }
}
