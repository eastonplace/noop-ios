import Foundation
import Testing
import NOOPLogic
import NOOPStorage
@testable import NOOPCoach

@Test func widgetBriefUsesSelectedStrainScaleWithoutChangingGuidance() throws {
    let clock = DayClock(.gmt)
    let day = "2026-12-27"
    let start = try #require(clock.start(day))
    let units = DisplayUnits(strain100: true)
    let row = DaySummary(day: day, model: "test", strain: 50, metrics: ["target": 12.6])
    for hour in [9, 18] {
        let now = start.addingTimeInterval(Double(hour * 3600))
        let standard = try #require(CoachBrief.make(row, now: now, clock: clock))
        let scaled = try #require(CoachBrief.make(row, now: now, clock: clock, units: units))
        #expect(standard.evidence.contains(Measure.strain.display(10.5)))
        #expect(scaled.evidence.contains("Strain " + units.value(10.5, .strain)))
        if hour == 18 {
            #expect(standard.evidence.contains(Measure.strain.display(12.6)))
            #expect(scaled.evidence.contains("Target " + units.value(12.6, .strain)))
            #expect(scaled.text.contains("below range"))
        }
        #expect(standard.text == scaled.text)
        #expect(standard.expiresAt == scaled.expiresAt)
    }
}
