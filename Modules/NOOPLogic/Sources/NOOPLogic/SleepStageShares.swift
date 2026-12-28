/// Whole percentages of time in bed. Gaps compete for rounding points just
/// like recorded stages, so incomplete nights never get scaled to full coverage.
public struct SleepStageShares: Sendable {
    public let percentages: [Int]
    public let unstaged: Int

    public init?(seconds: [Double], duration: Double) {
        guard duration.isFinite, duration > 0, seconds.count == 4,
              seconds.allSatisfy({ (0...duration).contains($0) }) else { return nil }
        let recorded = seconds.reduce(0, +)
        guard recorded.isFinite, recorded - duration <= 0.000001 else { return nil }
        let exact = (seconds + [max(0, duration - recorded)]).map { ($0 / duration) * 100 }
        var whole = exact.map { Int($0) }
        let left = 100 - whole.reduce(0, +)
        guard (0...whole.count).contains(left) else { return nil }
        let remainder = exact.map { $0 - $0.rounded(.down) }
        // Stable ties follow the visible stage order, independent of dictionary iteration.
        let order = exact.indices.sorted { remainder[$0] > remainder[$1] }
        for index in order.prefix(left) { whole[index] += 1 }
        unstaged = whole.removeLast()
        percentages = whole
    }
}
