import Foundation
import Testing
import NOOPStorage
import NOOPTraining
@testable import NOOPPipeline

@Test func workoutImportKeepsPercentagesSeparateFromObservedSeconds() async throws {
    let context = try await Context()
    let end = context.instant.addingTimeInterval(600)
    let old = StoredWorkout(id: UUID(), start: context.instant, end: end, sport: "Running",
                            origin: "whoop", duration: 600, zonesJSON: #"{"z1":20,"z4":30}"#)
    let current = StoredWorkout(id: UUID(), start: context.instant, end: end, sport: "Running",
                                origin: "noop", duration: 600, zonesJSON: "[0,10,20,30,0,0]")
    try await context.store.save(old, for: context.client.token)
    try await context.store.save(current, for: context.client.token)
    let rows = try await context.client.pastWorkouts(before: end)
    let legacy = try #require(rows.first { $0.id == old.id })
    #expect(legacy.importedZones?.percentages == [20, nil, nil, 30, nil])
    #expect(legacy.importedZones?.duration == 600)
    #expect(legacy.zoneTimes.allSatisfy { $0 == 0 })
    let original = try #require(rows.first { $0.id == current.id })
    #expect(original.importedZones == nil)
    #expect(original.zoneTimes == [0, 10, 20, 30, 0, 0])
    #expect(try await context.client.legacyZones(for: legacy) == nil) // no v62 archive attached
    try await context.finish()
}
