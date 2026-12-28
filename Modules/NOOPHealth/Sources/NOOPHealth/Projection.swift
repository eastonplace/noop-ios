import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining

enum Projection {
    static func routes(_ record: TrainingRecord) -> [[TrainingPoint]] {
        var output: [[TrainingPoint]] = [], segment: [TrainingPoint] = []
        var last: Date?
        func finish() {
            if segment.count >= 2 { output.append(segment) }
            segment = []
        }
        for point in record.route {
            guard point.date >= record.start && point.date <= record.end,
                  last.map({ point.date > $0 }) != false,
                  (-90...90).contains(point.latitude), (-180...180).contains(point.longitude),
                  (0...100).contains(point.accuracy), point.altitude?.isFinite != false,
                  point.verticalAccuracy?.isFinite != false else {
                finish()
                continue
            }
            if let prior = segment.last,
               point.segment != prior.segment || point.date.timeIntervalSince(prior.date) > 60 { finish() }
            segment.append(point)
            last = point.date
        }
        finish()
        return output
    }

    static func pauses(_ record: TrainingRecord) -> [DateInterval] {
        let intervals = record.workingPeriods.sorted { $0.start < $1.start }
        guard !intervals.isEmpty else { return [] }
        var cursor = record.start, pauses: [DateInterval] = []
        for interval in intervals {
            guard interval.start >= cursor, interval.start < interval.end, interval.end <= record.end else { return [] }
            if cursor < interval.start { pauses.append(DateInterval(start: cursor, end: interval.start)) }
            cursor = interval.end
        }
        if cursor < record.end { pauses.append(DateInterval(start: cursor, end: record.end)) }
        return pauses
    }

    static func rate(_ samples: [SensorSample], through end: Date) -> [HealthRow] {
        // Use only one channel per minute to avoid double-counting a standard
        // measurement and the historical records received later for that minute.
        var rows: [HealthRow] = []
        var bucket = -1, priority = -1, count = 0, total = 0.0
        var first = end, last = end
        func finish() {
            guard count > 0, Double(bucket + 1) * 60 <= end.timeIntervalSince1970 else { return }
            rows.append(HealthRow(field: .heartRate, start: first, end: last, value: total / Double(count)))
        }
        for sample in samples where sample.kind == .heartRate && sample.suspect != true && (25...240).contains(sample.value) {
            let rank: Int
            switch sample.transport {
            case "historical": rank = 3
            case "realtime", "raw": rank = 2
            case "standard": rank = 1
            default: continue
            }
            let seconds = sample.timestamp.timeIntervalSince1970
            guard (1_700_000_000...4_294_967_295).contains(seconds) else { continue }
            let minute = Int(seconds / 60)
            if minute != bucket { finish(); bucket = minute; priority = -1 }
            guard rank >= priority else { continue }
            if rank > priority {
                priority = rank
                first = sample.timestamp
                count = 0
                total = 0
            }
            last = sample.timestamp
            total += sample.value
            count += 1
        }
        finish()
        return rows
    }

    /// A complete five-minute interval of clean beats, never an RMSSD substitute.
    /// Do not bridge missing data or manufacture an estimate from a summary.
    static func sdnn(_ beats: [SensorSample], wake: Date) -> HealthRow? {
        let start = wake.addingTimeInterval(-300)
        var average = 0.0, m2 = 0.0, count = 0
        var prior = start, milliseconds = 0.0
        for sample in beats where sample.timestamp >= start && sample.timestamp < wake {
            guard sample.kind == .rr, sample.suspect != true,
                  ["historical","raw","realtime","standard"].contains(sample.transport),
                  (300...2000).contains(sample.value),
                  (0...5).contains(sample.timestamp.timeIntervalSince(prior)) else { return nil }
            prior = sample.timestamp
            count += 1
            milliseconds += sample.value
            let delta = sample.value - average
            average += delta / Double(count)
            m2 += delta * (sample.value - average)
        }
        guard count > 1, wake.timeIntervalSince(prior) <= 5, (285000...315000).contains(milliseconds) else { return nil }
        let value = (m2 / Double(count - 1)).squareRoot()
        guard value.isFinite, value > 0 else { return nil }
        return HealthRow(field: .variability, start: start, end: wake, value: value)
    }

    static func signals(_ session: SourceSession, day: Date, clock: DayClock,
                        options: HealthOptions, fields: Set<HealthFeed>, now: Date) async throws -> [HealthRow] {
        let tomorrow = min(clock.shifted(day, by: 1), now)
        var result = [HealthRow]()
        if fields.contains(.heartRate), let enabled = options.starts[.heartRate] {
            var from = max(day, enabled)
            while from < tomorrow {
                let nextBlock = (floor(from.timeIntervalSince1970 / 14_400) + 1) * 14_400
                let to = min(Date(timeIntervalSince1970: nextBlock), tomorrow)
                let samples = try await session.store.samples(.heartRate, from: from, to: to, source: session.id)
                guard samples.count < 250_000 else { throw HealthFailure.incomplete }
                result += rate(samples, through: to)
                from = to
            }
        }
        guard !fields.subtracting([.heartRate]).isEmpty else { return result }
        let page = try await session.page(day, clock: clock)
        guard let summary = page.summary, summary.sourceID == session.id, summary.model.hasPrefix("noop3"),
              let night = page.mainNight, night.end <= now, night.end > night.start else { return result }
        guard !page.nights.contains(where: { saved in
            saved.end == night.end && !["noop3", "manual"].contains(saved.origin)
        }) else { return result }
        let wake = night.end
        func append(_ field: HealthFeed, _ value: Double?, range: ClosedRange<Double>) {
            if fields.contains(field), options.permits(field, at: wake), let value, range.contains(value) {
                result.append(.init(field: field, start: wake, end: wake, value: value))
            }
        }
        append(.resting, summary.restingHR.map(Double.init), range: 25...240)
        append(.respiration, summary.respiration, range: 1...80)
        append(.oxygen, summary.spo2.map { $0 / 100 }, range: 0.5...1)
        if fields.contains(.variability), options.permits(.variability, at: wake.addingTimeInterval(-300)) {
            let beats = try await session.store.scoringRR(from: wake.addingTimeInterval(-300), to: wake,
                                                          source: session.id, isWhoop5: session.isFive)
            if let value = sdnn(beats, wake: wake) { result.append(value) }
        }
        if fields.contains(.sleep), options.permits(.sleep, at: night.start) {
            var cursor = night.start
            for stage in night.stages.sorted(by: { $0.start < $1.start }) {
                guard stage.start >= cursor, stage.end <= wake, stage.start < stage.end, stage.stage != .unknown else { continue }
                result.append(.init(field: .sleep, start: stage.start, end: stage.end, value: 0, stage: stage.stage.rawValue))
                cursor = stage.end
            }
        }
        return result
    }
}
