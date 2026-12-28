import Foundation

public struct SignalPoint: Sendable, Hashable, Codable {
    public let at: Date
    public let value: Double
    public init(_ at: Date, _ value: Double) {
        self.at = at
        self.value = value
    }
}

/// One immutable, ordered lookup per data revision. Geometry and hit testing use the same observations.
public struct SignalSeries: Sendable, Equatable {
    public let points: [SignalPoint]
    public let low: Double?
    public let high: Double?
    public let mean: Double?
    public var last: SignalPoint? { points.last }
    public var isEmpty: Bool { points.isEmpty }

    public init(_ input: [SignalPoint]) {
        var sorted = true
        var minValue = Double.infinity, maxValue = -Double.infinity, sum = 0.0
        var prior = Date.distantPast
        var valid = [SignalPoint]()
        valid.reserveCapacity(input.count)
        for p in input where p.value.isFinite && p.at.timeIntervalSinceReferenceDate.isFinite {
            sorted = sorted && p.at >= prior
            prior = p.at
            valid.append(p)
            minValue = min(minValue, p.value)
            maxValue = max(maxValue, p.value)
            sum += p.value
        }
        if !sorted { valid.sort { $0.at < $1.at } }
        points = valid
        low = valid.isEmpty ? nil : minValue
        high = valid.isEmpty ? nil : maxValue
        mean = valid.isEmpty ? nil : sum / Double(valid.count)
    }

    private func lowerBound(_ date: Date) -> Int {
        var lo = 0, hi = points.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if points[mid].at < date { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// Earlier point wins ties. Keep the first occurrence when several readings share an instant.
    public func nearest(to date: Date) -> SignalPoint? {
        guard !points.isEmpty else { return nil }
        let right = lowerBound(date)
        if right == 0 { return points.first }
        let left = points[right - 1]
        if right < points.count && points[right].at.timeIntervalSince(date) < date.timeIntervalSince(left.at) {
            return points[right]
        }
        if right > 1 && points[right - 2].at == left.at { return points[lowerBound(left.at)] }
        return left
    }

    /// Keep every visible peak and trough in chronological order. Gaps are partitioned before reduction.
    public func segments(columns: Int, gap: TimeInterval) -> [[SignalPoint]] {
        guard let first = points.first, let last = points.last, columns > 0 else { return [] }
        let span = max(1, last.at.timeIntervalSince(first.at))
        let columnCount = min(columns, 8_192)
        var result = [[SignalPoint]]()
        var part = [SignalPoint]()
        var minIndex = 0, maxIndex = 0, current = 0, begin = 0
        func flush(_ end: Int) {
            if begin == 0 || part.isEmpty { part.append(points[begin]) }
            let left = min(minIndex, maxIndex), right = max(minIndex, maxIndex)
            if left != begin || part.last != points[left] { part.append(points[left]) }
            if right != left { part.append(points[right]) }
            if end > right && (end == points.count - 1 || points[end + 1].at.timeIntervalSince(points[end].at) > gap) {
                part.append(points[end])
            }
        }
        for i in points.indices.dropFirst() {
            let p = points[i]
            let index = Int(p.at.timeIntervalSince(first.at) / span * Double(columnCount))
            let hasGap = p.at.timeIntervalSince(points[i - 1].at) > gap
            if hasGap || index != current {
                flush(i - 1)
                if hasGap { result.append(part); part = [] }
                begin = i
                current = index
                minIndex = i
                maxIndex = i
            } else {
                if p.value < points[minIndex].value { minIndex = i }
                if p.value > points[maxIndex].value { maxIndex = i }
            }
        }
        flush(points.count - 1)
        result.append(part)
        return result
    }
}
