import Foundation
import NOOPPipeline
import NOOPStorage

/// Device-wide v2 preferences belong only to the original live source. A restored
/// library can still supply its own SQL stacks, mood and water aggregate.
enum LegacyJournalScope: Sendable {
    case none, archive, original

    static func resolve(_ session: SourceSession) async throws -> Self {
        guard try await session.store.ownsSharedLegacy(session.id) else { return .none }
        let original = try await session.store.ownsLegacyDefaults(session.id)
        try await session.check()
        return original ? .original : .archive
    }

    var defaults: UserDefaults? { self == .original ? .standard : nil }
}

enum Group: String, Codable, Sendable, CaseIterable {
    case sleep = "Sleep setup"
    case fuel = "Fuel"
    case activity = "Training & activity"
    case recovery = "Recovery & stress"
    case supplements = "Supplements & medication"
    case other = "Other"

    var icon: String {
        switch self {
        case .sleep: "moon.stars"
        case .fuel: "fork.knife"
        case .activity: "figure.run"
        case .recovery: "heart.text.square"
        case .supplements: "pills"
        case .other: "square.grid.2x2"
        }
    }
}

/// Field names and associated values retain v2's exact JSON shape.
struct Question: Codable, Sendable, Equatable, Identifiable {
    enum Kind: Codable, Sendable, Equatable {
        case bool
        case numeric(unitLabel: String?)
    }
    var canonical: String
    var displayName: String?
    var kind: Kind = .bool
    var group = "other"
    var sortIndex = 0
    var hidden = false
    var custom = false
    var coachingGroup: String?
    var id: String { canonical }
    var title: String { displayName ?? canonical }
    var section: Group {
        if let raw = coachingGroup, let picked = Group(rawValue: raw) { return picked }
        switch group {
        case "nutrition": return .fuel
        case "health", "behaviour": return .recovery
        case "supplements": return .supplements
        case "lifestyle": return canonical.contains("sauna") ? .recovery : .sleep
        default: return .other
        }
    }
    func included(caffeine: Bool) -> Bool { caffeine || custom || canonical != JournalBook.lateCaffeine }
    var numeric: Bool { kind != .bool }
    var unit: String {
        if case .numeric(let label) = kind { return label ?? "" }
        return ""
    }
    static func valid(_ name: String) -> Bool {
        !name.trimmed.isEmpty && name.utf8.count <= 512 && !name.utf8.contains(0) && !name.hasPrefix(JournalKeys.prefix)
    }
}

struct Stack: Identifiable, Codable, Sendable, Equatable {
    var id = UUID()
    var name: String
    var items: [String: JournalAnswer]
    var notes: String?
    var active = true
}

struct JournalBook: Sendable, Codable, Equatable {
    var questions: [Question] = []
    var stacks: [Stack] = []
    // Retained for catalog compatibility. Visibility now belongs to Features.
    var waterEnabled = false
    var serving = 250.0
    var coffeeServing: Double?
    var bedtime = 23 * 60
    var visible: [Question] { questions.filter { !$0.hidden } }

    static let lateCaffeine = "Did you have caffeine late in the day?"
    static let starters = [
        ("Did you drink any alcohol?", "nutrition"),
        (lateCaffeine, "nutrition"),
        ("Did you view a screen in bed?", "lifestyle"),
        ("Did you eat close to bedtime?", "nutrition"),
        ("Did you feel stressed?", "behaviour"),
        ("Did you use a sauna?", "lifestyle"),
        ("Did you share your bed?", "lifestyle"),
        ("Did you feel sick or ill?", "health"),
        ("Did you take magnesium?", "supplements"),
        ("Did you read before bed?", "lifestyle"),
    ].enumerated().map { Question(canonical: $0.element.0, group: $0.element.1, sortIndex: $0.offset) }

    static func legacy(_ defaults: UserDefaults?) throws -> Self {
        var book = Self()
        var rows = starters
        if let data = defaults?.data(forKey: "journal.catalog.v2") {
            for delta in try JSONDecoder().decode([Question].self, from: data) {
                if let index = rows.firstIndex(where: { $0.id == delta.id }) {
                    rows[index] = delta
                } else if Question.valid(delta.id) {
                    rows.append(delta)
                }
            }
            rows.sort { $0.sortIndex < $1.sortIndex }
        } else {
            for name in defaults?.stringArray(forKey: "journal.customQuestions") ?? []
            where Question.valid(name) && !rows.contains(where: { $0.id == name }) {
                rows.append(Question(canonical: name, custom: true))
            }
            for name in defaults?.stringArray(forKey: "journal.hiddenQuestions") ?? [] where Question.valid(name) {
                if let i = rows.firstIndex(where: { $0.id == name }) {
                    rows[i].hidden = true
                } else {
                    rows.append(Question(canonical: name, hidden: true))
                }
            }
        }
        book.questions = rows
        if let size = defaults?.integer(forKey: "noop.hydrationCustomSizeML"), (1...5000).contains(size) {
            book.serving = Double(size)
        }
        book.waterEnabled = defaults?.object(forKey: "noop.hydrationTracking") as? Bool ?? false
        return book
    }

    mutating func include(_ names: [String]) {
        var known = Set(questions.map(\.id))
        for name in names where Question.valid(name) && known.insert(name).inserted {
            questions.append(Question(canonical: name))
        }
    }

}

struct Catalog: Sendable {
    static let group = "journal"
    static let key = "catalog.v3"
    let value: JournalBook
    let original: Data?
    let owner: SourceToken
    let visible: [Question]
    let sections: [Group: [Question]]

    let includeCaffeine: Bool

    init(value: JournalBook, original: Data?, owner: SourceToken, includeCaffeine: Bool = true) {
        self.includeCaffeine = includeCaffeine
        self.value = value
        self.original = original
        self.owner = owner
        visible = value.visible.filter { $0.included(caffeine: includeCaffeine) }
        sections = Dictionary(grouping: visible, by: \.section)
    }

    /// Keep the complete catalog intact when editing while a tracker is paused.
    func presented(caffeine: Bool) -> Self {
        guard includeCaffeine != caffeine else { return self }
        return Self(value: value, original: original, owner: owner, includeCaffeine: caffeine)
    }

    var quickStacks: [Stack] {
        let excluded = Set(value.questions.filter { !$0.included(caffeine: includeCaffeine) }.map(\.id))
        return value.stacks.filter(\.active).compactMap { item in
            var stack = item
            stack.items = item.items.filter { !excluded.contains($0.key) }
            return stack.items.isEmpty ? nil : stack
        }
    }

    func progress(_ entry: JournalEntry) -> (count: Int, total: Int) {
        let count = visible.reduce(0) { $0 + (entry.answers[$1.id] == nil ? 0 : 1) }
        return (count, visible.count)
    }

    static func current(_ cached: Self?, session: SourceSession) async throws -> Self {
        if let cached, cached.owner == session.token {
            try await session.check()
            return cached
        }
        return try await load(session)
    }

    static func load(_ session: SourceSession) async throws -> Self {
        let data = try await session.data(in: group, for: key)
        var value: JournalBook
        if let data {
            value = try JSONDecoder().decode(JournalBook.self, from: data)
        } else {
            let scope = try await LegacyJournalScope.resolve(session)
            value = try JournalBook.legacy(scope.defaults)
            if scope != .none {
                let legacy = try await session.store.legacyJournalStacks()
                for name in legacy.keys.sorted() {
                    let items = (legacy[name] ?? [:]).filter { Question.valid($0.key) }.mapValues { dose in
                        JournalAnswer(yes: dose.map { $0 > 0 } ?? true, value: dose)
                    }
                    if !items.isEmpty {
                        value.include(items.keys.sorted())
                        value.stacks.append(Stack(name: name, items: items))
                    }
                }
            }
        }
        value.include(try await session.store.journalQuestions(source: session.id))
        try await session.check()
        return Self(value: value, original: data, owner: session.token)
    }

    func saving(_ book: JournalBook, in session: SourceSession) async throws -> Self {
        guard session.token == owner else { throw StorageError.staleSource }
        guard book.validDrinks else { throw StorageError.invalid("drink preferences") }
        guard book.questions.allSatisfy({ Question.valid($0.id) }),
            Set(book.questions.map(\.id)).count == book.questions.count
        else { throw StorageError.invalid("question") }
        let data = try JSONEncoder().encode(book)
        let change = BlobChange(namespace: Self.group, id: Self.key, data: data)
        guard try await session.store.compareAndSet(change, expected: original, for: session.token) else {
            throw StorageError.concurrentChange
        }
        return Self(value: book, original: data, owner: session.token)
    }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var meaningful: String? { trimmed.isEmpty ? nil : trimmed }
}
