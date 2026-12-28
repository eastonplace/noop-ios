import Foundation
import Testing
import NOOPLogic

private let clock = DayClock(TimeZone(identifier: "America/New_York")!)

private func daily(_ start: Date, _ values: [Double?]) -> SignalSeries {
    SignalSeries(values.enumerated().compactMap { offset, value in
        value.map { SignalPoint(clock.shifted(start, by: offset), $0) }
    })
}

@Test(arguments: ["2026-03-07", "2026-10-31"])
func compareNeighboringDaysAcrossClockChanges(_ key: String) throws {
    let start = try #require(clock.start(key))
    let end = clock.shifted(start, by: 3)
    let first = daily(start, [1, 2, 3, 999])
    let second = daily(start, [999, 30, 20, 10, 1000])
    let pair = PairedTrend(first, second, timing: .nextDay, from: start, through: end, clock: clock)
    #expect(pair.count == 3)
    let r = try #require(pair.correlation)
    #expect(abs(r + 1) < 1e-12)
    #expect(pair.split?.median == 2)
    #expect(pair.split?.belowMean == 30)
    #expect(pair.split?.upperMean == 15)
    #expect(pair.split?.upperCount == 2)
    // Same data, shifted window. No day preceding the left edge contributes.
    let shifted = PairedTrend(first, second, timing: .nextDay, from: clock.shifted(start, by: 1),
                              through: end, clock: clock)
    #expect(shifted.count == 2)
    #expect(shifted.correlation == nil)
    #expect(shifted.split == nil)
}

@Test func compareUsesExactDaysAndLastObservationOnce() throws {
    let start = try #require(clock.start("2026-05-30"))
    let end = clock.shifted(start, by: 6)
    let first = daily(start, [1, 2, nil, 3, 4, 5, 6])
    let second = SignalSeries([SignalPoint(start.addingTimeInterval(3600), 10)]
        + daily(start, [-50, 20, 500, nil, 40, 50, .nan]).points)
    let pair = PairedTrend(first, second, timing: .sameDay, from: start, through: end, clock: clock)
    #expect(pair.count == 4)
    let r = try #require(pair.correlation)
    #expect(abs(r - 1) < 1e-12)
    #expect(pair.split?.median == 3)
    #expect(pair.split?.belowCount == 2)
    #expect(pair.split?.belowMean == 15)
    #expect(pair.split?.upperMean == 45)
    let next = PairedTrend(first, second, timing: .nextDay, from: start, through: end, clock: clock)
    #expect(next.count == 4)
    #expect(next.split?.belowMean == 260)
    #expect(next.split?.upperMean == 45)
}

@Test func compareHandlesTiesFlatValuesAndDisjointRanges() throws {
    let start = try #require(clock.start("2026-05-30"))
    let end = clock.shifted(start, by: 6)
    let a = daily(start, [1, 1, 2])
    let b = daily(start, [2, 4, 6])
    let flat = daily(start, [4, 4, 4])
    for (x, y) in [(a, flat), (flat, b), (a, daily(end, [2, 3])), (SignalSeries([]), b)] {
        let pair = PairedTrend(x, y, timing: .sameDay, from: start, through: end, clock: clock)
        #expect(pair.correlation == nil)
        #expect(pair.split == nil)
    }
    let tied = PairedTrend(a, b, timing: .sameDay, from: start, through: end, clock: clock)
    let r = try #require(tied.correlation)
    #expect(abs(r - sqrt(0.75)) < 1e-12)
    #expect(tied.split == nil)
}

@Test func trainingLoadFollowsStrainDisplayScale() {
    for hundred in [false, true] {
        let units = DisplayUnits(strain100: hundred)
        #expect(units.converted(10.5, .trainingLoad) == (hundred ? 50 : 10.5))
        #expect(units.value(10.5, .trainingLoad, units: true) == units.value(10.5, .strain, units: true))
        #expect(units.value(-2.8, .trainingLoad, signed: true) == units.value(-2.8, .strain, signed: true))
        #expect(units.precision(for: .trainingLoad) == (hundred ? 0 : 1))
        #expect(units.converted(10.5, .hrv) == 10.5)
    }
}

@Test func rollingYearUsesOnlyTheSelectedOverlap() throws {
    let start = try #require(clock.start("2025-12-25"))
    let through = clock.shifted(start, by: 364)
    let a = daily(start, (0...365).map { Double($0) })
    let b = daily(start, (0...365).map { Double($0 * 2) })
    let same = PairedTrend(a, b, timing: .sameDay, from: start, through: through, clock: clock)
    let next = PairedTrend(a, b, timing: .nextDay, from: start, through: through, clock: clock)
    #expect(same.count == 365)
    #expect(next.count == 364)
    #expect(same.split?.median == 182)
    #expect(next.split?.median == 181.5)
    #expect(next.split?.upperMean == 547)
    let month = PairedTrend(a, b, timing: .nextDay, from: clock.shifted(through, by: -29),
                            through: through, clock: clock)
    #expect(month.count == 29)
    #expect(month.split?.median == 349)
}
