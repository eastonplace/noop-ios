import Foundation
import Testing
@testable import NOOPStorage

/// Consume between steps so an earlier operation cannot mask missing edits.
private func takeRanges(_ store: HealthStore, _ token: SourceToken) async throws -> Set<ClosedRange<Date>> {
    let batch = try await store.analysisBatch(for: token, until: .now, zone: "GMT")
    try await store.publish([], receipts: [], for: token, batch: batch)
    return Set(batch.ranges)
}

@Test(arguments: [false, true])
func sleepCorrectionsKeepBothWakeDaysAndDeletionWithoutWakeHint(legacy: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(legacy ? """
        INSERT INTO sleepSession(deviceId,startTs,endTs,startTsAdjusted,userEdited)
            VALUES ('my-whoop-noop',82000,90000,80000,1),('foreign',82000,96000,81000,1);
        """ : "")
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    var night = StoredSleep(start: at(82000), end: at(90000), userEdited: true)
    night.adjustedStart = at(80000)
    if !legacy {
        try await store.save(night, for: token)
        _ = try await takeRanges(store, token)
    }
    let prior = try #require(await store.sleep(from: at(80000), to: at(90000), source: token.id).first)
    night.adjustedStart = at(84000)
    night.end = at(86000)
    try await store.save(night, for: token, replacing: prior)
    #expect(try await takeRanges(store, token) == [at(80000)...at(90000), at(84000)...at(86000)])
    let short = night
    night.end = at(94000)
    try await store.save(night, for: token, replacing: short)
    #expect(try await takeRanges(store, token) == [at(84000)...at(86000), at(84000)...at(94000)])
    try await store.deleteSleep(start: night.start, for: token)
    #expect(try await takeRanges(store, token) == [at(84000)...at(94000)])
    await store.close()
}

@Test(arguments: [false, true])
func shortenedWorkoutKeepsOldEndAndDeletionUsesLastEnd(legacy: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(legacy ? """
        INSERT INTO workout(deviceId,startTs,endTs,sport,source)
            VALUES ('my-whoop',81000,92000,'Run','manual'),('foreign',81000,108000,'Run','manual');
        """ : "")
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    var workout = StoredWorkout(id: UUID(), start: at(81000), end: at(92000), sport: "Run", origin: "manual")
    if legacy {
        workout = try #require(await store.workouts(from: at(0), to: at(120000), source: token.id).first)
    } else {
        try await store.save(workout, for: token)
        _ = try await takeRanges(store, token)
    }
    workout.end = at(85000)
    try await store.save(workout, for: token)
    #expect(try await takeRanges(store, token) == [at(81000)...at(92000), at(81000)...at(85000)])
    try await store.deleteWorkout(id: workout.id, for: token)
    #expect(try await takeRanges(store, token) == [at(81000)...at(85000)])
    await store.close()
}

@Test func deletingUnmodifiedLegacySleepAndTrainingRequeuesOriginalIntervals() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let liftID = UUID()
    try box.seed("""
        INSERT INTO sleepSession(deviceId,startTs,endTs,startTsAdjusted)
            VALUES ('my-whoop',82000,90000,80000);
        INSERT INTO workout(deviceId,startTs,endTs,sport,source,notes)
            VALUES ('my-whoop',5000,6200,'Run','manual',NULL),
                   ('my-whoop',15000,17500,'Strength Training','manual','Press');
        INSERT INTO liftSession(id,deviceId,startTs,endTs,sport,programName)
            VALUES ('\(liftID.uuidString)','my-whoop',15000,17500,'Strength Training','Press');
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    try await store.deleteSleep(start: at(82000), for: token)
    let run = try #require(await store.workouts(from: at(0), to: at(10000), source: token.id).first)
    try await store.deleteWorkout(id: run.id, for: token)
    try await store.deleteWorkout(id: liftID, for: token)
    #expect(try await takeRanges(store, token) == [at(80000)...at(90000), at(5000)...at(6200), at(15000)...at(17500)])
    await store.close()
}
