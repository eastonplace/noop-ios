import Foundation

/// Discharge observations on one WHOOP history. Projections use only a recent, uninterrupted day.
public struct BatteryUse: Sendable {
    public static let lookback: TimeInterval = 7 * 86_400
    public static let limit = 16_384
    private static let gap: TimeInterval = 90 * 60
    private static let tolerance: TimeInterval = 30 * 60

    public struct Reading: Sendable {
        let source, transport: String
        let date: Date
        let percent, chargeFlag: Double?
        public init(source: String, transport: String, date: Date, percent: Double?, chargeFlag: Double?) {
            self.source = source
            self.transport = transport
            self.date = date
            self.percent = percent
            self.chargeFlag = chargeFlag
        }
    }

    public struct Point: Identifiable, Sendable {
        public let id: Date
        public let percent: Double
        public let charging: Bool?
        public let segment: Int
    }

    public struct Window: Sendable {
        public let start, end: Point
        public var seconds: TimeInterval { end.id.timeIntervalSince(start.id) }
        public var pointsPerDay: Int { Int(((start.percent - end.percent) * 86_400 / seconds).rounded()) }
    }

    /// Linear estimate from the last measured level and unrounded rate.
    public var remainingDays: Double? {
        guard !legacy, let recent, recent.end.percent > 0 else { return nil }
        return recent.end.percent * recent.seconds / ((recent.start.percent - recent.end.percent) * 86_400)
    }

    public let asOf: Date
    public let legacy: Bool
    public let chart: [Point]
    public let recent, previous: Window?

    /// Native 3.0 event values are whole percentages. The older store uses
    /// percentages too, including fractional points. Never infer units from magnitude.
    /// A newly linked strap can share an old history ID, so never join these feeds.
    public init?(readings: [Reading], source: String, now: Date) {
        guard !source.isEmpty, now.timeIntervalSince1970.isFinite, readings.count <= Self.limit else { return nil }
        asOf = now
        let range = now.addingTimeInterval(-Self.lookback)...now
        var records = readings.filter { $0.source == source && $0.date.timeIntervalSince1970.isFinite && range.contains($0.date) }
        let feed = records.contains { $0.transport == "event" } ? "event" : "legacy"
        legacy = feed == "legacy"
        records.removeAll { $0.transport != feed }
        records.sort { $0.date < $1.date }

        var points = [Point]()
        var segment = 0, i = 0
        var excess = 0.0
        while i < records.count {
            let row = records[i]
            i += 1
            var conflict = false
            while i < records.count, records[i].date == row.date {
                if records[i].percent != row.percent || records[i].chargeFlag != row.chargeFlag { conflict = true }
                i += 1
            }
            guard !conflict, let level = row.percent, level.isFinite, (0...100).contains(level),
                  legacy || level.rounded() == level,
                  row.chargeFlag == nil || row.chargeFlag == 0 || row.chargeFlag == 1 else {
                segment += 1
                continue
            }
            let charging = row.chargeFlag.map { $0 == 1 }
            if let prior = points.last, prior.segment == segment {
                let dt = row.date.timeIntervalSince(prior.id)
                let drop = prior.percent - level
                // Allow one point of quantization beyond a conservative 4 pt/h
                // ceiling, shared across bursts rather than reset per packet.
                excess = max(0, excess + drop - 4 * dt / 3600)
                if dt > Self.gap || charging == true || drop < 0 || excess > 1 { segment += 1 }
            }
            if points.last?.segment != segment { excess = 0 }
            points.append(Point(id: row.date, percent: level, charging: charging, segment: segment))
            if charging == true { segment += 1 }
        }
        guard let last = points.last else { return nil }
        // Chart only. Keep the last actual reading in each half-hour slot.
        // All barriers and rates above/below use the full-resolution stream.
        var display = [Point]()
        for point in points {
            if let prev = display.last,
               floor(prev.id.timeIntervalSince1970 / 1800) == floor(point.id.timeIntervalSince1970 / 1800) {
                display.removeLast()
            }
            display.append(point)
        }
        chart = display
        let fresh = last.segment == segment && now.timeIntervalSince(last.id) <= Self.gap
        let current = fresh ? Self.window(points, ending: last) : nil
        recent = current
        if let current, let prior = Self.window(points, ending: current.start),
           abs(current.seconds - prior.seconds) <= Self.tolerance {
            previous = prior
        } else { previous = nil }
    }

    /// Nearest real endpoint to 24 elapsed hours earlier. No synthetic boundary
    /// readings, calendar-day DST bias, or fallback to an older discharge cycle.
    private static func window(_ points: [Point], ending end: Point) -> Window? {
        let target = end.id.addingTimeInterval(-86_400)
        var best: Point?
        var delta = tolerance
        for point in points where point.segment == end.segment {
            let distance = abs(point.id.timeIntervalSince(target))
            // Equidistant endpoints favor the later observation.
            if distance <= delta { best = point; delta = distance }
        }
        // A lone downward step (e.g. a gauge reset) cannot establish a rate.
        guard let best, best.percent - end.percent >= 3,
              points.contains(where: {
                  $0.id > best.id && $0.id < end.id && $0.percent > end.percent && $0.percent < best.percent
              }) else { return nil }
        return Window(start: best, end: end)
    }
}
