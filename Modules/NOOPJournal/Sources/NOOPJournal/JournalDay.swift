import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

enum JournalKeys {
    static let prefix = "noop.3/journal/"
    static let mood = prefix + "mood"
    static let tags = prefix + "tags"
}

enum Intake: String, Identifiable, Sendable, CaseIterable {
    case water, coffee
    var id: String { rawValue }
    var key: String { JournalKeys.prefix + rawValue }
    var title: String { self == .water ? "Hydration" : "Caffeine" }
    var unit: String { self == .water ? "mL" : "mg" }
    var symbol: String { self == .water ? "drop.fill" : "cup.and.saucer.fill" }
}

struct Drink: Codable, Identifiable, Sendable, Equatable {
    var id = UUID()
    var at: Date
    var amount: Double?

    func remaining(at instant: Date) -> Double? {
        let elapsed = instant.timeIntervalSince(at)
        guard elapsed >= 0, let amount else { return nil }
        return amount * pow(0.5, elapsed / (5.5 * 3600))
    }
}

struct DrinkLog: Codable, Sendable, Equatable {
    var rows: [Drink] = []
    /// A v2 SQL aggregate can predate the per-glass list. Keep it authoritative until explicitly reconciled.
    var historical: Double?
    var sum: Double? {
        let doses = rows.compactMap(\.amount)
        guard !doses.isEmpty else { return nil }
        return doses.reduce(0, +)
    }
    var total: Double? { historical ?? sum }
    var needsReview: Bool { historical != nil && historical != sum }

    var answer: JournalAnswer {
        // Sorted keys keep independent reads of untouched legacy logs equal.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let detail = (try? encoder.encode(self)).map { String(decoding: $0, as: UTF8.self) }
        return JournalAnswer(yes: !rows.isEmpty || (total ?? 0) > 0, value: total, note: detail)
    }

    init(rows: [Drink] = [], historical: Double? = nil) {
        self.rows = rows
        self.historical = historical
    }

    init(_ answer: JournalAnswer?) throws {
        guard let answer else {
            self.init()
            return
        }
        guard let note = answer.note else { throw StorageError.invalid("intake") }
        self = try JSONDecoder().decode(Self.self, from: Data(note.utf8))
        guard Set(rows.map(\.id)).count == rows.count, total == answer.value else {
            throw StorageError.invalid("drink log")
        }
    }

    static func merged(_ original: Self, _ local: Self, _ other: Self) throws -> Self {
        // Independent reconciliations replace the same aggregate with different
        // row IDs. Merging by ID here would silently count the total twice.
        if original.needsReview { return try mergedValue(original, local, other) }
        let baseline = Dictionary(uniqueKeysWithValues: original.rows.map { ($0.id, $0) })
        let mine = Dictionary(uniqueKeysWithValues: local.rows.map { ($0.id, $0) })
        var current = Dictionary(uniqueKeysWithValues: other.rows.map { ($0.id, $0) })
        for id in Set(mine.keys).union(baseline.keys) {
            current[id] = try mergedValue(baseline[id], mine[id], current[id])
        }
        return Self(
            rows: current.values.sorted { $0.at == $1.at ? $0.id.uuidString < $1.id.uuidString : $0.at < $1.at },
            historical: try mergedValue(original.historical, local.historical, other.historical))
    }
}

extension JournalEntry {
    var mood: Int? {
        get {
            guard let number = answers[JournalKeys.mood]?.value, let score = Int(exactly: number),
                (1...5).contains(score)
            else { return nil }
            return score
        }
        set { answers[JournalKeys.mood] = JournalAnswer(yes: newValue != nil, value: newValue.map(Double.init)) }
    }
    var tags: [String] {
        get { answers[JournalKeys.tags]?.note?.components(separatedBy: "\n") ?? [] }
        set {
            answers[JournalKeys.tags] =
                newValue.isEmpty ? nil : JournalAnswer(yes: true, note: newValue.joined(separator: "\n"))
        }
    }

    mutating func apply(_ suggestions: [String: JournalAnswer]) {
        for (key, var answer) in suggestions where Question.valid(key) {
            if answer.note == nil { answer.note = answers[key]?.note }
            answers[key] = answer
        }
    }
}

/// Only the field being edited conflicts. A note change cannot erase an answer from another scene.
private func mergedValue<T: Equatable>(_ base: T, _ local: T, _ latest: T) throws -> T {
    if local == base { return latest }
    guard latest == base || latest == local else { throw StorageError.concurrentChange }
    return local
}

struct JournalDay: Sendable {
    let original: JournalEntry
    let baseline: JournalEntry
    let owner: SourceToken?

    func applying(_ draft: JournalEntry, to latest: JournalEntry) throws -> JournalEntry {
        guard draft.day == original.day && latest.day == original.day else {
            throw StorageError.invalid("different day")
        }
        var result = latest
        result.note = try mergedValue(original.note, draft.note, latest.note)
        for key in Set(baseline.answers.keys).union(draft.answers.keys) {
            let base = baseline.answers[key]
            let local = draft.answers[key]
            let current = latest.answers[key] == original.answers[key] ? base : latest.answers[key]
            if Intake.allCases.contains(where: { $0.key == key }), current != base, local != base, current != local {
                result.answers[key] = try DrinkLog.merged(DrinkLog(base), DrinkLog(local), DrinkLog(current)).answer
            } else {
                result.answers[key] = try mergedValue(base, local, current)
            }
        }
        return result
    }

    func save(_ draft: JournalEntry, session: SourceSession) async throws -> JournalEntry {
        guard session.token == owner else { throw StorageError.staleSource }
        for _ in 0..<3 {
            let latest = try await session.journal(on: original.day)
            let entry = try applying(draft, to: latest)
            guard entry != latest else { return entry }
            do {
                try await session.update(entry, replacing: latest)
                return entry
            } catch StorageError.concurrentChange { continue }
        }
        throw StorageError.concurrentChange
    }

    static func load(_ date: Date, session: SourceSession, clock: DayClock) async throws -> Self {
        let day = clock.key(date)
        let wake = clock.key(clock.shifted(date, by: 1))
        let raw = try await session.journal(on: wake)
        var value = raw
        let scope = try await LegacyJournalScope.resolve(session)
        if scope != .none {
            if raw.answers[JournalKeys.mood] == nil,
                let mood = try await session.store.legacyMetric(key: "mood", day: wake, deviceID: "noop-mood"),
                let rating = Int(exactly: mood), (1...5).contains(rating)
            {
                value.mood = rating
            }
            let water =
                raw.answers[Intake.water.key] == nil
                ? try await session.store.legacyMetric(key: "hydration", day: day, deviceID: "hydration") : nil
            try value.addLegacyDrinks(day: day, clock: clock, water: water, defaults: scope.defaults)
        }
        for kind in Intake.allCases { _ = try DrinkLog(value.answers[kind.key]) }
        try await session.check()
        return Self(original: raw, baseline: value, owner: session.token)
    }
}

private struct Glass: Decodable {
    var id: UUID
    var amountMl: Int
    var loggedAt: Date
}
private struct Coffee: Decodable {
    var id: UUID
    var mg: Double?
    var at: Date
}

extension JournalEntry {
    func drinkLog(_ kind: Intake) -> DrinkLog {
        // Values are validated on day load. Malformed records never reach editable state.
        (try? DrinkLog(answers[kind.key])) ?? DrinkLog()
    }

    mutating func addLegacyDrinks(day: String, clock: DayClock, water: Double?, defaults: UserDefaults?) throws {
        if answers[Intake.water.key] == nil {
            let data = defaults?.data(forKey: "noop.hydrationEntries." + day)
            let rows = try data.map { try JSONDecoder().decode([Glass].self, from: $0) } ?? []
            var log = DrinkLog(
                rows: rows.map { Drink(id: $0.id, at: $0.loggedAt, amount: Double(max(0, $0.amountMl))) })
            if let water, water != log.sum { log.historical = water }
            if !rows.isEmpty || water != nil { answers[Intake.water.key] = log.answer }
        }
        if answers[Intake.coffee.key] == nil, let data = defaults?.data(forKey: "caffeine.intakes") {
            let rows = try JSONDecoder().decode([Coffee].self, from: data).filter { clock.key($0.at) == day }
            if !rows.isEmpty {
                answers[Intake.coffee.key] =
                    DrinkLog(rows: rows.map { Drink(id: $0.id, at: $0.at, amount: $0.mg) }).answer
            }
        }
    }
}

public enum JournalQuestions {
    /// Date refers to the behavior day. Storage follows the v2 next-wake convention.
    public static func entry(for date: Date, session: SourceSession, clock: DayClock = DayClock()) async throws
        -> JournalEntry
    {
        try await JournalDay.load(date, session: session, clock: clock).baseline
    }

    public static func totals(_ entry: JournalEntry) -> [Measure: Double] {
        var totals: [Measure: Double] = [:]
        totals[.mood] = entry.mood.map(Double.init)
        totals[.hydration] = entry.answers[Intake.water.key]?.value
        totals[.caffeine] = entry.answers[Intake.coffee.key]?.value
        return totals
    }

    public static func isComplete(_ entry: JournalEntry, session: SourceSession, includeCaffeine: Bool = true) async throws -> Bool {
        let progress = try await Catalog.load(session).presented(caffeine: includeCaffeine).progress(entry)
        return progress.count == progress.total
    }
}

extension JournalQuestions {
    /// A cleared mood or intake leaves a marker to suppress legacy values.
    /// Markers alone must not suppress reminders or count toward a streak.
    public static func hasLog(_ entry: JournalEntry) -> Bool {
        if entry.note?.meaningful != nil || entry.mood != nil || !entry.tags.isEmpty { return true }
        if entry.answers.keys.contains(where: { !$0.hasPrefix(JournalKeys.prefix) }) { return true }
        return Intake.allCases.contains { entry.answers[$0.key]?.yes == true }
    }

    public static func series(
        _ measure: Measure, end: Date, length: Int, clock: DayClock,
        session: SourceSession
    ) async throws -> SignalSeries {
        guard (1...4000).contains(length), [.mood, .hydration, .caffeine].contains(measure) else {
            throw StorageError.invalid("journal series")
        }
        let start = clock.shifted(end, by: 1 - length)
        let first = clock.key(clock.shifted(start, by: 1))
        let last = clock.key(clock.shifted(end, by: 1))
        let rows = try await session.store.journals(from: first, through: last, source: session.id)
        let key: String =
            measure == .hydration ? Intake.water.key : measure == .caffeine ? Intake.coffee.key : JournalKeys.mood
        var saved = [String: JournalAnswer]()
        for row in rows { saved[row.day] = row.answers[key] }
        let scope = try await LegacyJournalScope.resolve(session)
        var old: [String: Double] = [:]
        if scope != .none {
            switch measure {
            case .mood:
                old = try await session.store.legacyMetrics(
                    key: "mood", from: first, through: last, deviceID: "noop-mood")
            case .hydration:
                old = try await session.store.legacyMetrics(
                    key: "hydration", from: clock.key(start), through: clock.key(end), deviceID: "hydration")
            case .caffeine:
                if let data = scope.defaults?.data(forKey: "caffeine.intakes") {
                    for item in try JSONDecoder().decode([Coffee].self, from: data) {
                        if let mg = item.mg { old[clock.key(item.at), default: 0] += mg }
                    }
                }
            default: break
            }
        }
        var points = [SignalPoint]()
        for i in 0..<length {
            try Task.checkCancellation()
            let day = clock.shifted(start, by: i)
            let wake = clock.key(clock.shifted(day, by: 1))
            let logged = clock.key(day)
            var value: Double?
            if let entry = saved[wake] {
                value = entry.value
            } else {
                value = old[measure == .mood ? wake : logged]
                if measure == .hydration && value == nil,
                    let data = scope.defaults?.data(forKey: "noop.hydrationEntries." + logged)
                {
                    let rows = try JSONDecoder().decode([Glass].self, from: data)
                    if !rows.isEmpty { value = rows.reduce(0.0) { $0 + Double(max(0, $1.amountMl)) } }
                }
            }
            guard let value, value.isFinite else { continue }
            if measure == .mood && ![1, 2, 3, 4, 5].contains(value) { continue }
            points.append(SignalPoint(day, value))
        }
        try await session.check()
        return SignalSeries(points)
    }
}
