import Foundation

/// Evidence from the same live, worn source only. Keep the exact-time alarm armed.
public struct WakeEvidence: Equatable, Sendable {
    public let observed: Date
    public let awake: Bool
    public let minutesAsleep: Double?
    public let sleepNeedMinutes: Double
    public let lowerRecoveryBound: Double?
}

extension MetricsEngine {
    /// Conservative, provisional sleep credit for the active night. Quiet time
    /// is an estimate. It never closes a night or alters a saved score.
    public static func wakeEvidence(_ input: DayInput) -> WakeEvidence? {
        let bounds = DayBounds(input)
        guard bounds.current, input.detectSleep else { return nil }
        let now = Int(input.asOf.timeIntervalSince1970)
        let start = max(0, now - 16 * 3600)
        let history = History(input, bounds: bounds)
        let reference = history.baseline(\.restingHR, 30...120, floor: 2)
        guard let resting = input.profile.restingHR.valid(30...120)
                ?? (reference.usable ? reference.mean : nil) else { return nil }

        struct Observation {
            var pulse = 0.0, movement = -1.0
        }
        var seconds = Array(repeating: Observation(), count: now - start)
        for row in input.samples where row.at.isTimelineDate {
            let t = Int(row.at.timeIntervalSince1970) - start
            guard seconds.indices.contains(t) else { continue }
            if let hr = row.heartRate.valid(30...240) { seconds[t].pulse = max(seconds[t].pulse, hr) }
            if let value = row.motion.valid(0...1) { seconds[t].movement = max(seconds[t].movement, value) }
        }
        for interval in input.workouts where interval.start.isTimelineDate && interval.end.isTimelineDate {
            let lo = max(0, Int(interval.start.timeIntervalSince1970) - start)
            let hi = min(seconds.count, Int(interval.end.timeIntervalSince1970.rounded(.up)) - start)
            if lo < hi { for t in lo..<hi { seconds[t] = Observation() } }
        }

        var first: Int?, last: Int?, observed: Int?, credited = 0, awake = 0
        let upper = min(90, resting + 10)
        for epoch in stride(from: 0, through: seconds.count - 30, by: 30) {
            var quietSeconds = 0, activeSeconds = 0, readings = 0
            for t in epoch..<(epoch + 30) {
                let item = seconds[t]
                guard item.pulse > 0 && item.movement >= 0 else { continue }
                readings += 1
                observed = start + t
                if item.pulse <= upper && item.movement <= 0.04 { quietSeconds += 1 }
                if item.pulse > upper + 5 && item.movement > 0.08 { activeSeconds += 1 }
            }
            if let previous = last, epoch - previous > 900 {
                first = nil
                last = nil
                credited = 0
            }
            if readings >= 25 && quietSeconds >= 24 {
                first = first ?? epoch
                last = epoch
                credited += quietSeconds
            }
            awake = readings >= 25 && activeSeconds >= 15 ? awake + 1 : 0
        }
        guard let observed, now - observed <= 30 else { return nil }
        let seen = Date(timeIntervalSince1970: Double(observed))
        let need = history.sleepPlan(profile: input.profile, night: nil).need
        if awake >= 6 {
            return WakeEvidence(observed: seen, awake: true, minutesAsleep: nil,
                                sleepNeedMinutes: need, lowerRecoveryBound: nil)
        }
        guard let first, let last, seconds.count - last <= 60, credited >= 7200,
              credited * 4 >= 3 * (seconds.count - first) else { return nil }
        let onset = Date(timeIntervalSince1970: Double(start + first))
        let hour = bounds.calendar.component(.hour, from: onset)
        guard hour >= 17 || hour < 7,
              !input.sleep.contains(where: { $0.end > onset && ($0.corrected || $0.isNap) }) else { return nil }
        let sleep = Double(credited) / 60
        return WakeEvidence(observed: seen, awake: false, minutesAsleep: sleep, sleepNeedMinutes: need,
                            lowerRecoveryBound: history.wakeBound(sleep: sleep, need: need))
    }
}
