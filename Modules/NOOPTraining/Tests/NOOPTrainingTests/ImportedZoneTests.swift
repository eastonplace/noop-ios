import Foundation
import Testing
@testable import NOOPTraining

@Test func importedZoneEstimatesNeverFillMissingReadings() throws {
    let percentages: [Double?] = [20, 0, nil, 30, nil]
    let split = try #require(ImportedZoneSplit(percentages: percentages, duration: 600))
    #expect(split.estimate(zone: 1) == 120)
    #expect(split.estimate(zone: 2) == 0)
    #expect(split.estimate(zone: 3) == nil)
    #expect(split.estimate(zone: 4) == 180)
    #expect(split.estimate(zone: 0) == nil)
    #expect(ImportedZoneSplit(percentages: percentages, duration: nil)?.estimate(zone: 1) == nil)
    #expect(ImportedZoneSplit(percentages: [100, 0], duration: 600) == nil)
    let data = try PropertyListEncoder().encode(split)
    #expect(try PropertyListDecoder().decode(ImportedZoneSplit.self, from: data) == split)
}

@Test func olderImportedPagesCanRecoverOriginalSplitWithoutWrites() async throws {
    let date = Date(timeIntervalSince1970: 1000)
    let old = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: date, end: date.addingTimeInterval(600))
    let cached = try PropertyListEncoder().encode([old])
    let split = try #require(ImportedZoneSplit(percentages: [20, nil, nil, 30, nil], duration: 600))
    let persistence = TrainingPersistence(
        load: { $0 == "training.legacy.1" ? cached : nil },
        save: { _, _ in Issue.record("Unexpected write") }, complete: { _ in Issue.record("Unexpected completion") },
        legacyLift: { nil }, legacyWorkouts: { Issue.record("Unexpected history scan"); return [] },
        legacyZones: { $0 == old ? split : nil }, enrich: { $0 }, loadRecorded: { _ in nil })
    let recovered = try await persistence.detail(old.id, page: 1)
    #expect(recovered.importedZones == split)
    #expect(recovered.zoneTimes == old.zoneTimes)
    #expect(TrainingSummary(recovered).zones == nil)
}
