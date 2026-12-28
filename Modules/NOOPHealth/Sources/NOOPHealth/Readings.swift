import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

struct Origin: Codable, Equatable, Sendable, Hashable {
    let bundle: String
    let product: String
    var label: String { product.isEmpty ? bundle : "\(bundle) · \(product)" }

    /// Only local phone records, explicit manual entries or WHOOP sources.
    /// Do not persist device names, serial numbers or advertising identifiers.
    func supported(own: String, model: String?, manual: Bool) -> Bool {
        guard !bundle.isEmpty, bundle != own,
              ![product, model ?? ""].contains(where: { $0.localizedCaseInsensitiveContains("watch") }) else { return false }
        return product.hasPrefix("iPhone") || product.uppercased().hasPrefix("WHOOP") ||
            bundle.lowercased().hasPrefix("com.whoop.") || (manual && product.isEmpty)
    }
}

struct Reading: Codable, Equatable, Sendable {
    var value: Double
    var date: Date
    let origin: Origin
    var count: Int?
    var peak: Double?
}

extension HealthFeed {
    var cumulative: Bool { self == .steps || self == .active || self == .basal || self == .water || self == .caffeine }
    var averaged: Bool { HealthFeed.vitals.contains(self) }
    func displayed(_ value: Double) -> Double { self == .fat || self == .dailyOxygen ? value * 100 : value }
    var range: ClosedRange<Double> {
        switch self {
        case .steps: 0...200_000
        case .active, .basal: 0...40_000
        case .weight, .lean: 1...1000
        case .fat: 0...100
        case .bmi: 1...250
        case .vo2: 1...150
        case .water: 0...100_000
        case .caffeine: 0...100_000
        case .dailyPulse, .dailyResting: 20...300
        case .dailySDNN: 0...1000
        case .dailyOxygen: 0...100
        case .dailyRespiration: 1...100
        default: 1...1
        }
    }
    var suffix: String {
        switch self {
        case .weight, .lean: " kg"
        case .fat, .dailyOxygen: "%"
        case .water: " mL"
        case .caffeine: " mg"
        case .dailyPulse, .dailyResting: " bpm"
        case .dailySDNN: " ms"
        case .dailyRespiration: " breaths/min"
        case .active, .basal: " kcal"
        case .vo2: " mL/kg/min"
        default: ""
        }
    }
}

/// Match the single-source-per-day import rule. Never add competing
/// pedometer totals or combine a last observation from two origins.
struct Reduction {
    let field: HealthFeed
    private var totals = [Origin: Reading]()

    init(_ field: HealthFeed) { self.field = field }
    mutating func add(_ row: Reading) {
        guard HealthFeed.reads.contains(field), field.range.contains(row.value) else { return }
        if (field == .water || field == .caffeine), row.value == 0 { return }
        if field.cumulative || field.averaged {
            let old = totals[row.origin]
            let n = (old?.count ?? 0) + 1
            let sum = (old?.value ?? 0) + row.value
            let peak = field == .dailyPulse ? max(row.value, old?.peak ?? 0) : nil
            totals[row.origin] = Reading(value: sum, date: max(row.date, old?.date ?? row.date),
                                         origin: row.origin, count: n, peak: peak)
            return
        }
        if let old = totals[row.origin] {
            if row.date > old.date || (row.date == old.date && row.value > old.value) { totals[row.origin] = row }
        } else {
            totals[row.origin] = row
        }
    }

    var result: Reading? {
        totals.values.compactMap { row -> Reading? in
            var result = row
            if field.averaged { result.value /= Double(row.count ?? 1) }
            return field.range.contains(result.value) ? result : nil
        }.max {
            if field.averaged, $0.count != $1.count { return ($0.count ?? 0) < ($1.count ?? 0) }
            if field.cumulative, $0.value != $1.value { return $0.value < $1.value }
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.origin.label > $1.origin.label
        }
    }
}

struct HealthReadings: Codable, Equatable, Sendable {
    var rows: [HealthFeed: Reading] = [:]
    var totals: HealthTotals {
        .init(active: rows[.active]?.value, basal: rows[.basal]?.value,
              weight: rows[.weight]?.value, steps: rows[.steps].map { Int($0.value.rounded()) })
    }
}

/// Codable-compatible with HealthTotals. Existing file imports and records
/// from unknown writers never become ours simply because the values match.
struct LiveTotals: Codable {
    let owner: String
    let active, basal, weight: Double?
    let steps: Int?
    init(_ totals: HealthTotals) {
        owner = "noop3.health.observer"
        active = totals.active
        basal = totals.basal
        weight = totals.weight
        steps = totals.steps
    }

    enum Update { case unchanged, changed, protected }

    static func publish(_ totals: HealthTotals, key: String, session: SourceSession, check: Fence) async throws -> Update {
        let data = try await session.data(in: "health", for: key)
        let next = LiveTotals(totals)
        let empty = HealthTotals(active: nil, basal: nil, weight: nil, steps: nil)
        if let data {
            guard try JSONDecoder().decode(Ownership.self, from: data).owner == next.owner else { return .protected }
            if try JSONDecoder().decode(HealthTotals.self, from: data) == totals { return .unchanged }
        } else if totals == empty { return .unchanged }
        let change = BlobChange(namespace: "health", id: key, data: totals == empty ? nil : try JSONEncoder().encode(next))
        try await check()
        guard try await session.store.compareAndSet(change, expected: data, for: session.token) else {
            throw HealthFailure.incomplete
        }
        return .changed
    }
    private struct Ownership: Decodable { var owner: String? }
}

struct HealthDelta: Sendable {
    let touched: [Date]
    let deletion: Bool
    let cursor: Data
    let more: Bool
}

/// An independent rolling review. Each field's query predicate stays fixed for
/// its anchor lifetime. The single blob commits all cursors and rows together.
struct ReviewWindow: Codable, Sendable, Equatable {
    static let key = "review"
    static let group = "health.observed"
    var days = [String: HealthReadings]()
    private var anchors = [HealthFeed: Data]()
    private var since: Date?
    private var through: String?
    private var zone: String?

    @MainActor mutating func refresh(port: any HealthPort, fields: Set<HealthFeed>,
                                    clock: DayClock, now: Date, check: Fence) async throws {
        let today = clock.start(of: now)
        let start = clock.shifted(today, by: -13)
        let timezone = clock.calendar.timeZone.identifier
        let from = since ?? start
        let rebuild = since == nil || from > start || from < clock.shifted(start, by: -14) ||
            zone != timezone || Set(anchors.keys) != fields
        let origin = rebuild ? start : from
        let range = (1...13).map { clock.shifted(today, by: -$0) }
        let keys = Set(range.map(clock.key))
        days = days.filter { keys.contains($0.key) }
        var changed = [Date: Set<HealthFeed>]()
        if rebuild {
            for day in range { changed[day] = fields }
            anchors.removeAll()
        } else if let through {
            for day in range where clock.key(day) >= through { changed[day] = fields }
        }
        for field in fields.sorted(by: { $0.rawValue < $1.rawValue }) {
            var pages = 0
            repeat {
                try await check()
                let diff = try await port.delta(field, since: origin, cursor: anchors[field])
                pages += 1
                guard !diff.cursor.isEmpty, !diff.more || (diff.cursor != anchors[field] && pages < 64)
                else { throw HealthFailure.incomplete }
                anchors[field] = diff.cursor
                if diff.deletion {
                    for day in range { changed[day, default: []].insert(field) }
                }
                if !rebuild {
                    for date in diff.touched where date >= start && date < today {
                        changed[clock.start(of: date), default: []].insert(field)
                    }
                }
                if !diff.more { break }
            } while true
        }
        for day in changed.keys.sorted() {
            try await check()
            let key = clock.key(day)
            guard let dirty = changed[day] else { continue }
            let fetched = try await port.readings(dirty, from: day, to: clock.shifted(day, by: 1), current: false)
            var dayRead = rebuild ? HealthReadings() : (days[key] ?? HealthReadings())
            for field in dirty { dayRead.rows[field] = fetched.rows[field] }
            days[key] = dayRead.rows.isEmpty ? nil : dayRead
        }
        since = origin
        through = clock.key(today)
        zone = timezone
        try await check()
    }
}
