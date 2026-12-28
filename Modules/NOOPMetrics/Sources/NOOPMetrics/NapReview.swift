import Foundation

/// Additional gates for surfacing a possible nap without an explicit search.
/// The existing review engine still requires observed HR, dense still motion,
/// awake transitions on both sides and no conflicting sleep or activity.
enum NapReview {
    static func allows(_ run: Range<Int>, start: Date, end: Date, input: DayInput,
                       bounds: DayBounds, baseline: Double, medians: [Double?]) -> Bool {
        // Ryan 2a1de76 SleepStager classifies a centered motion window. Allow
        // three minutes at both edges, then require 90 minutes between
        // measured instants (the end of our last minute is exclusive).
        guard run.count <= 120, run.count - 6 > 90, input.detectSleep,
              start >= bounds.start, end <= bounds.until, baseline > 0 else { return false }
        let center = start.addingTimeInterval(end.timeIntervalSince(start) / 2)
        guard (11..<20).contains(bounds.calendar.component(.hour, from: center)) else { return false }
        let nights = input.sleep.filter { !$0.isNap && $0.end >= bounds.start && $0.end < bounds.next }
        guard nights.count == 1, let night = nights.first, night.end.timeIntervalSince(night.start) >= 3 * 3600
        else { return false }
        let gap = start.timeIntervalSince(night.end)
        guard gap > 90 * 60 else { return false }
        // Use equal weight for each observed minute across changes of cadence.
        // Do not rescue borderline morning stillness without a band sleep state.
        let threshold = baseline * (gap <= 180 * 60 ? 0.90 : 0.95)
        for first in stride(from: run.lowerBound + 3, through: run.upperBound - 8, by: 5) {
            let values = medians[first..<first + 5].compactMap { $0 }
            if values.count == 5, (values.reduce(0, +) / 5).rounded() <= threshold { return true }
        }
        return false
    }
}
