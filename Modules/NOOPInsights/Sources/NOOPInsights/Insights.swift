import Foundation
import NOOPStorage
import NOOPPipeline
import NOOPLogic
import NOOPMetrics

/// Small projection of a stored report. Skip detailed scans, episodes and stress
/// history on this route. Never run the scoring engine merely to display a day.
struct InsightReport: Decodable, Sendable {
    let day: Date?
    let modelID: String?
    let fitness: FitnessEstimate?
    let trainingLoad: TrainingLoad?
    let hrvTrend: HRVTrend?
    let recoveryDrivers: [RecoveryDriver]?
    let strainTarget: Double?
}

struct InsightDay: Sendable, Identifiable {
    let id: String
    let date: Date
    let summary: DaySummary?
    let report: InsightReport?
    let night: DateInterval?
    let body: BodyLog

    func value(_ field: Measure) -> Double? {
        if field == .weight { return body.weight }
        guard let value = summary?.read(field), value.isFinite else { return nil }
        switch field {
        case .recovery, .sleep, .efficiency: return (0...100).contains(value) ? value : nil
        case .strain: return (0...21).contains(value) ? value : nil
        case .temperature: return abs(value) < 20 ? value : nil
        case .oxygen: return value > 0 && value <= 100 ? value : nil
        case .sleepNeed, .sleepMinutes: return (1...1440).contains(value) ? value : nil
        case .restingHR, .respiratoryRate, .hrv: return value > 0 ? value : nil
        default: return value >= 0 ? value : nil
        }
    }

    var fitnessEstimate: FitnessEstimate? {
        guard let report, let fitness = report.fitness, let summary,
              report.modelID == nil || report.modelID == summary.model else { return nil }
        if let recorded = report.day {
            let zone = summary.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? TimeZone.current
            guard DayClock(zone).key(recorded) == id else { return nil }
        }
        return fitness
    }

    var estimatedAge: Double? {
        guard let age = fitnessEstimate?.age ?? summary?.metrics["fitness_age"], (20...80).contains(age) else { return nil }
        return age
    }
    var oxygenCapacity: Double? {
        guard let vo2 = fitnessEstimate?.estimatedVO2Max ?? summary?.metrics["vo2max_est"],
              vo2 > 0 && vo2 < 150 else { return nil }
        return vo2
    }
}

struct WeekPair: Identifiable, Sendable {
    let field: Measure
    let week: [Double]
    let prior: [Double]
    var id: Measure { field }
    var mean: Double? { week.isEmpty ? nil : week.reduce(0,+) / Double(week.count) }
    var change: Double? {
        guard week.count >= 4, prior.count >= 4, let mean else { return nil }
        return mean - prior.reduce(0,+) / Double(prior.count)
    }
}

struct PersonalBand: Sendable {
    enum Position: String { case low = "Below", high = "Above", usual = "Inside" }
    let count: Int
    let lower, upper: Double

    init?(_ history: [Double]) {
        let sorted = history.filter(\.isFinite).sorted()
        guard sorted.count >= 10 else { return nil }
        count = sorted.count
        func percentile(_ fraction: Double) -> Double {
            let index = fraction * Double(sorted.count - 1), i = Int(index)
            let t = index - Double(i)
            return sorted[i] * (1 - t) + sorted[min(i + 1, sorted.count - 1)] * t
        }
        lower = percentile(0.1)
        upper = percentile(0.9)
    }
    func position(_ value: Double) -> Position { value < lower ? .low : value > upper ? .high : .usual }
}

struct Vital: Identifiable, Sendable {
    let field: Measure
    let value: Double?
    let observations: Int
    let band: PersonalBand?
    var id: Measure { field }
    var position: PersonalBand.Position? {
        guard let value else { return nil }
        return band?.position(value)
    }
}

struct InsightSnapshot: Sendable {
    static let vitals: [Measure] = [.hrv, .restingHR, .respiratoryRate, .oxygen, .temperature]
    static let weekly: [Measure] = [.recovery, .strain, .sleepMinutes, .hrv, .restingHR, .steps]
    let days: [InsightDay]
    let clock: DayClock
    let baselineStart: Date?
    let selectedLog: BodyLog
    let pairs: [WeekPair]
    let trainingSeries: TrainingLoadSeries
    let monitor: [Vital]
    let overnight: OvernightPattern?
    var current: InsightDay { days[days.count - 1] }
    var qualified: [InsightDay] { days.filter { $0.date >= (baselineStart ?? .distantPast) } }
    var latestFitness: InsightDay? { days.last { $0.estimatedAge != nil || $0.oxygenCapacity != nil } }
    var resolvedCount: Int { monitor.filter { $0.position != nil }.count }
    var inside: Int { monitor.filter { $0.position == .usual }.count }

    init(days: [InsightDay], clock: DayClock, baselineStart: Date?, log: BodyLog = BodyLog(),
         overnight: OvernightPattern? = nil) {
        precondition(!days.isEmpty)
        self.days = days
        self.clock = clock
        self.baselineStart = baselineStart
        selectedLog = log
        self.overnight = overnight
        var saved: [String: TrainingLoad] = [:]
        for day in days.suffix(TrainingLoadSeries.displayDays) {
            guard let row = day.summary, let report = day.report else { continue }
            saved[day.id] = TrainingLoadSeries.savedLoad(report.trainingLoad, day: report.day,
                                                         modelID: report.modelID, row: row, clock: clock)
        }
        trainingSeries = TrainingLoadSeries(through: days[days.count - 1].date, clock: clock,
                                            summaries: days.compactMap(\.summary), saved: saved)
        pairs = Self.weekly.map { field in
            WeekPair(field: field, week: days.suffix(7).compactMap { $0.value(field) },
                     prior: days.dropLast(7).suffix(7).compactMap { $0.value(field) })
        }
        let previous = days.dropLast().suffix(30).filter { $0.date >= (baselineStart ?? .distantPast) }
        monitor = Self.vitals.map { field in
            let history = previous.compactMap { $0.value(field) }
            return Vital(field: field, value: days.last?.value(field), observations: history.count, band: PersonalBand(history))
        }
    }

    func recovery(after minutes: Double) -> RecoveryProjection? {
        let history = qualified
        guard let need = current.value(.sleepNeed), let strain = current.value(.strain),
              (90...1080).contains(need), current.value(.recovery) != nil else { return nil }
        let prior = history.dropLast().suffix(14).compactMap { $0.value(.strain) }
        guard prior.count >= 5 else { return nil }
        return RecoveryProjection(recentRecovery: history.suffix(14).compactMap { $0.value(.recovery) },
                                  recentStrain: prior, lastStrain: strain, sleepMinutes: minutes, needMinutes: need)
    }

    func reviewText(units: DisplayUnits) -> String {
        var text = ["NOOP · Week ending " + current.date.formatted(date: .abbreviated, time: .omitted)]
        for pair in pairs where pair.mean != nil {
            let title = pair.field.label
            let value = units.value(pair.mean, pair.field, units: true)
            text.append("\(title) · \(value) · \(pair.week.count)/7 days")
        }
        text.append("Averages include measured days only.")
        return text.joined(separator: "\n")
    }
}

enum InsightReader {
    static func load(_ session: SourceSession, through date: Date, clock: DayClock,
                     reset: Date?, now: Date = Date()) async throws -> InsightSnapshot {
        try await session.check()
        let today = clock.start(of: date), start = clock.shifted(today, by: -89)
        let from = clock.key(start), key = clock.key(today)
        let rows = try await session.store.days(from: from, through: key, source: session.id)
        var byDay: [String: DaySummary] = [:]
        for row in rows { byDay[row.day] = row }
        var sleep: [String: DateInterval] = [:]
        let nights = try await session.store.sleep(from: start.addingTimeInterval(-1), to: clock.shifted(today, by: 1),
                                                  source: session.id)
        for item in nights where item.origin != "nap" {
            let day = clock.key(item.end), bed = item.adjustedStart ?? item.start
            let seconds = item.end.timeIntervalSince(bed)
            guard (3600...86400).contains(seconds), seconds > (sleep[day]?.duration ?? 0) else { continue }
            sleep[day] = DateInterval(start: bed, end: item.end)
        }
        let logs = try await BodyLog.read(session, from: from, through: key)
        let health = try await session.load(HealthTotals.self, in: "health", for: key)
        let decoder = JSONDecoder()
        var days: [InsightDay] = []
        for offset in -89...0 {
            try Task.checkCancellation()
            let day = clock.shifted(today, by: offset), name = clock.key(day)
            var row = byDay[name]
            let report = row?.payload.flatMap { try? decoder.decode(InsightReport.self, from: $0) }
            row?.payload = nil
            var interval = sleep[name]
            if interval == nil, let a = row?.metrics["bedtime"], let b = row?.metrics["wake"],
               (3600...86400).contains(b - a), abs(b - day.timeIntervalSince1970) < 2 * 86400 {
                let end = Date(timeIntervalSince1970: b)
                if clock.key(end) == name { interval = DateInterval(start: Date(timeIntervalSince1970: a), end: end) }
            }
            let body = BodyLog.merge(logs[name], row: row, currentHealthWeight: name == key ? health?.weight : nil)
            days.append(.init(id: name, date: day, summary: row, report: report, night: interval, body: body))
        }
        let overnight = try await OvernightPattern.load(session, scopedRows: rows, date: today, clock: clock, reset: reset, now: now)
        return InsightSnapshot(days: days, clock: clock, baselineStart: reset.map { clock.start(of: $0) },
                               log: logs[key] ?? .init(), overnight: overnight)
    }
}

struct PlotPoint: Identifiable, Sendable {
    let day: Date
    let value: Double
    let segment: Int
    var id: Date { day }

    static func build(_ days: [InsightDay], field: (InsightDay) -> Double?) -> [Self] {
        var segment = 0, points = [PlotPoint]()
        for day in days {
            guard let value = field(day), value.isFinite else { segment += 1; continue }
            points.append(.init(day: day.date, value: value, segment: segment))
        }
        return points
    }
}
