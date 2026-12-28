import Foundation
import Testing
@testable import NOOPLogic

private let powerChoices: Set<Notice> = [.lowBattery, .batteryFull]

@Test func widgetUpdatesCannotRenewAStaleBatteryObservation() {
    let now = Date()
    func level(_ age: TimeInterval, _ percent: Int = 14) -> Int? {
        BandBattery.reading(percent, measured: now.addingTimeInterval(-age), at: now)
    }
    #expect(level(7199) == 14)
    #expect(level(7200) == nil)
    #expect(level(-1) == nil)
    #expect(level(0, 0) == 0)
    #expect(level(1, 101) == nil)
    #expect(BandBattery.reading(83, measured: nil, at: now) == nil)
}

@Test func lowBatterySurvivesChargingJitterAndRelaunch() throws {
    var cycle = BatteryCycle()
    #expect(cycle.observe(14, charging: true, enabled: powerChoices) == nil)
    #expect(cycle.observe(15, charging: nil, enabled: []) == nil)
    let lowResult = cycle.observe(15, charging: nil, enabled: powerChoices)
    let low = try #require(lowResult)
    #expect(low.band == .low)
    cycle = try PropertyListDecoder().decode(BatteryCycle.self, from: PropertyListEncoder().encode(cycle))
    #expect(cycle.issued == low)
    for level in [14, 16, 21, 24, 14] {
        #expect(cycle.observe(level, charging: true, enabled: powerChoices) == nil)
        #expect(cycle.observe(level, charging: nil, enabled: powerChoices) == nil)
    }
    let criticalResult = cycle.observe(5, charging: false, enabled: powerChoices)
    let critical = try #require(criticalResult)
    #expect(critical.band == .critical)
    cycle.retry(low)
    #expect(cycle.issued == critical)
    #expect(cycle.observe(4, charging: false, enabled: powerChoices) == nil)
    #expect(cycle.observe(25, charging: true, enabled: []) == nil)
    #expect(cycle.issued == nil)
    let secondResult = cycle.observe(14, charging: false, enabled: powerChoices)
    let second = try #require(secondResult)
    #expect(second.band == .low && second.id != low.id)
    cycle.retry(second)
    #expect(cycle.observe(13, charging: false, enabled: powerChoices)?.band == .low)
}

@Test func onlyOneFullAlertPerConfirmedHundredAndThenWithdraw() throws {
    var cycle = BatteryCycle()
    for level in [98, 99, 101] { #expect(cycle.observe(level, charging: true, enabled: powerChoices) == nil) }
    let fullResult = cycle.observe(100, charging: true, enabled: powerChoices)
    let full = try #require(fullResult)
    #expect(full.band == .full)
    #expect(cycle.observe(100, charging: nil, enabled: powerChoices) == nil)
    #expect(cycle.observe(98, charging: false, enabled: []) == nil)
    #expect(cycle.issued == nil)
    #expect(cycle.observe(100, charging: true, enabled: [.lowBattery]) == nil)
    #expect(cycle.observe(100, charging: true, enabled: powerChoices)?.band == .full)
}
