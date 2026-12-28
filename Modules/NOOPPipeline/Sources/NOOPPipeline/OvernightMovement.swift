import Foundation
import NOOPStorage

/// A purely visual series on the selected night's elapsed-time axis. Each
/// 30-second slot is either observed or absent. Never a sleep classification.
public struct OvernightMovement: Sendable, Equatable {
    public let start, end: Date
    public let relative: [Double?]
    public let peak: Date
    public let observed: Int

    init?(start: Date, end: Date, readings: [Double?]) {
        let duration = end.timeIntervalSince(start)
        guard duration > 30, duration <= 36 * 3600, readings.count == Int(ceil(duration / 30)) else { return nil }
        var count = 0, index = 0
        var largest = 0.0
        for (i, value) in readings.enumerated() {
            guard let value else { continue }
            guard value.isFinite, value >= 0 else { return nil }
            count += 1
            if value > largest { largest = value; index = i }
        }
        guard count >= 2, largest > 0 else { return nil }
        self.start = start
        self.end = end
        peak = start.addingTimeInterval(Double(index * 30))
        observed = count
        relative = readings.map { $0.map { $0 / largest } }
    }

    /// v62 sums gravity changes in 30 s slots. Zero can also mean the
    /// original detector had no samples. Never interpret that as stillness.
    static func persisted(_ row: StoredSleep) -> Self? {
        guard !row.userEdited, row.adjustedStart == nil, let json = row.motionJSON,
              json.utf8.count <= 128 * 1024,
              let values = try? JSONDecoder().decode([Double].self, from: Data(json.utf8)) else { return nil }
        return Self(start: row.start, end: row.end, readings: values.map { $0 == 0 ? nil : $0 })
    }
}

private struct MovementBin {
    var total = 0.0
    var count = 0
    mutating func add(_ value: Double) { total += value; count += 1 }
    // Compare rates within a feed. A denser cadence alone should not make a spike.
    var value: Double? { count >= 2 ? total / Double(count) : nil }
}

public extension SourceSession {
    /// Read only the displayed night. A stored series avoids paging raw signals.
    /// Otherwise prefer the strap's movement channel, falling back to gravity
    /// differences. Never splice those two scales into the same trace.
    func overnightMovement(from start: Date, to end: Date) async throws -> OvernightMovement? {
        let duration = end.timeIntervalSince(start)
        guard duration > 30, duration <= 36 * 3600, start.timeIntervalSince1970 >= 0,
              end.timeIntervalSince1970 <= 32_503_680_000 else { return nil }
        let legacy = try await verifyReviewSource()
        guard id != "apple-health", !id.hasSuffix("-noop"),
              legacy || (source.kind == "liveBLE" && source.peripheralID != nil) else { return nil }
        let nights = try await store.sleep(from: start, to: end, source: id, limit: 32)
        if let row = nights.first(where: { $0.start == start && $0.end == end }),
           row.origin == "noop3" || (legacy && [id, id + "-noop", "my-whoop", "my-whoop-noop"].contains(row.origin)),
           let saved = OvernightMovement.persisted(row) {
            try await check()
            return saved
        }
        for kind in [SampleKind.motion, .gravity] {
            try Task.checkCancellation()
            guard try await !store.samples(kind, from: start, to: end, source: id, limit: 1).isEmpty else { continue }
            let values = try await movementBins(kind, from: start, to: end, legacy: legacy)
            if let motion = OvernightMovement(start: start, end: end, readings: values) {
                try await check()
                return motion
            }
        }
        try await check()
        return nil
    }

    private func movementBins(_ kind: SampleKind, from start: Date, to end: Date,
                              legacy: Bool) async throws -> [Double?] {
        var bins = Array(repeating: MovementBin(), count: Int(ceil(end.timeIntervalSince(start) / 30)))
        var prior: SIMD3<Double>?
        var lastSecond = -2
        var worn = true
        func observeWear(_ event: SensorSample) {
            guard event.transport != "simulator", validSignalSource(event, legacy: false) else { return }
            if event.value == 0 { worn = false; prior = nil }
            if event.value == 1 { worn = true }
        }
        var cursor = start
        while cursor < end {
            try await check()
            let stop = min(end, cursor.addingTimeInterval(7200))
            let limit = 32_768
            let rows = try await store.samples(kind, from: cursor, to: stop, source: id, limit: limit)
            let events = try await store.samples(.worn, from: cursor, to: stop, source: id, limit: limit)
            guard rows.count < limit, events.count < limit else { throw StorageError.invalid("movement density") }
            var next = 0
            for row in rows {
                while next < events.count, events[next].timestamp <= row.timestamp {
                    observeWear(events[next])
                    next += 1
                }
                guard worn, row.transport != "simulator",
                      validSignalSource(row, legacy: legacy && kind == .gravity) else { continue }
                let elapsed = row.timestamp.timeIntervalSince(start)
                let second = Int(elapsed)
                guard second > lastSecond else { continue }
                let slot = second / 30
                if kind == .motion {
                    guard (0...8).contains(row.value) else { continue }
                    bins[slot].add(row.value)
                } else {
                    guard let y = row.secondary, let z = row.tertiary else { continue }
                    let vector = SIMD3(row.value, y, z)
                    guard (0.25...2.25).contains((vector * vector).sum()) else { continue }
                    if let prior, second == lastSecond + 1 {
                        let delta = vector - prior
                        bins[slot].add((delta * delta).sum().squareRoot())
                    }
                    prior = vector
                }
                lastSecond = second
            }
            for event in events.dropFirst(next) { observeWear(event) }
            cursor = stop
        }
        return bins.map(\.value)
    }
}
