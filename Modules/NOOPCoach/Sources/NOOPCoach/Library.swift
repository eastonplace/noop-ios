import Foundation
import NOOPLogic
@_spi(Coach) import NOOPTraining
import NOOPPipeline
import NOOPStorage

struct CoachPreferences: Codable, Sendable, Equatable {
    var personal = false
    var journal = false
    var nutrition = false
    var languageModel = true
    var remember = false
    var instructions = ""
    var widgetBrief: Bool? // Absent from earlier preferences; only explicit true permits sharing.
}

struct Citation: Codable, Hashable, Sendable {
    let title, detail: String
}

struct RoutineDraft: Codable, Equatable, Sendable, Identifiable {
    // Retain the first routine's original storage keys for saved conversations.
    typealias Movement = ReviewedRoutine.Exercise
    let id: UUID
    let title: String
    let movements: [Movement]
    let sets: Int
    let reps: String
    let rest: Int
    var additional: [ReviewedRoutine]?
    var minutes: Int?
    var mode: String?
    var split: Bool?

    var days: [ReviewedRoutine] {
        [ReviewedRoutine(id: id, title: title, movements: movements)] + (additional ?? [])
    }

    func dates(start: Date, clock: DayClock) -> [Date] {
        days.indices.map { index in
            let offset = split == true ? index + index / 2 : index * 2
            return clock.shifted(clock.start(of: start), by: offset)
        }
    }
}

enum Destination: Codable, Equatable, Sendable {
    case today(String), journal(String), training, sleep, trend(Measure), workout(UUID), device, alarms

    var route: ExternalRoute {
        switch self {
        case .today(let key): .today(key)
        case .journal(let key): .journal(key)
        case .training: .train
        case .sleep: .sleep
        case .trend(let measure): .trends(measure)
        case .workout(let id): .workout(id)
        case .device: .device
        case .alarms: .alarms
        }
    }
    var title: String {
        switch self {
        case .today: "Open day"
        case .journal: "Review journal"
        case .training: "Open Train"
        case .sleep: "Open Sleep"
        case .trend(let measure): "\(measure.label) trend"
        case .workout: "Review workout"
        case .device: "Check strap"
        case .alarms: "Review alarm"
        }
    }
}

struct Reply: Codable, Equatable, Sendable {
    var text: String
    var evidence: [Citation] = []
    var destination: Destination?
    var routine: RoutineDraft?
    var prompt: String?
    var personal = false
    var chart: TrendCard?
}

struct Message: Codable, Identifiable, Equatable, Sendable {
    enum Role: String, Codable { case user, assistant }
    var id = UUID()
    let role: Role
    var body: Reply
    var createdAt = Date()
}

struct Conversation: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var title: String
    var updatedAt = Date()
    var messages: [Message] = []
    var pinned = false
    var legacy = false
    mutating func append(_ message: Message) {
        messages.append(message)
        updatedAt = message.createdAt
    }
}

struct CoachLibrary: Codable, Sendable, Equatable {
    var version = 1
    var revision = 0
    var threads: [Conversation] = []
    var legacyImported = false

    mutating func insert(_ value: Conversation) {
        threads.removeAll { $0.id == value.id }
        threads.insert(value, at: 0)
    }

    var sorted: [Conversation] {
        threads.sorted { lhs, rhs in
            lhs.pinned != rhs.pinned ? lhs.pinned : lhs.updatedAt > rhs.updatedAt
        }
    }
}

enum CoachError: LocalizedError {
    case limit, changed, unsupported, empty, noLibrary, training
    var errorDescription: String? {
        switch self {
        case .limit: "Coach history is full. Remove an older conversation before saving."
        case .changed: "Your strap or Coach history changed. Reopen Coach to refresh."
        case .unsupported: "This Coach history could not be opened. The original was kept."
        case .empty: "Ask a question in 1 to 1,200 characters."
        case .noLibrary: "No matching conversations from 2.0.4 were found on this iPhone."
        case .training: "Lift couldn’t save this draft. Check for duplicate titles, booked days or a workout in progress."
        }
    }
}

/// Serialize access across sheets. A request holds a source capability for the
/// whole turn. Rechecking its generation catches even A → B → A changes.
actor CoachStore {
    static let shared = CoachStore()
    static let sizeLimit = 8 * 1024 * 1024

    func load(_ session: SourceSession) async throws -> CoachLibrary {
        guard let bytes = try await session.data(in: "coach", for: "library") else { return CoachLibrary() }
        guard bytes.count <= Self.sizeLimit else { throw CoachError.limit }
        let value = try JSONDecoder().decode(CoachLibrary.self, from: bytes)
        guard value.version == 1, (0..<Int.max).contains(value.revision),
              Set(value.threads.map(\.id)).count == value.threads.count,
              value.threads.allSatisfy({ Set($0.messages.map(\.id)).count == $0.messages.count }) else {
            throw CoachError.unsupported
        }
        return value
    }

    func save(_ library: CoachLibrary, in session: SourceSession) async throws -> CoachLibrary {
        let current = try await session.data(in: "coach", for: "library")
        let latest = try current.map { try JSONDecoder().decode(CoachLibrary.self, from: $0) } ?? CoachLibrary()
        guard latest.version == 1, latest.revision == library.revision,
              library.revision < Int.max - 1 else { throw CoachError.changed }
        var next = library
        next.revision += 1
        let bytes = try JSONEncoder().encode(next)
        guard bytes.count <= Self.sizeLimit else { throw CoachError.limit }
        try await session.check()
        let change = BlobChange(namespace: "coach", id: "library", data: bytes)
        guard try await session.store.compareAndSet(change, expected: current, for: session.token)
        else { throw CoachError.changed }
        return next
    }

    func options(_ session: SourceSession) async throws -> CoachPreferences {
        try await session.load(CoachPreferences.self, in: "coach-consent", for: "preferences") ?? CoachPreferences()
    }

    func save(_ options: CoachPreferences, in session: SourceSession) async throws {
        try await session.check()
        try await session.save(options, in: "coach-consent", for: "preferences")
    }

    func previousLibrary(_ session: SourceSession) async throws -> [Conversation] {
        guard let scope = try await session.store.legacyCoachScope(source: session.id) else { throw CoachError.noLibrary }
        try await session.check()
        let root = URL.applicationSupportDirectory.appending(path: "LocalCoach", directoryHint: .isDirectory)
        let url = root.appending(path: "source-\(Data(scope.utf8).contentID).json")
        guard FileManager.default.fileExists(atPath: url.path) else { throw CoachError.noLibrary }
        let metadata = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard metadata.isRegularFile == true, metadata.isSymbolicLink != true,
              let size = metadata.fileSize, size <= Self.sizeLimit else { throw CoachError.unsupported }
        let result = try LegacyHistory.convert(Data(contentsOf: url), owner: scope)
        try await session.check()
        return result
    }
}

/// 2.0.4 imports are read-only until a person chooses to copy them. Cards,
/// prompts, tools and grants from an older model cannot execute in 3.0.
struct LegacyHistory: Decodable {
    struct Line: Decodable {
        let id: UUID
        let role: Message.Role
        let text: String
        let createdAt: Date
        let evidence: [Citation]?
        let isInterrupted: Bool?
    }
    struct Chat: Decodable {
        let id: UUID
        let title: String
        let updatedAt: Date
        let messages: [Line]
        let pinned: Bool
    }
    struct Memory: Decodable {
        let text: String
        let category: String
        let updatedAt: Date
        let enabled: Bool
    }
    struct Plan: Decodable {
        struct Day: Decodable {
            struct Move: Decodable { let name: String; let sets, reps: Int }
            let title: String
            let exercises: [Move]
        }
        let title, summary: String
        let createdAt: Date
        let days: [Day]
    }
    let version: Int
    let sourceID: String
    let conversations: [Chat]
    let memories: [Memory]?
    let plan: Plan?
    let historyFloor: Date?

    static func convert(_ data: Data, owner: String) throws -> [Conversation] {
        guard data.count <= CoachStore.sizeLimit else { throw CoachError.limit }
        let saved = try JSONDecoder().decode(Self.self, from: data)
        guard saved.sourceID == owner, saved.version == 1 else { throw CoachError.unsupported }
        let floor = saved.historyFloor ?? Date.distantPast
        var result = saved.conversations.compactMap { chat -> Conversation? in
            let messages = chat.messages.filter { $0.createdAt >= floor }.map { row in
                let text = row.text + (row.isInterrupted == true ? "\n\nResponse interrupted." : "")
                var seen = Set<Citation>()
                let unique = (row.evidence ?? []).filter { seen.insert($0).inserted }
                return Message(id: row.id, role: row.role, body: Reply(text: text, evidence: unique,
                                                                     personal: true), createdAt: row.createdAt)
            }
            guard !messages.isEmpty else { return nil }
            return Conversation(id: chat.id, title: chat.title, updatedAt: chat.updatedAt, messages: messages,
                                pinned: chat.pinned, legacy: true)
        }
        var notes = (saved.memories ?? []).filter { $0.enabled && $0.updatedAt >= floor }.map { item in
            Message(role: .user, body: Reply(text: "\(item.category.capitalized)\n\(item.text)", personal: true),
                    createdAt: item.updatedAt)
        }
        if let plan = saved.plan, plan.createdAt >= floor {
            var lines = [plan.title, plan.summary]
            for day in plan.days {
                lines.append(day.title)
                for move in day.exercises { lines.append("\(move.name) · \(move.sets) × \(move.reps)") }
            }
            notes.append(Message(role: .assistant, body: Reply(text: lines.joined(separator: "\n"), personal: true),
                                 createdAt: plan.createdAt))
        }
        if let date = notes.map(\.createdAt).max() {
            result.append(Conversation(title: "2.0.4 notes and plan", updatedAt: date, messages: notes, legacy: true))
        }
        guard !result.isEmpty else { throw CoachError.noLibrary }
        guard Set(result.map(\.id)).count == result.count,
              result.allSatisfy({ Set($0.messages.map(\.id)).count == $0.messages.count }) else {
            throw CoachError.unsupported
        }
        return result
    }
}

extension Conversation {
    /// Explicit share action only. No hidden prompt context, owner IDs or preferences.
    var transcript: String {
        var lines = [title]
        for line in messages {
            lines += ["", line.role == .user ? "You" : "Coach", line.body.text]
            for reference in line.body.evidence {
                lines.append("• \(reference.title) · \(reference.detail)")
            }
            if let draft = line.body.routine {
                for day in draft.days {
                    lines.append("Draft · \(day.title)")
                    lines += day.movements.map { "\($0.name) · \(draft.sets) × \(draft.reps)" }
                }
            }
        }
        return lines.joined(separator: "\n")
    }
}
