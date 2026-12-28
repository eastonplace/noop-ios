import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage

struct PaceResult: Codable, Equatable, Sendable, Identifiable {
    let pace: Double
    let amplitude: Double?
    let rmssd: Double?
    let count: Int
    let cycles: Int
    var id: Double { pace }
}

struct Calibration: Codable, Equatable, Sendable {
    let pace: Double
    let date: Date
}

struct BreathEvidence: Codable, Equatable, Sendable {
    let intervals: Int
    let windows: Int
    let heartCount: Int
    let heartLow, heartHigh: Double?
}

struct BreathRecord: Identifiable, Codable, Sendable, Equatable {
    let id: UUID
    let title: String
    let start: Date
    let seconds: Double
    let breaths: Int
    let endedEarly: Bool
    let heart: [SignalPoint]
    let rmssd: Double?
    let curve: [PaceResult]
    let calibration: Calibration?
    var evidence: BreathEvidence?
    var delta: Int? {
        guard let first = heart.first, let last = heart.last, last.at.timeIntervalSince(first.at) >= 5 else { return nil }
        return Int((last.value - first.value).rounded())
    }
    var storageKey: String {
        let stamp = Int64.max - Int64(start.timeIntervalSince1970 * 1000)
        return "r.\(stamp).\(id.uuidString)"
    }
}

struct BreathRun: Sendable {
    let plan: Plan
    let id = UUID()
    let start: Date
    var windows: [DateInterval] = []
    private(set) var heart: [SignalPoint] = []
    private(set) var heartCount = 0
    private(set) var heartLow: Double?
    private(set) var heartHigh: Double?

    mutating func observe(_ point: SignalPoint) {
        guard point.at >= start, point.at > heart.last?.at ?? .distantPast, point.value.isFinite else { return }
        heartCount += 1
        heartLow = min(heartLow ?? point.value, point.value)
        heartHigh = max(heartHigh ?? point.value, point.value)
        if heart.count >= 600 {
            // Reduce older chart points in place and preserve full-run extrema separately.
            for index in 0..<300 { heart[index] = heart[index * 2] }
            heart.removeLast(300)
        }
        heart.append(point)
    }
}

enum BreathingAnalysis {
    struct Beat: Sendable {
        let at: Double
        let ms: Double
    }

    static func rmssd(_ values: [Beat]) -> Double? {
        var prior: Double?, numbers: [Double] = []
        for beat in values {
            if let prior, beat.at - prior > 3 { numbers.append(0) }
            numbers.append(beat.ms)
            prior = beat.at
        }
        return BeatAnalysis.rmssd(milliseconds: numbers)
    }

    /// Skip the first 30 seconds of each pace. Measure peak-to-trough heart
    /// rate only across cycles with samples spanning most of the breath.
    static func score(_ pace: Double, values: [Beat]) -> PaceResult {
        let period = 60 / pace
        var cycles: [Int: [Beat]] = [:], cleanCount = 0
        let pauses = Set(values.compactMap { beat -> Int? in
            guard beat.at >= 30, beat.at < 120, beat.ms == 0 else { return nil }
            return Int((beat.at - 30) / period)
        })
        let steady = values.filter { $0.at >= 30 && $0.at < 120 && (300...2000).contains($0.ms) }
        for (i, beat) in steady.enumerated() {
            let local = steady[max(0,i - 2)...min(steady.count - 1,i + 2)].map(\.ms).sorted()
            let median = local[local.count / 2]
            guard abs(beat.ms - median) <= median * 0.2 else { continue }
            cleanCount += 1
            cycles[Int((beat.at - 30) / period), default: []].append(beat)
        }
        var amplitudes: [Double] = []
        for index in cycles.keys.sorted() {
            guard !pauses.contains(index), let cycle = cycles[index], cycle.count >= 3,
                  zip(cycle, cycle.dropFirst()).allSatisfy({ $1.at - $0.at <= 3 }),
                  let first = cycle.first, let last = cycle.last,
                  last.at - first.at >= 0.65 * period else { continue }
            let intervals = cycle.map(\.ms)
            if let low = intervals.min(), let high = intervals.max() {
                amplitudes.append(60000 / low - 60000 / high)
            }
        }
        let reliable = cleanCount >= 20 && amplitudes.count >= 3
        return PaceResult(pace: pace, amplitude: reliable ? amplitudes.reduce(0,+) / Double(amplitudes.count) : nil,
                          rmssd: rmssd(values.filter { $0.at >= 30 && $0.at < 120 }),
                          count: cleanCount, cycles: amplitudes.count)
    }

    static func winner(_ curve: [PaceResult]) -> Double? {
        let valid = curve.filter { ($0.amplitude ?? 0) > 0 }
        guard valid.count >= 3 else { return nil }
        return valid.max { a, b in
            if a.amplitude != b.amplitude { return (a.amplitude ?? 0) < (b.amplitude ?? 0) }
            if a.rmssd != b.rmssd { return (a.rmssd ?? 0) < (b.rmssd ?? 0) }
            return a.pace > b.pace
        }?.pace
    }

    static func record(_ run: BreathRun, beats: [Beat], elapsed: Double, at date: Date) -> BreathRecord {
        let plan = run.plan
        let curve = plan.paces.enumerated().map { i, pace in
            let offset = Double(i * 120)
            let slice = beats.compactMap { beat -> Beat? in
                guard beat.at >= offset && beat.at < offset + 120 else { return nil }
                return Beat(at: beat.at - offset, ms: beat.ms)
            }
            return score(pace, values: slice)
        }
        let interrupted = plan.limit.map { elapsed < $0 } ?? false
        let calibration = (interrupted ? nil : winner(curve)).map { Calibration(pace: $0, date: date) }
        let count = plan.mode == .calm ? 0 : plan.position(elapsed).breaths
        return BreathRecord(id: run.id, title: plan.title, start: run.start, seconds: elapsed, breaths: count,
                            endedEarly: interrupted, heart: run.heart, rmssd: rmssd(beats),
                            curve: curve, calibration: calibration,
                            evidence: BreathEvidence(intervals: beats.lazy.filter { (300...2000).contains($0.ms) }.count,
                                                     windows: run.windows.count, heartCount: run.heartCount,
                                                     heartLow: run.heartLow, heartHigh: run.heartHigh))
    }
}

struct BreathLedger: Sendable {
    let session: SourceSession

    func read(after key: String = "") async throws -> [BreathRecord] {
        let keys = try await session.store.blobIDs(namespace: "breathe", source: session.id, after: key, limit: 16)
        var history: [BreathRecord] = []
        for name in keys where name.hasPrefix("r.") {
            guard let row = try await session.load(BreathRecord.self, in: "breathe", for: name),
                  row.heart.count <= 600, row.heart.allSatisfy({ (1...255).contains($0.value) }),
                  row.start.timeIntervalSince1970 > 0, row.start.timeIntervalSince1970 < 4_300_000_000,
                  row.storageKey == name, (0...4_300_000_000).contains(row.seconds) else { continue }
            history.append(row)
        }
        try await session.check()
        return history
    }

    func pace() async throws -> Calibration? {
        let lock: Calibration?
        if let measured = try await session.load(Calibration.self, in: "breathe", for: "z.pace") {
            lock = measured
        } else {
            guard session.store.legacyUpgrade != nil, try await originalLibrary() else { return nil }
            lock = try await session.load(LegacyPaceChoice.self, in: "breathe", for: LegacyPaceChoice.key)?.accepted
        }
        guard let lock, (4.5...7).contains(lock.pace) else { return nil }
        return lock
    }

    func rolling(since start: Date, now: Date) async throws -> Double? {
        let latest = try await session.store.latestSamples(.rr, source: session.id, limit: 300)
        try await session.check()
        let window = latest.filter {
            $0.timestamp >= max(start, now.addingTimeInterval(-60)) && $0.timestamp <= now && $0.suspect != true
        }
        let groups = Dictionary(grouping: window, by: \.transport)
        guard let group = ["historical", "realtime", "standard", "raw"].compactMap({ groups[$0] }).first(where: {
            $0.count >= 20 && ($0.last.map { now.timeIntervalSince($0.timestamp) <= 5 } ?? false)
        }) else { return nil }
        return BreathingAnalysis.rmssd(group.map { .init(at: $0.timestamp.timeIntervalSince(start), ms: $0.value) })
    }

    func finish(_ run: BreathRun, seconds: Double, now: Date) async throws -> BreathRecord {
        var offset = 0.0, beats: [BreathingAnalysis.Beat] = []
        for window in run.windows where window.duration > 0 {
            var start = window.start
            while start < window.end {
                let end = min(window.end, start.addingTimeInterval(3600))
                let samples = try await session.store.scoringRR(from: start, to: end, source: session.id, isWhoop5: session.isFive)
                for row in samples {
                    beats.append(.init(at: offset + row.timestamp.timeIntervalSince(window.start), ms: row.value))
                }
                start = end
            }
            offset += window.duration
            // Do not treat two beats separated by a pause as adjacent.
            beats.append(.init(at: offset, ms: 0))
        }
        let result = BreathingAnalysis.record(run, beats: beats, elapsed: seconds, at: now)
        let encoder = JSONEncoder()
        var changes = [BlobChange(namespace: "breathe", id: result.storageKey, data: try encoder.encode(result))]
        if let pace = result.calibration {
            changes.append(.init(namespace: "breathe", id: "z.pace", data: try encoder.encode(pace)))
        }
        try await session.store.putBlobs(changes, for: session.token)
        return result
    }
}
