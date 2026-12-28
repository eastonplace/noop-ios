import Foundation
import Testing
@_spi(Training) import NOOPStorage

@Test func workoutPagesCrossTiesMasksAndOwnersWithoutFetchingPayloads() async throws {
    let files = try Sandbox()
    defer { files.destroy() }
    try files.seed("""
        INSERT INTO workout(deviceId,startTs,endTs,sport,source) VALUES
          ('my-whoop',200,300,'Yoga','manual'), ('my-whoop',200,300,'Walk','manual'),
          ('my-whoop',200,300,'Run','manual'), ('my-whoop',199,300,'Ride','manual'),
          ('activity-file',200,300,'Paddle','file'), ('unrelated',210,310,'Swim','manual');
        """)
    let store = try HealthStore(url: files.db, legacyURL: files.legacy)
    let token = try #require(try await store.currentToken())
    let start = Date(timeIntervalSince1970: 200.25), end = start.addingTimeInterval(300)
    let prior = try await store.workouts(from: Date(timeIntervalSince1970: 0), to: end, source: token.id)
    for row in prior where ["Walk", "Yoga"].contains(row.sport) {
        try await store.deleteWorkout(id: row.id, for: token)
    }
    for sport in ["Run A", "Run B"] {
        try await store.save(StoredWorkout(id: UUID(), start: start, end: end, sport: sport, origin: "noop",
                                           payload: Data([1,2,3])), for: token)
    }
    var cursor: HealthStore.WorkoutCursor?
    var sports: [String] = []
    var hadMaskedPage = false
    repeat {
        let page = try await store.workoutPage(before: end, for: token, after: cursor, limit: 2)
        #expect(page.items.allSatisfy { $0.payload == nil })
        if page.items.isEmpty, page.next != nil { hadMaskedPage = true }
        sports += page.items.map(\.sport)
        cursor = page.next
    } while cursor != nil
    #expect(hadMaskedPage)
    #expect(sports.sorted() == ["Paddle", "Ride", "Run", "Run A", "Run B"])
    let first = try await store.workoutPage(before: end, for: token, limit: 1)
    let continuation = try #require(first.next)
    try await store.deleteWorkout(id: #require(first.items.first).id, for: token)
    await #expect(throws: StorageError.concurrentChange) {
        _ = try await store.workoutPage(before: end, for: token, after: continuation)
    }
    await store.close()
}
