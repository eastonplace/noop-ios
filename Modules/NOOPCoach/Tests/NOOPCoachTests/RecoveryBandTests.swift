import Foundation
import Testing
import NOOPLogic
import NOOPStorage
@testable import NOOPCoach

@Test func readinessBriefAndPromptsMatchDisplayedRecovery() throws {
    let clock = DayClock(.gmt), date = Date(timeIntervalSince1970: 1_735_689_600)
    let key = clock.key(date)
    let question = try Question("How ready am I to train?", date: date, clock: clock)
    for raw in [33.49, 33.5, 34, 66.49, 66.50, 66.8, 67, -0.01, 100.01, nil] as [Double?] {
        var day = DaySummary(day: key, model: "fixture", recovery: raw)
        day.hrv = 55
        let reply = LocalTools.daily([day], question: question, tool: .readiness, from: key, key: key)
        let brief = BriefCopy(day, evening: false)
        let first = Question.suggestions([day], for: key).first
        guard let band = RecoveryBand(raw) else {
            #expect(brief == nil)
            #expect(first == "Give me my morning brief")
            #expect(reply.text.contains("no Recovery score"))
            continue
        }
        let score = DisplayUnits().value(raw, .recovery, units: true)
        #expect(reply.text.contains("Recovery " + score))
        #expect(reply.text.contains("the " + band.rawValue.lowercased() + " band"))
        #expect(brief?.evidence == "Recovery " + score)
        switch band {
        case .low:
            #expect(first == "What changed in my recovery?")
            #expect(brief?.action.contains("Recovery is low") == true)
        case .moderate:
            #expect(first == "How ready am I to train?")
            #expect(brief?.action.contains("easy warm-up") == true)
        case .high:
            #expect(first == "What is my strain target?")
            #expect(brief?.action.contains("recent training load") == true)
        }
    }
}
