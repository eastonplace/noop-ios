import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

enum Attribute: String, CaseIterable, Sendable, Identifiable {
    case weight = "Weight", waist = "Waist", fat = "Body fat", lean = "Lean mass", bmi = "BMI"
    var id: String { rawValue }
    var range: ClosedRange<Double> {
        switch self {
        case .weight, .lean: 1...1000
        case .waist: 1...500
        case .fat: 0.1...100
        case .bmi: 1...250
        }
    }
    func converted(_ raw: Double, units: DisplayUnits) -> Double {
        switch self {
        case .weight, .lean: units.converted(raw, .weight)
        case .waist: units.metric ? raw : raw / 2.54
        default: raw
        }
    }
    func canonical(_ amount: Double, units: DisplayUnits) -> Double {
        amount / converted(1, units: units)
    }
    func unit(_ units: DisplayUnits) -> String {
        switch self {
        case .weight, .lean: units.unit(.weight)
        case .waist: units.metric ? "cm" : "in"
        case .fat: "%"
        case .bmi: ""
        }
    }
}

struct BodyLog: Codable, Equatable, Sendable {
    private static let group = "insights.body"
    var weight: Double?
    var waist: Double?
    var fat: Double?
    var lean: Double?
    var bmi: Double?
    var empty: Bool { self == Self() }

    subscript(_ attribute: Attribute) -> Double? {
        get {
            switch attribute {
            case .weight: weight
            case .waist: waist
            case .fat: fat
            case .lean: lean
            case .bmi: bmi
            }
        }
        set {
            switch attribute {
            case .weight: weight = newValue
            case .waist: waist = newValue
            case .fat: fat = newValue
            case .lean: lean = newValue
            case .bmi: bmi = newValue
            }
        }
    }

    static func merge(_ entered: BodyLog?, row: DaySummary?, currentHealthWeight: Double?) -> Self {
        let metrics = row?.metrics ?? [:]
        let prior = BodyLog(weight: row?.read(.weight) ?? currentHealthWeight, waist: metrics["waist_cm"],
                            fat: metrics["body_fat"], lean: metrics["lean_mass"], bmi: metrics["bmi"])
        var result = BodyLog()
        for key in Attribute.allCases {
            if let value = entered?[key] ?? prior[key], key.range.contains(value) { result[key] = value }
        }
        return result
    }

    static func read(_ session: SourceSession, from: String, through: String) async throws -> [String: Self] {
        var map: [String: Self] = [:]
        if let first = try await session.load(Self.self, in: group, for: from) { map[from] = first }
        if from == through { return map }
        let keys = try await session.store.blobIDs(namespace: group, source: session.id, after: from, limit: 90)
        for key in keys where key <= through {
            map[key] = try await session.load(Self.self, in: group, for: key)
        }
        try await session.check()
        return map
    }

    func save(_ session: SourceSession, day: String, replacing original: BodyLog) async throws {
        guard DayClock().start(day) != nil,
              Attribute.allCases.allSatisfy({ field in self[field].map { field.range.contains($0) } ?? true }),
              lean == nil || weight == nil || (lean ?? 0) <= (weight ?? 0) else {
            throw StorageError.invalid("body measurement")
        }
        let data = try await session.data(in: Self.group, for: day)
        let actual = try data.map { try JSONDecoder().decode(Self.self, from: $0) } ?? BodyLog()
        guard actual == original else { throw StorageError.concurrentChange }
        let change = BlobChange(namespace: Self.group, id: day, data: empty ? nil : try JSONEncoder().encode(self))
        guard try await session.store.compareAndSet(change, expected: data, for: session.token) else {
            throw StorageError.concurrentChange
        }
    }
}

/// Never incorporated into InsightSnapshot, profile, or any exported summary.
struct BodyReview: Sendable {
    let previous: BodyLog
    let manual: BodyLog

    static func load(_ session: SourceSession, day: String, requested: Bool) async throws -> Self? {
        guard requested else { return nil }
        try Task.checkCancellation()
        let values = try await session.store.reviewLegacyBody(on: day, for: session.token)
        var previous = BodyLog(weight: values["weight"], fat: values["body_fat"],
                               lean: values["lean_mass"], bmi: values["bmi"])
        for item in Attribute.allCases {
            if let value = previous[item], !item.range.contains(value) { previous[item] = nil }
        }
        let manual = try await BodyLog.read(session, from: day, through: day)[day] ?? BodyLog()
        return Self(previous: previous, manual: manual)
    }

    func reading(_ item: Attribute) -> (value: Double, manual: Bool)? {
        guard let saved = previous[item] else { return nil }
        if let edit = manual[item] { return (edit, true) }
        return (saved, false)
    }
}
