import Foundation
import NOOPLogic
import NOOPPipeline

struct ClockEstimate: Equatable, Sendable {
    let peak, amplitude, center: Double
    let days: Int
    var wake: Double { Self.wrap(peak - 9.5) }

    static func wrap(_ hour: Double) -> Double { hour - floor(hour / 24) * 24 }
    static func offset(from start: Double, to end: Double) -> Double { wrap(end - start + 12) - 12 }

    struct Reading: Sendable {
        let day: String
        let hour, bpm: Double
    }

    /// Project onto centered cosine and sine columns. Centering keeps the
    /// intercept independent when some local hours have fewer observations.
    static func fit(_ readings: [Reading]) -> Self? {
        let valid = readings.filter { (0..<24).contains($0.hour) && (25...240).contains($0.bpm) }
        let groups = Dictionary(grouping: valid, by: \.day)
        let complete = groups.filter { _, observations in
            let hours = Set(observations.map { Int($0.hour) })
            return hours.count >= 12 && Set(hours.map { $0 / 6 }).count == 4
        }
        guard complete.count >= 7 else { return nil }
        let points = valid.filter { complete[$0.day] != nil }.map { item in
            let theta = item.hour * .pi / 12
            return SIMD3(cos(theta),sin(theta),item.bpm)
        }
        let mean = points.reduce(.zero, +) / Double(points.count)
        var xx = 0.0, xy = 0.0, yy = 0.0, xz = 0.0, yz = 0.0
        for point in points {
            let p = point - mean
            xx += p.x * p.x
            yy += p.y * p.y
            xy += p.x * p.y
            xz += p.x * p.z
            yz += p.y * p.z
        }
        let det = xx * yy - xy * xy
        guard det > 1e-8 else { return nil }
        let x = (xz * yy - yz * xy) / det, y = (yz * xx - xz * xy) / det
        let amplitude = hypot(x,y), center = mean.z - mean.x * x - mean.y * y
        guard center > 0, amplitude >= 4.5 || amplitude >= 0.10 * center else { return nil }
        return Self(peak: wrap(atan2(y,x) * 12 / .pi), amplitude: amplitude, center: center, days: complete.count)
    }

    static func load(_ session: SourceSession, before date: Date, clock: DayClock) async throws -> Self? {
        let end = clock.start(of: date), start = clock.shifted(end, by: -14)
        var readings: [Reading] = []
        for offset in 0..<14 {
            try await session.check()
            let a = clock.shifted(start, by: offset), b = clock.shifted(start, by: offset + 1)
            let bins = try await session.store.buckets(.heartRate, from: a, to: b, interval: 3600, source: session.id)
            for bin in bins where bin.count >= 120 {
                let midpoint = bin.start.addingTimeInterval(bin.end.timeIntervalSince(bin.start) / 2)
                readings.append(.init(day: clock.key(a), hour: Double(clock.minute(midpoint)) / 60, bpm: bin.mean))
            }
        }
        try await session.check()
        return fit(readings)
    }

    static func typicalHour(_ hours: [Double]) -> Double? {
        guard hours.count >= 4 else { return nil }
        let angles = hours.map { $0 * .pi / 12 }
        let x = angles.reduce(0) { $0 + cos($1) }, y = angles.reduce(0) { $0 + sin($1) }
        guard hypot(x,y) >= Double(hours.count) * 0.5 else { return nil }
        return wrap(atan2(y,x) * 12 / .pi)
    }
}
