import MapKit

/// Geometry only. MapKit's point conversion and ground scale work without a map or a network connection.
struct WorkoutRouteGeometry: Sendable {
    enum Failure: Error { case noPath, fragmented }

    let lines: [[MKMapPoint]]
    /// Cumulative distance at each retained fix, excluding all gaps and pauses.
    private let chain: [[Double]]
    let bounds: MKMapRect
    let metersPerPoint: Double
    let start, finish: MKMapPoint

    init(_ record: TrainingRecord) throws {
        // Keep contiguous runs in file order. Imported tracks can reuse a segment ID or
        // contain missing fixes without a segment change. Never simplify across those cuts.
        var ranges: [Range<Int>] = []
        var previousPeriod: Int?
        let timeline = try RouteTimeline(record)
        let points = record.route
        var cumulative = Array(repeating: 0.0, count: points.count)
        var metersSoFar = 0.0
        for (i, point) in points.enumerated() {
            cumulative[i] = metersSoFar
            if i.isMultiple(of: 1024) { try Task.checkCancellation() }
            guard let period = timeline.period(at: point.date),
                (-85.05112878...85.05112878).contains(point.latitude),
                (-180...180).contains(point.longitude), (0...50).contains(point.accuracy)
            else {
                previousPeriod = nil
                continue
            }
            if i > 0, previousPeriod == period, let meters = timeline.connectedMeters(points[i - 1], point) {
                metersSoFar += meters
                cumulative[i] = metersSoFar
                if let run = ranges.last, run.upperBound == i {
                    ranges[ranges.count - 1] = run.lowerBound..<(i + 1)
                } else if meters > 0.001 {
                    guard ranges.count < 512 else { throw Failure.fragmented }
                    ranges.append((i - 1)..<(i + 1))
                }
            }
            previousPeriod = period
        }
        guard !ranges.isEmpty else { throw Failure.noPath }

        // Keep each longitude near its predecessor so a leg across ±180° stays local
        // even when the first segment started on the other side of the world.
        let width = MKMapRect.world.width
        let first = points[ranges[0].lowerBound]
        let origin = MKMapPoint(CLLocationCoordinate2D(latitude: first.latitude, longitude: first.longitude))
        var previousX = origin.x
        func project(_ i: Int) -> MKMapPoint {
            let fix = points[i]
            var p = MKMapPoint(CLLocationCoordinate2D(latitude: fix.latitude, longitude: fix.longitude))
            p.x -= ((p.x - previousX) / width).rounded() * width
            previousX = p.x
            return p
        }
        var left = origin.x, right = origin.x, top = origin.y, bottom = origin.y
        var projected: [[MKMapPoint]] = []
        var distances: [[Double]] = []
        let count = ranges.reduce(0) { $0 + $1.count }
        let bucket = count <= 32_768 ? 1 : (count + 8191) / 8192
        for range in ranges {
            try Task.checkCancellation()
            previousX = origin.x
            var line: [MKMapPoint] = []
            if bucket == 1 {
                line = range.map(project)
                distances.append(Array(cumulative[range]))
            } else {
                var kept: [Double] = []
                // Preserve measured turns, extent and both endpoints in their original order.
                for part in stride(from: range.lowerBound, to: range.upperBound, by: bucket) {
                    try Task.checkCancellation()
                    let end = min(part + bucket, range.upperBound)
                    let sample = (part..<end).map(project)
                    var lowX = 0, highX = 0, lowY = 0, highY = 0
                    for i in sample.indices {
                        if sample[i].x < sample[lowX].x { lowX = i }
                        if sample[i].x > sample[highX].x { highX = i }
                        if sample[i].y < sample[lowY].y { lowY = i }
                        if sample[i].y > sample[highY].y { highY = i }
                    }
                    var keep = Set([lowX, highX, lowY, highY])
                    if part == range.lowerBound { keep.insert(0) }
                    if end == range.upperBound { keep.insert(sample.count - 1) }
                    for index in keep.sorted() {
                        line.append(sample[index])
                        kept.append(cumulative[part + index])
                    }
                }
                distances.append(kept)
            }
            for p in line {
                left = min(left, p.x)
                right = max(right, p.x)
                top = min(top, p.y)
                bottom = max(bottom, p.y)
            }
            projected.append(line)
        }
        guard let last = projected.last?.last, left < right || top < bottom else { throw Failure.noPath }
        start = origin
        finish = last
        lines = projected
        chain = distances
        bounds = MKMapRect(x: left, y: top, width: right - left, height: bottom - top)
        let center = MKMapPoint(x: origin.x, y: bounds.midY)
        metersPerPoint = MKMetersPerMapPointAtLatitude(center.coordinate.latitude)
    }

    /// Clip at the same ground distances as the pace breakdown. Longitude
    /// has already been unwrapped and each pause keeps its own subpath.
    func segment(_ span: Range<Double>) -> [[MKMapPoint]] {
        guard !span.isEmpty, span.lowerBound >= 0 else { return [] }
        var result: [[MKMapPoint]] = []
        for (line, distances) in zip(lines, chain) {
            guard let last = distances.last, let first = distances.first,
                  first < span.upperBound, last > span.lowerBound else { continue }
            var low = 1, high = distances.count
            while low < high {
                let mid = (low + high) / 2
                if distances[mid] <= span.lowerBound { low = mid + 1 } else { high = mid }
            }
            var portion: [MKMapPoint] = []
            for i in low..<distances.count {
                let a = distances[i - 1], b = distances[i]
                if a >= span.upperBound { break }
                guard b > a else { continue }
                func interpolate(_ d: Double) -> MKMapPoint {
                    let t = (d - a) / (b - a)
                    let p = line[i - 1], q = line[i]
                    return MKMapPoint(x: p.x + t * (q.x - p.x), y: p.y + t * (q.y - p.y))
                }
                if portion.isEmpty { portion.append(interpolate(max(a, span.lowerBound))) }
                portion.append(interpolate(min(b, span.upperBound)))
            }
            if portion.count > 1 { result.append(portion) }
        }
        return result
    }

    var cameraRect: MKMapRect {
        let w = max(bounds.width * 1.35, 100 / metersPerPoint)
        let h = max(bounds.height * 1.35, 100 / metersPerPoint)
        return MKMapRect(x: bounds.midX - w / 2, y: bounds.midY - h / 2, width: w, height: h)
    }

    struct Fit {
        let center: MKMapPoint
        let frame: CGRect
        let zoom: Double
        let scaleWidth: Double
        let scaleText: String

        func point(_ p: MKMapPoint) -> CGPoint {
            CGPoint(x: frame.midX + (p.x - center.x) * zoom, y: frame.midY + (p.y - center.y) * zoom)
        }
    }

    func fit(in frame: CGRect, units: Units) -> Fit {
        let zoom = min(max(frame.width, 1) / max(bounds.width, 1), max(frame.height, 1) / max(bounds.height, 1))
        // Pick a readable distance close to 52 screen points in the user's preferred units.
        let target = 52 * metersPerPoint / zoom
        let large = target >= units.unitMeters * 0.25
        let divisor = large ? units.unitMeters : units.metric ? 1 : 0.3048
        let unit = large ? units.distanceUnit : units.metric ? "m" : "ft"
        let magnitude = pow(10.0, floor(log10(target / divisor)))
        let step = [1.0, 2, 5, 10].min {
            abs($0 * magnitude * divisor - target) < abs($1 * magnitude * divisor - target)
        } ?? 1
        let length = step * magnitude
        return Fit(
            center: MKMapPoint(x: bounds.midX, y: bounds.midY), frame: frame, zoom: zoom,
            scaleWidth: length * divisor * zoom / metersPerPoint, scaleText: "\(length.formatted()) \(unit)")
    }
}
