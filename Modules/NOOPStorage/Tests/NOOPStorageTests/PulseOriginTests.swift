import Foundation
import Testing
@_spi(Scoring) @testable import NOOPStorage

@Test(arguments: [true, false])
func projectedPulseOriginsRespectModelAndKeepWinningSignal(five: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(Source(id: "strap", model: five ? "WHOOP 5" : "WHOOP 4"))
    let model = five ? "whoop5_" : "whoop4_"
    let other = five ? "whoop4_" : "whoop5_"
    let tags = ["historical", "standard", "raw", "realtime",
                model + "historical", model + "realtime", model + "standard_2a37"]
    let unknown = ["healthKit", "legacy", "other", other + "historical", other + "realtime", other + "standard_2a37"]
    let trusted = tags.enumerated().map { index, tag in
        SensorSample(.heartRate, at: at(Double(index)), value: 70, transport: tag)
    }
    try await store.ingest(.init(id: "verified", samples: trusted), for: token)
    let first = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: five, daily: true)
    #expect(first.first?.unverifiedPulse == false)
    #expect(first.first?.legacyPulse == false)
    let mismatched = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: !five, daily: true)
    #expect(mismatched.first?.unverifiedPulse == true)
    let restored = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: five, daily: true)
    #expect(restored.first?.unverifiedPulse == false)
    let mixed = unknown.enumerated().map { index, tag in
        SensorSample(.heartRate, at: at(Double(index) + 0.5), value: 60, transport: tag)
    }
    try await store.ingest(.init(id: "mixed", samples: mixed), for: token)
    let after = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: five, daily: true)
    #expect(after.first?.unverifiedPulse == true)
    #expect(after.first?.frames.first?.pulse == 70)
    for index in unknown.indices {
        let second = Double(index)
        let clipped = try await store.signalBlocks(from: at(second), to: at(second + 0.5),
                                                   for: token, isFive: five, daily: true)
        #expect(clipped.first?.unverifiedPulse == false)
        let late = try await store.signalBlocks(from: at(second + 0.5), to: at(second + 1),
                                                for: token, isFive: five, daily: true)
        #expect(late.first?.unverifiedPulse == true)
        #expect(late.first?.legacyPulse == false)
    }
    await store.close()
}

@Test func onlyAttachedV62PulseCarriesLegacyOrigin() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("INSERT INTO hrSample VALUES ('my-whoop',10,65,0)")
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    let first = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: false, daily: true)
    #expect(first.first?.legacyPulse == true)
    #expect(first.first?.unverifiedPulse == false)
    try await store.ingest(.init(id: "native", samples: [
        .init(.heartRate, at: at(20), value: 61, transport: "legacy")
    ]), for: token)
    let both = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: false, daily: true)
    #expect(both.first?.legacyPulse == true)
    #expect(both.first?.unverifiedPulse == true)
    await store.close()
}

@Test func stressCacheCannotReplaceFullScoringOrLoseBeatIntervalsAfterWorkoutRead() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore.openSelected(under: box.folder)
    let token = try await store.activate(Source(id: "strap", model: "WHOOP 5"))
    try await store.ingest(.init(id: "mixed", samples: [
        SensorSample(.heartRate, at: at(0), value: 70, transport: "historical"),
        SensorSample(.motion, at: at(0), value: 0.5, transport: "historical"),
        SensorSample(.rr, at: at(0), value: 860, transport: "historical"),
        SensorSample(.skinTemperature, at: at(0), value: 34, transport: "historical")
    ]), for: token)
    let workout = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: true, daily: false)
    #expect(workout.first?.beats.isEmpty == true)
    let stress = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: true,
                                               daily: true, stressOnly: true)
    #expect(stress.first?.frames.first?.pulse == 70)
    #expect(stress.first?.beats.first?.milliseconds == 860)
    #expect(stress.first?.frames.first?.motion == nil)
    let day = try await store.signalBlocks(from: at(0), to: at(3600), for: token, isFive: true, daily: true)
    #expect(day.first?.frames.first?.motion == 0.5)
    #expect(day.first?.frames.first?.temperature == 34)
    #expect(day.first?.beats.first?.milliseconds == 860)
    await store.close()
}
