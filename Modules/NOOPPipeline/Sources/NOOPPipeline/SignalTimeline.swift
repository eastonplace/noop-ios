import Foundation
import NOOPLogic
import NOOPStorage

public enum SignalZoom: Int, CaseIterable, Sendable {
    case day, hour, quarter, five
    public var resolution: Int {
        switch self {
        case .day: 60
        case .hour: 5
        case .quarter, .five: 1
        }
    }
    fileprivate var width: Int {
        switch self {
        case .day: Int.max
        case .hour: 3600
        case .quarter: 900
        case .five: 300
        }
    }
}

public enum StrapSignal: Int, CaseIterable, Sendable {
    case pulse, rr, motion, skin, breathing, oxygen
}

public struct SignalReading: Sendable {
    public private(set) var count = 0
    public private(set) var low = Double.infinity
    public private(set) var high = -Double.infinity
    public private(set) var values = [Double]()
    private var sum = 0.0
    public var mean: Double { sum / Double(count) }

    fileprivate mutating func add(_ value: Double, retain: Bool = false) {
        count += 1
        sum += value
        low = min(low, value)
        high = max(high, value)
        if retain { values.append(value) }
    }
}

public struct SignalTrack: Identifiable, Sendable {
    public let id: StrapSignal
    public let samples: [SignalReading?]
    public let total: SignalReading
    public let segments: [[SignalPoint]]
    public let lastIndex: Int
}

public struct SignalTimeline: Sendable {
    public let id = UUID()
    public let dayStart, dayEnd, start, end: Date
    public let zoom: SignalZoom
    public let tracks: [SignalTrack]
    public let count: Int
    public let latest: Int
    public var duration: Double { end.timeIntervalSince(start) }
    public var canGoBack: Bool { start > dayStart }
    public var canGoForward: Bool { end < dayEnd }

    /// Selections represent exact bins, including those with no observations.
    public func index(at instant: Date) -> Int {
        let offset = instant.timeIntervalSince(start)
        guard offset.isFinite else { return 0 }
        return min(count - 1, Int(min(duration, max(0, offset))) / zoom.resolution)
    }

    public func date(at index: Int) -> Date {
        start.addingTimeInterval(Double(min(count - 1, max(0, index)) * zoom.resolution))
    }
}

private struct TrackBins {
    var readings: [SignalReading?]
    var total = SignalReading()

    mutating func add(_ x: Double, at index: Int, raw: Bool = false) {
        if readings[index] == nil { readings[index] = SignalReading() }
        readings[index]?.add(x, retain: raw)
        total.add(x)
    }

    func track(_ kind: StrapSignal, from start: Date, step: Int) -> SignalTrack? {
        guard total.count > 0 else { return nil }
        var points = [SignalPoint]()
        var latest = 0
        for (i, reading) in readings.enumerated() {
            guard let reading else { continue }
            points.append(.init(start.addingTimeInterval(Double(i * step)), reading.mean))
            latest = i
        }
        // Published geometry is immutable. Scrubbing never rescans or resamples.
        let segments = SignalSeries(points).segments(columns: 480, gap: Double(step))
        return SignalTrack(id: kind, samples: readings, total: total, segments: segments, lastIndex: latest)
    }
}

public extension SourceSession {
    /// Read just the selected civil day and never the still-future part of it.
    /// No external daily summaries, profile estimates, or uncalibrated channels.
    func signalTimeline(on day: Date, clock: DayClock, zoom: SignalZoom,
                        focus: Date? = nil, now: Date = Date()) async throws -> SignalTimeline {
        let allowed = 0.0...32_503_680_000
        guard allowed.contains(day.timeIntervalSince1970), allowed.contains(now.timeIntervalSince1970),
              focus.map({ allowed.contains($0.timeIntervalSince1970) }) ?? true else {
            throw StorageError.invalid("signal date")
        }
        let midnight = clock.start(of: day)
        let until = min(now, clock.shifted(midnight, by: 1))
        let duration = until.timeIntervalSince(midnight)
        guard midnight.timeIntervalSince1970 >= 0, duration > 0, duration <= 26 * 3600 else {
            throw StorageError.invalid("signal day")
        }
        let step = zoom.resolution
        let width = min(Double(zoom.width), duration)
        let desired = (focus ?? until).timeIntervalSince(midnight) - width / 2
        let offset = desired >= duration - width ? ceil((duration - width) / Double(step)) * Double(step) :
            floor(max(0, desired) / Double(step)) * Double(step)
        let start = midnight.addingTimeInterval(offset)
        let end = min(until, start.addingTimeInterval(width))
        let count = Int(ceil(end.timeIntervalSince(start) / Double(step)))
        try await check()
        guard source.brand.uppercased() == "WHOOP", ["liveBLE", "historyBLE"].contains(source.kind),
              source.id != "apple-health", !source.id.hasSuffix("-noop"),
              try await store.activeSource() == source else { throw StorageError.staleSource }
        let legacy = try await store.hasLegacySource(id)
        var bins = StrapSignal.allCases.map { _ in TrackBins(readings: Array(repeating: nil, count: count)) }
        var cursor = start
        while cursor < end {
            try await check()
            let stop = min(end, cursor.addingTimeInterval(4 * 3600))
            var stream = InputStream(day: cursor)
            // Optical pulse is a fallback for seconds without a strap HR event.
            // Only a single prior gravity vector may cross a viewport boundary.
            for kind in [SampleKind.optical, .heartRate, .worn, .gravity, .motion, .skinTemperature, .respiration, .spo2] {
                try Task.checkCancellation()
                let lower = kind == .gravity ? max(midnight, cursor.addingTimeInterval(-1)) : cursor
                let rows = try await store.samples(kind, from: lower, to: stop, source: id, limit: 100_000)
                guard rows.count < 100_000 else { throw StorageError.invalid("signal density") }
                stream.append(rows.compactMap { row -> SensorSample? in
                    guard validSignalSource(row, legacy: legacy) else { return nil }
                    if kind == .motion && row.value < 0 { return nil }
                    if kind == .optical {
                        return .init(.heartRate, at: row.timestamp, value: row.value, transport: "optical")
                    }
                    return row
                })
            }
            // Select one RR transport per second for inspection. Choosing one
            // across the whole range would hide standard beats on zoom-out.
            let rows = try await store.samples(.rr, from: cursor, to: stop, source: id, limit: 100_000)
            guard rows.count < 100_000 else { throw StorageError.invalid("beat density") }
            var beats = [SensorSample]()
            var last = -1, first = 0, priority = 0
            for row in rows where validSignalSource(row, legacy: legacy) && (300...2000).contains(row.value) {
                let t = Int(row.timestamp.timeIntervalSince1970)
                let rank = row.transport.contains("historical") ? 3 : row.transport.contains("realtime") ? 2 : 1
                if last != t { first = beats.count; last = t; priority = rank }
                if rank < priority { continue }
                if rank > priority {
                    beats.removeLast(beats.count - first)
                    priority = rank
                }
                if let prior = beats.last, prior.timestamp == row.timestamp && prior.ordinal == row.ordinal { continue }
                beats.append(row)
            }
            let samples = try stream.finish(beats: beats)
            for (i, sample) in samples.enumerated() where sample.at >= cursor && sample.at < stop {
                if i.isMultiple(of: 2048) { try Task.checkCancellation() }
                let slot = Int(sample.at.timeIntervalSince(start)) / step
                if let bpm = sample.heartRate { bins[StrapSignal.pulse.rawValue].add(bpm, at: slot) }
                if let rr = sample.rrMilliseconds, (300...2000).contains(rr) {
                    bins[StrapSignal.rr.rawValue].add(rr, at: slot, raw: step == 1)
                }
                if let value = sample.motion { bins[StrapSignal.motion.rawValue].add(value, at: slot) }
                if let value = sample.skinTemperature, (20...42).contains(value) { bins[StrapSignal.skin.rawValue].add(value, at: slot) }
                if let value = sample.respiratoryRate, (4...40).contains(value) { bins[StrapSignal.breathing.rawValue].add(value, at: slot) }
                if let value = sample.oxygen, (50...100).contains(value) { bins[StrapSignal.oxygen.rawValue].add(value, at: slot) }
            }
            cursor = stop
        }
        let tracks = StrapSignal.allCases.compactMap { bins[$0.rawValue].track($0, from: start, step: step) }
        try await check()
        return SignalTimeline(dayStart: midnight, dayEnd: until, start: start, end: end, zoom: zoom, tracks: tracks,
                              count: count, latest: tracks.map(\.lastIndex).max() ?? (count - 1))
    }

    internal func validSignalSource(_ row: SensorSample, legacy: Bool) -> Bool {
        guard row.suspect != true else { return false }
        switch row.transport {
        case "historical", "standard", "realtime", "raw": return true
        case "event": return row.kind == .worn
        case "legacy": return legacy
        case "whoop4_historical", "whoop4_realtime", "whoop4_standard_2a37": return !isFive
        case "whoop5_historical", "whoop5_realtime", "whoop5_standard_2a37": return isFive
        #if targetEnvironment(simulator)
        case "simulator": return true
        #endif
        default: return false
        }
    }
}
