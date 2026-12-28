import Foundation
import Testing
import NOOPLogic

@Test func recoveryBandsClassifyTheDisplayedWholePercent() {
    let units = DisplayUnits()
    let cases: [(Double, Int, RecoveryBand)] = [
        (0, 0, .low), (33.49, 33, .low), (33.5, 34, .moderate), (34, 34, .moderate),
        (66.49, 66, .moderate), (66.50, 67, .high), (66.8, 67, .high), (67, 67, .high),
        (100, 100, .high)
    ]
    for (raw, percent, band) in cases {
        #expect(RecoveryBand.percent(raw) == percent)
        #expect(RecoveryBand(raw) == band)
        #expect(units.value(raw, .recovery) == percent.formatted())
        #expect(units.value(raw, .recovery, units: true) == percent.formatted() + "%")
    }
    let invalid: [Double?] = [nil, -.infinity, -0.01, 100.01, .infinity, .nan]
    for value in invalid {
        #expect(RecoveryBand(value) == nil)
        #expect(units.value(value, .recovery, units: true) == "—")
    }
    #expect(units.value(-4, .recovery, signed: true) == "−" + 4.formatted())
}
