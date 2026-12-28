import Foundation
import NOOPLogic
import NOOPStorage

/// Keep canonical amounts through edits. In particular a displayed 8.45 fl oz
/// may be an exact 250 mL serving or a distinct, explicitly typed 8.45 fl oz.
struct DrinkAmount: Sendable {
    let kind: Intake
    let units: DisplayUnits
    var locale = Locale.current

    private var factor: Double { kind == .water && !units.metric ? 29.5735295625 : 1 }
    var unit: String { kind == .water ? units.unit(.hydration) : "mg" }
    var presets: [Double] {
        if kind == .coffee { return [40, 80, 120] }
        return units.metric ? [30, 237, 500] : [1, 8, 16].map { Double($0) * factor }
    }

    func display(_ amount: Double) -> String {
        (amount / factor).formatted(.number.locale(locale).grouping(.never).precision(.fractionLength(0...2)))
    }

    func parse(_ text: String, preserving original: Double? = nil) -> Double? {
        if let original, display(original) == text { return original }
        let input = text.trimmed.replacingOccurrences(of: locale.decimalSeparator ?? ".", with: ".")
        guard !input.isEmpty, input.count <= 16, input.allSatisfy({ $0.isNumber || $0 == "." }),
              let value = Double(input), value >= 0.01, value * factor <= 1_000_000 else { return nil }
        return value * factor
    }
}

extension JournalBook {
    func quickAmount(_ kind: Intake) -> Double? { kind == .water ? serving : coffeeServing }

    var validDrinks: Bool {
        (1...5000).contains(serving) && (coffeeServing.map { (0.01...1_000_000).contains($0) } ?? true)
    }
}

/// The detail sheet edits one drink log, never the whole journal entry.
/// Retain a single reversible change, including explicit legacy reconciliation.
struct DrinkEditor: Sendable {
    private(set) var log: DrinkLog
    private(set) var previous: DrinkLog?

    init(_ initial: DrinkLog) { log = initial }

    mutating func reconcile(usingTotal: Bool, at date: Date) {
        guard let total = log.historical else { return }
        previous = log
        log = usingTotal
            ? DrinkLog(rows: total > 0 ? [Drink(at: date, amount: total)] : [])
            : DrinkLog(rows: log.rows)
    }

    @discardableResult
    mutating func save(_ row: Drink, kind: Intake, replacing: Bool, date: Date, clock: DayClock, now: Date) -> Bool {
        guard !log.needsReview, row.at <= now, clock.start(of: row.at) == clock.start(of: date),
              row.amount.map({ $0.isFinite && $0 > 0 && $0 <= 1_000_000 }) ?? (kind == .coffee)
        else { return false }
        let index = log.rows.firstIndex { $0.id == row.id }
        guard replacing == (index != nil) else { return false }
        previous = log
        log.historical = nil
        if let index { log.rows[index] = row } else { log.rows.append(row) }
        log.rows.sort { $0.at < $1.at }
        return true
    }

    mutating func remove(_ id: UUID) {
        guard !log.needsReview, let index = log.rows.firstIndex(where: { $0.id == id }) else { return }
        previous = log
        log.historical = nil
        log.rows.remove(at: index)
    }

    mutating func undo() {
        guard let previous else { return }
        log = previous
        self.previous = nil
    }

    static func recentTime(hoursAgo: Int, date: Date, clock: DayClock, now: Date) -> Date? {
        guard (0...3).contains(hoursAgo), clock.start(of: now) == date else { return nil }
        let candidate = now.addingTimeInterval(-3600 * Double(hoursAgo))
        return candidate >= date ? candidate : nil
    }
}

/// Single-field undo restores exact prior data, including a missing answer.
/// It cannot cross days, overwrite a subsequent edit, or revert notes or other fields.
struct DrinkUndo: Sendable {
    let kind: Intake
    private let day: String
    private let previous: JournalAnswer?
    private let applied: JournalAnswer

    init?(applying log: DrinkLog, kind: Intake, to entry: inout JournalEntry) {
        let prior = entry.answers[kind.key]
        guard let old = try? DrinkLog(prior), old != log, !log.needsReview else { return nil }
        let answer = log.answer
        guard answer.note != nil else { return nil }
        self.kind = kind
        day = entry.day
        previous = prior
        applied = answer
        entry.answers[kind.key] = answer
    }

    func revert(in entry: inout JournalEntry) {
        guard entry.day == day, entry.answers[kind.key] == applied else { return }
        entry.answers[kind.key] = previous
    }
}
