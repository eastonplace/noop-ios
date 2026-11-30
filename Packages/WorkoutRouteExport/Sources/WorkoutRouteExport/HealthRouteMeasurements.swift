import Foundation

/// Recorded locations suitable for HealthKit. Missing accuracy and trimmed workout bounds break a
/// segment; no point receives an invented timestamp or accuracy and no pause becomes a connecting line.
public enum HealthRouteMeasurements {
    public static func segments(_ recorded: [[RecordedRoutePoint]],
                                workoutStart: TimeInterval,
                                workoutEnd: TimeInterval) -> [[RecordedRoutePoint]] {
        guard workoutStart.isFinite, workoutEnd.isFinite, workoutEnd > workoutStart,
              (try? RouteExporter.validate(recorded)) != nil else { return [] }
        var result: [[RecordedRoutePoint]] = []
        for segment in recorded {
            var current: [RecordedRoutePoint] = []
            for point in segment {
                let time = Double(point.timestampMs) / 1_000
                guard point.horizontalAccuracyM != nil, time >= workoutStart, time <= workoutEnd else {
                    if current.count >= 2 { result.append(current) }
                    current.removeAll(keepingCapacity: true)
                    continue
                }
                current.append(point)
            }
            if current.count >= 2 { result.append(current) }
        }
        return result
    }

    /// Stable exact measurements and segment markers for the caller's write-plan success fingerprint.
    public static func fingerprintFields(_ segments: [[RecordedRoutePoint]]) -> [String] {
        segments.enumerated().flatMap { index, points in
            ["segment:\(index):\(points.count)"] + points.map {
                "\($0.latitude)|\($0.longitude)|\($0.timestampMs)|\($0.horizontalAccuracyM ?? -1)"
            }
        }
    }
}
