import Foundation
import Testing
@testable import NOOPLogic

private let now = Date(timeIntervalSince1970: 1_799_999_999)
private func reading(_ hours: Double, _ percent: Double?, source: String = "strap",
                     via: String = "event", charging: Double? = nil) -> BatteryUse.Reading {
    .init(source: source, transport: via, date: now.addingTimeInterval(hours * 3600),
          percent: percent, chargeFlag: charging)
}

private func history(_ rows: [BatteryUse.Reading]) -> BatteryUse? {
    BatteryUse(readings: rows, source: "strap", now: now)
}

private func trace(step: Int, from first: Int = -48) -> [BatteryUse.Reading] {
    stride(from: first * 60, through: 0, by: step).map {
        let hour = Double($0) / 60
        let used = max(0, -24 - hour) / 2 + min(24, -hour) / 3
        return reading(hour, 60 + used.rounded(.down))
    }
}

@Test func batteryRatesCompareRealDayWindowsAcrossDifferentCadences() throws {
    for cadence in [1, 3, 15, 45, 60, 90] {
        let rows = trace(step: cadence)
        let report = try #require(history(rows.reversed() + [rows[0], rows[0]]))
        #expect(report.chart.last?.percent == 60)
        #expect(report.chart.count <= 97)
        #expect(report.recent?.pointsPerDay == 8)
        #expect(report.remainingDays == 7.5)
        #expect(report.previous?.pointsPerDay == 12)
        #expect(report.recent?.seconds == 86_400)
        #expect(report.recent?.start.id == report.previous?.end.id)
    }
}

@Test func batteryUnitsArePercentAndChargesAreExplicitlyTriState() throws {
    for value in [0.0, 1, 100] {
        let point = try #require(history([reading(0, value)])?.chart.first)
        #expect(point.percent == value)
        #expect(point.charging == nil)
    }
    for value in [nil, -1, 100.1, 0.5, .nan, .infinity] as [Double?] {
        #expect(history([reading(0, value)]) == nil)
    }
    let low = try #require(history([reading(0, 0.5, via: "legacy", charging: 0)]))
    #expect(low.legacy)
    #expect(low.chart.last?.percent == 0.5)
    #expect(low.chart.last?.charging == false)
    #expect(history([reading(0, 5, charging: 2)]) == nil)
    #expect(history([reading(0, 5, charging: 1)])?.chart.first?.charging == true)
    #expect(history([]) == nil)
    #expect(history([reading(1, 72), reading(-169, 55), reading(0, 23, via: "import")]) == nil)
    #expect(history(Array(repeating: reading(0, 10), count: BatteryUse.limit + 1)) == nil)
}

@Test func batteryAnalysisRejectsNoisyOrTruncatedIntervals() {
    let rows = trace(step: 60, from: -24)
    #expect(history(Array(rows.dropFirst()))?.recent == nil)
    #expect(history([rows.first!, rows.last!])?.recent == nil)
    #expect(history((0...24).map { reading(-Double($0), 50) })?.recent == nil)
    #expect(history((0...24).map { reading(-Double($0), $0 >= 12 ? 52 : 50) })?.recent == nil)
    #expect(history((0...24).map { reading(-Double($0), $0 >= 12 ? 54 : 50) })?.recent == nil)
    for barrier in [reading(-12.5, 64, charging: 1), reading(-12.5, 65), reading(-12.5, 0),
                    reading(-12.5, nil), reading(-12.5, 102), reading(-12.5, 64, charging: 9),
                    reading(-12, 65), reading(-12, 64, charging: 1)] {
        let blocked = history(rows + [barrier])
        #expect(blocked?.recent == nil)
        #expect(blocked?.remainingDays == nil)
        #expect(blocked?.chart.first?.segment != blocked?.chart.last?.segment)
    }
    let gap = rows.filter { $0.date != now.addingTimeInterval(-3600) }
    #expect(history(gap)?.recent == nil)
    // An apparent steep discharge can arrive in many packets in one minute.
    let burst = (0...24).map { reading(-Double($0), $0 >= 12 ? 65 : 60) }
        + (1...4).map { reading(-12 + Double($0) / 3600, 65 - Double($0)) }
    #expect(history(burst)?.recent == nil)
}

@Test func batteryAnalysisNeverJoinsOtherStrapsOrLegacyAndNativeRecords() throws {
    let old = (0...48).map { reading(-Double($0), 45.5 + Double($0) / 3, via: "legacy") }
    #expect(history(old)?.recent?.pointsPerDay == 8)
    let foreign = [reading(0, 99, source: "second"), reading(-20, 70, via: "bluetooth")]
    let clean = try #require(history(old + foreign))
    #expect(clean.legacy)
    #expect(clean.remainingDays == nil)
    #expect(clean.chart.last?.percent == 45.5)
    let native = try #require(history(old + foreign + [reading(0, 20)]))
    #expect(!native.legacy)
    #expect(native.chart.count == 1)
    #expect(native.recent == nil)
}

@Test func batteryComparisonRequiresAdjacentDurationMatchedRuns() throws {
    let rows = trace(step: 60)
    let blocked = try #require(history(rows + [reading(-30.5, 71, charging: 1)]))
    #expect(blocked.recent?.pointsPerDay == 8)
    #expect(blocked.previous == nil)
    let shifted = rows.filter { $0.date != now.addingTimeInterval(-24 * 3600) } + [reading(-23.5, 68)]
    #expect(history(shifted)?.recent?.seconds == 23.5 * 3600)
    #expect(history(shifted)?.previous?.seconds == 23.5 * 3600)
    let unmatched = shifted.filter { $0.date != now.addingTimeInterval(-47 * 3600) } + [reading(-46.5, 79)]
    #expect(history(unmatched)?.recent != nil)
    #expect(history(unmatched)?.previous == nil)
    let stale = rows.map { reading($0.date.timeIntervalSince(now) / 3600 - 2, $0.percent) }
    #expect(history(stale)?.recent == nil)
    #expect(history(stale)?.remainingDays == nil)
}

@Test func batteryCadenceChangesAndHiddenShortChargeAreHandledBeforeChartBinning() throws {
    let older = trace(step: 60).filter { $0.date < now.addingTimeInterval(-24 * 3600) }
    let recent = trace(step: 3, from: -24)
    let matched = try #require(history(older + recent))
    #expect(matched.previous?.pointsPerDay == 12)
    #expect(matched.recent?.pointsPerDay == 8)
    // One flagged observation between three-minute polls. Even if it never
    // appears in the thinned trace, the comparison must stop here.
    let flagged = reading(-2.01, 60, charging: 1)
    let interrupted = try #require(history(older + recent + [flagged]))
    #expect(interrupted.previous == nil && interrupted.recent == nil)
    #expect(interrupted.chart.first?.segment != interrupted.chart.last?.segment)
    let exact = BatteryUse(readings: recent, source: "strap", now: now.addingTimeInterval(5400))
    #expect(exact?.recent != nil)
    let stale = BatteryUse(readings: recent, source: "strap", now: now.addingTimeInterval(5401))
    #expect(stale?.recent == nil)
}
