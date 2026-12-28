import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining

@MainActor
struct Exporter {
    let session: SourceSession
    let port: any HealthPort
    let clock: DayClock
    let options: HealthOptions
    let authorized: Set<HealthFeed>
    let now: Date
    let check: Fence

    let scope: HealthScope

    func workouts() async throws -> Int {
        guard options.enabled.contains(.workout) else { return 0 }
        var cursor = "", remaining = 0
        repeat {
            try await check()
            let jobs = try await session.store.blobIDs(namespace: "health.export", source: session.id,
                                                       after: cursor, limit: 64)
            guard let last = jobs.last else { break }
            cursor = last
            for key in jobs {
                try await check()
                do {
                    let revision = try await session.store.editRevision(source: session.id)
                    guard let data = try await session.data(in: "health.export", for: key),
                          let id = UUID(uuidString: key),
                          let record = try await session.loadRecorded(id),
                          try JSONDecoder().decode(Date.self, from: data) == record.end,
                          record.start < record.end, record.end <= now else { throw HealthFailure.invalid }
                    if record.eligibleForSensorAnalysis && options.permits(.workout, at: record.start) {
                        guard authorized.contains(.workout) else { throw HealthFailure.permissions }
                        let extras = HealthFeed.additions.filter { options.permits($0, at: record.start) }
                        let route = extras.contains(.route) ? Projection.routes(record) : []
                        try await check()
                        let current: Fence = {
                            try await self.check()
                            guard try await self.session.data(in: "health.export", for: key) == data,
                                  try await self.session.store.editRevision(source: self.session.id) == revision else {
                                throw HealthFailure.session
                            }
                        }
                        try await current()
                        try await port.workout(record, key: scope.workoutPrefix + key,
                                               extras: extras, segments: route, check: current)
                    }
                    // Retire unscoped legacy reviews and pre-consent jobs locally.
                    try await check()
                    let remove = BlobChange(namespace: "health.export", id: key, data: nil)
                    if try await !session.store.compareAndSet(remove, expected: data, for: session.token) { remaining += 1 }
                } catch {
                    try await check()
                    remaining += 1
                }
            }
            if jobs.count < 64 { break }
        } while true
        return remaining
    }

    private struct Receipt: Codable, Sendable {
        let digest: String
        let revision: Int
        var identities: String?
    }

    func signals() async throws -> [String: Set<HealthFeed>] {
        let fields = authorized.intersection(HealthFeed.signals)
        guard !fields.isEmpty else { return [:] }
        var held = [String: Set<HealthFeed>]()
        let today = clock.start(of: now)
        let revision = try await session.store.editRevision(source: session.id)
        let scanned = try await session.load(Int64.self, in: "health.sent", for: "reviewedRevision")
        let watermark = try await session.load(Date.self, in: "health.sent", for: "through")
        let days = watermark.map { clock.calendar.dateComponents([.day], from: clock.start(of: $0), to: today).day ?? 1 }
        let recent = min(13, max(1, (days ?? 13) + 1))
        let depth = scanned == revision ? recent : 13
        let earliest = fields.compactMap { options.starts[$0] }.min() ?? now
        for offset in (-depth)...0 {
            let day = clock.shifted(today, by: offset)
            guard clock.shifted(day, by: 1) > earliest else { continue }
            try await check()
            // Older edit checks need only sleep and wake summaries. Avoid
            // rescanning up to two weeks of raw pulse for a single edit.
            let wanted = offset < -recent ? fields.subtracting([.heartRate]) : fields
            guard !wanted.isEmpty else { continue }
            let rows = try await Projection.signals(session, day: day, clock: clock,
                                                    options: options, fields: wanted, now: now)
            for field in wanted {
                let values = rows.filter { $0.field == field }
                let key = clock.key(day) + "." + field.rawValue
                if field == .heartRate {
                    let hours = Dictionary(grouping: values) { Int($0.start.timeIntervalSince1970 / 3600) }
                    for hour in hours.keys.sorted() {
                        _ = try await deliver(hours[hour] ?? [], id: key + "." + String(hour), revision: revision)
                    }
                } else {
                    if try await !deliver(values, id: key, revision: revision) {
                        held[clock.key(day), default: []].insert(field)
                    }
                }
            }
        }
        try await check()
        try await session.save(now, in: "health.sent", for: "through")
        if held.isEmpty, revision != scanned {
            try await session.save(revision, in: "health.sent", for: "reviewedRevision")
        }
        return held
    }

    private func deliver(_ rows: [HealthRow], id: String, revision: Int64) async throws -> Bool {
        let prior = try await session.load(Receipt.self, in: "health.sent", for: id)
        guard !rows.isEmpty else { return prior == nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let digest = try encoder.encode(rows).contentID
        guard digest != prior?.digest else { return true }
        let identities = try encoder.encode(rows.map { $0.key(scope.prefix) }).contentID
        // Changed boundaries would insert overlapping Apple Health records.
        // Never remove old entries or emit a second night automatically.
        if rows.first?.field != .heartRate, let prior, prior.identities != identities { return false }
        let receipt = Receipt(digest: digest, revision: (prior?.revision ?? 0) + 1, identities: identities)
        let unchanged: Fence = {
            try await self.check()
            guard try await self.session.store.editRevision(source: self.session.id) == revision else {
                throw HealthFailure.session
            }
        }
        for i in stride(from: 0, to: rows.count, by: 200) {
            let batch = Array(rows[i..<min(i + 200, rows.count)])
            try await unchanged()
            try await port.save(batch, prefix: scope.prefix, revision: receipt.revision, check: unchanged)
        }
        try await check()
        try await session.save(receipt, in: "health.sent", for: id)
        return true
    }
}
