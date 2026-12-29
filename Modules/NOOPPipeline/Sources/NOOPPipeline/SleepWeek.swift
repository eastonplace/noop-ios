import Foundation
import NOOPLogic
import NOOPStorage

/// Each slot represents a wake day, including unrecorded days. Compare local
/// clock times while retaining elapsed minutes across changes in UTC offset.
public struct SleepWeek: Sendable {
    public struct Night: Identifiable, Sendable {
        public let id: String
        public let day: Date
        public let bed: Int?
        public let wake: Int?
        public let asleep: Double?
        public let debt: Double?
        public let inBed: Double?
    }

    public let nights: [Night]
    public let averageBed: Double?
    public let averageWake: Double?
    public let averageAsleep: Double?

    public static func load(session: SourceSession, page: DayPage, ending date: Date, clock: DayClock) async throws -> Self {
        let from = clock.shifted(clock.start(of: date), by: -7)
        try await session.check()
        let hidden = try await session.store.blobIDs(namespace: "sleep.dismissed", source: session.id,
                                                     after: clock.key(from), limit: 7)
        // A single bounded read includes corrected times and legacy nights
        // without scanning sensor data or opening seven daily dashboards.
        let records = try await session.store.sleep(from: from.addingTimeInterval(-86_400),
                                                     to: clock.shifted(date, by: 3), source: session.id)
        try Task.checkCancellation()
        try await session.check()
        return SleepWeek(page: page, ending: date, clock: clock, records: records, hidden: Set(hidden))
    }

    init(page: DayPage, ending date: Date, clock: DayClock, records: [StoredSleep], hidden: Set<String>) {
        let days = (-6...0).map { clock.shifted(clock.start(of: date), by: $0) }
        let rows = Dictionary(page.days.map { ($0.day, $0) }, uniquingKeysWith: { _, last in last })
        let keys = days.map(clock.key)
        let zones = keys.map { key in rows[key]?.timeZoneID.flatMap(TimeZone.init(identifier:)).map(DayClock.init) ?? clock }
        var byDay: [String: [StoredSleep]] = [:]
        for record in records where record.origin != "nap" && record.validStart != nil {
            // Around travel, two civil days can touch the same absolute wake.
            // A saved match takes priority. Never use one window twice.
            let matches = keys.indices.filter { zones[$0].key(record.end) == keys[$0] }
            let owner = matches.first {
                let metrics = rows[keys[$0]]?.metrics
                return metrics?["wake"] == record.end.timeIntervalSince1970 ||
                    metrics?["bedtime"] == record.start.timeIntervalSince1970
            } ?? matches.first { rows[keys[$0]]?.timeZoneID != nil } ?? matches.first
            if let owner { byDay[keys[owner], default: []].append(record) }
        }

        nights = days.indices.map { i in
            let key = keys[i], day = days[i], zone = zones[i]
            let empty = Night(id: key, day: day, bed: nil, wake: nil, asleep: nil, debt: nil, inBed: nil)
            guard !hidden.contains(key), !(key == page.key && page.sleepDismissed) else { return empty }
            let row = rows[key]
            let debt = row?.read(.sleepDebt).flatMap { (0...100_000).contains($0) ? $0 : nil }
            let current = key == page.key
            let source = current ? page : DayPage(key: key, days: row.map { [$0] } ?? [], nights: byDay[key] ?? [])
            let night = source.mainNight
            var bed = night?.start, wake = night?.end
            if !current, night == nil, let start = row?.metrics["bedtime"], let end = row?.metrics["wake"],
               abs(end - day.timeIntervalSince1970) < 2 * 86_400, (3600...86400).contains(end - start) {
                bed = Date(timeIntervalSince1970: start)
                wake = Date(timeIntervalSince1970: end)
            }
            guard let bed, let wake, (3600...86400).contains(wake.timeIntervalSince(bed)), zone.key(wake) == key else {
                return Night(id: key, day: day, bed: nil, wake: nil, asleep: nil, debt: debt, inBed: nil)
            }
            let start = zone.minute(bed) - (zone.key(bed) == key ? 0 : 1440)
            let end = zone.minute(wake)
            guard end > start else { return empty }
            let duration = wake.timeIntervalSince(bed) / 60
            let saved = row?.metrics["bedtime"] == bed.timeIntervalSince1970 &&
                row?.metrics["wake"] == wake.timeIntervalSince1970 ? row?.totalSleepMin : nil
            let asleep = night?.asleepMinutes ?? source.importedSleepTotals?.asleepMinutes ?? saved
            return Night(id: key, day: day, bed: start, wake: end,
                         asleep: asleep.flatMap { (0...duration).contains($0) ? $0 : nil }, debt: debt, inBed: duration)
        }
        func mean(_ values: [Double]) -> Double? {
            values.count >= 4 ? values.reduce(0, +) / Double(values.count) : nil
        }
        averageBed = mean(nights.compactMap { $0.bed.map(Double.init) })
        averageWake = mean(nights.compactMap { $0.wake.map(Double.init) })
        averageAsleep = mean(nights.compactMap(\.asleep))
    }
}
