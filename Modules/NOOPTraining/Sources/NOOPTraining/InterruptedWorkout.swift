import Foundation

/// v2 used global defaults, so this can only suggest an editable time window.
/// Never hydrate another source's route or measurements, or resume a sensor.
struct InterruptedWorkout: Sendable, Equatable {
    let id: UUID
    let sport: String
    let start, end: Date
    var breaks: [DateInterval]

    private struct Metadata: Decodable {
        let sessionID: UUID
        let version, startSec: Int
        let sport: String
        let tailSample: Tail?
        struct Tail: Decodable { let ts: Int }
    }

    private struct PauseState: Decodable {
        let sessionID: UUID
        let ledger: Ledger
        struct Ledger: Decodable {
            let openSince: Double?
            let intervals: [Interval]?
        }
        struct Interval: Decodable { let start, end: Double }
    }

    static func proposal(in defaults: UserDefaults, now: Date, index: TrainingIndex) -> Self? {
        let decoder = JSONDecoder()
        guard let data = defaults.data(forKey: "noop.activeWorkout.v2.metadata"), data.count < 256 * 1024,
            let metadata = try? decoder.decode(Metadata.self, from: data),
            (3...5).contains(metadata.version), metadata.sessionID != index.reviewedLegacyID
        else { return nil }
        let sport = metadata.sport.trimmingCharacters(in: .whitespacesAndNewlines)
        let start = Date(timeIntervalSince1970: Double(metadata.startSec))
        guard (1...86_400).contains(now.timeIntervalSince(start)), (1...80).contains(sport.count),
            !sport.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else { return nil }
        var end = metadata.tailSample.map { Date(timeIntervalSince1970: Double($0.ts)) } ?? now
        var pauses = [DateInterval]()
        if let data = defaults.data(forKey: "noop.activeWorkout.pause") {
            guard data.count < 256 * 1024, let saved = try? decoder.decode(PauseState.self, from: data) else {
                return nil
            }
            if saved.sessionID == metadata.sessionID {
                if let open = saved.ledger.openSince { end = Date(timeIntervalSince1970: open) }
                for item in saved.ledger.intervals ?? [] {
                    let a = Date(timeIntervalSince1970: item.start)
                    let b = Date(timeIntervalSince1970: item.end)
                    guard a >= (pauses.last?.end ?? start), b > a, b <= end else { return nil }
                    pauses.append(DateInterval(start: a, end: b))
                }
            }
        }
        let value = Self(id: metadata.sessionID, sport: sport, start: start, end: end, breaks: pauses)
        return value.workingPeriods(start: start, end: end, now: now, index: index) == nil ? nil : value
    }

    func workingPeriods(start: Date, end: Date, now: Date, index: TrainingIndex) -> [DateInterval]? {
        guard end <= now, (1...86_400).contains(end.timeIntervalSince(start)),
            now.timeIntervalSince(self.start) <= 86_400,
            index.reviewedLegacyID != id,
            !index.summaries.contains(where: { $0.id == id || ($0.start < end && $0.end > start) })
        else { return nil }
        var cursor = start
        var periods = [DateInterval]()
        for pause in breaks where pause.start < end && pause.end > start {
            if cursor < pause.start { periods.append(DateInterval(start: cursor, end: pause.start)) }
            cursor = pause.end
        }
        if cursor < end { periods.append(DateInterval(start: cursor, end: end)) }
        guard let last = periods.last, last.end == end else { return nil }
        return periods
    }
}
