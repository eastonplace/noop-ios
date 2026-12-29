import Foundation
import Testing
@testable import NOOPLogic

struct FeatureChoicesTests {
    @Test func controlsLeaveAutomaticMeasuresAlone() throws {
        var profile = Personalization()
        #expect(profile.features.trainingPlans && profile.allows(.coach))
        #expect(!profile.allows(.journal(nil)))
        #expect(!profile.allows(.breathe))
        #expect(profile.allows(.trends(.respiratoryRate)))
        #expect(!profile.allows(.trends(.hydration)))
        profile.features.setTracking(.hydration, enabled: true)
        #expect(profile.features.journal && profile.features.hydration)
        #expect(!profile.features.caffeine && !profile.features.mood)
        profile.features.journal = false
        #expect(!profile.allows(.trends(.hydration)))
        profile.alerts.enabled.insert(.journal)
        #expect(!profile.allows(.journal("2026-12-01")))
        let reminders = Schedule.routine(profile, now: Date(), clock: DayClock(), need: nil)
        #expect(!reminders.contains(where: { $0.id.hasPrefix("journal.") }))
        var reopened = try PropertyListDecoder().decode(Personalization.self, from: PropertyListEncoder().encode(profile))
        reopened.features.journal = true
        #expect(reopened.features.hydration)
        #expect(!reopened.features.caffeine)
        reopened.features.trainingPlans = false
        #expect(!reopened.allows(.plan(UUID())))
        #expect(reopened.allows(.beginWorkout))
        reopened.showCoach = false
        #expect(!reopened.allows(.coach))
    }

    @Test func upgradesKeepExplicitChoices() throws {
        let key = "noop.feature-qa." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        var legacy = Personalization()
        legacy.alerts.enabled.insert(.journal)
        legacy.sleepGoal = 445
        let stored = try PropertyListEncoder().encode(legacy)
        var profile = try PropertyListDecoder().decode(Personalization.self, from: stored)
        #expect(profile.features.journal && !profile.features.hydration && profile.sleepGoal == 445)
        defaults.set(true, forKey: "noop.hydrationTracking")
        profile.adoptLegacyFeatures(in: defaults)
        #expect(profile.features.hydration)
        profile.features.setTracking(.hydration, enabled: false)
        profile.adoptLegacyFeatures(in: defaults)
        #expect(!profile.features.hydration)
    }
}

@Test func runMapChoiceDecodesLegacyPreferencesAndPersistsPrivacyChoice() throws {
    var features = try JSONDecoder().decode(FeatureChoices.self, from: Data("""
    {"journal":false,"water":false,"coffee":false,"checkIn":false,"trainingPlans":true,"breathe":false}
    """.utf8))
    #expect(features.runMaps)
    features.runMaps = false
    let restored = try JSONDecoder().decode(FeatureChoices.self, from: JSONEncoder().encode(features))
    #expect(!restored.runMaps)
    #expect(!restored.journal && !restored.hydration && !restored.breathe)
}
