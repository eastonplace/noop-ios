import Foundation

public enum ZoneCue: String, Sendable, Codable, CaseIterable { case top, recovery }

/// Ryan's AppModel.ingestHR / coachZone, adapted to the workout chart. The
/// median commutes with monotonic zone boundaries. Keep only zone numbers and
/// admit at most one vote per second across overlapping WHOOP streams.
public struct ZoneCrossings: Sendable {
    private var workout: UUID?
    private var segment: Date?
    private var window: [(time: Date, zone: Int)] = []
    private var previous: Int?
    private var lastCue: Date?
    public init() {}

    /// Preserve the cooldown across brief gaps, pauses and link loss.
    public mutating func interrupt() {
        window.removeAll(keepingCapacity: true)
        previous = nil
    }

    public mutating func observe(workout: UUID, segment: Date, zone: Int, at time: Date,
                                 now: Date, enabled: Set<ZoneCue>) -> ZoneCue? {
        guard !enabled.isEmpty, (0...5).contains(zone), time >= segment,
              (0...3).contains(now.timeIntervalSince(time)) else {
            interrupt()
            return nil
        }
        if self.workout != workout || self.segment != segment {
            interrupt()
            self.workout = workout
            self.segment = segment
        }
        if let last = window.last {
            let gap = time.timeIntervalSince(last.time)
            guard gap > 0, time.timeIntervalSince1970.rounded(.down) != last.time.timeIntervalSince1970.rounded(.down)
            else { return nil }
            if gap > 4 { interrupt() }
        }
        window.removeAll { time.timeIntervalSince($0.time) > 10 }
        window.append((time, zone))
        guard window.count >= 3 else { return nil }
        let median = window.map(\.zone).sorted()[window.count / 2]
        let prior = previous
        previous = median
        guard let prior, lastCue.map({ now.timeIntervalSince($0) >= 30 }) ?? true else { return nil }
        let cue: ZoneCue
        if median == 5, prior < 5, zone == 5 { cue = .top }
        else if median <= 1, prior > 1, zone <= 1 { cue = .recovery }
        else { return nil }
        guard enabled.contains(cue) else { return nil }
        lastCue = now
        return cue
    }
}
