import Foundation
import Testing
@testable import NOOPStorage

@Test(arguments: [true, false])
func editsProtectOriginalKeysAndVisibleTimes(legacy: Bool) async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed(legacy ? """
        INSERT INTO sleepSession(deviceId,startTs,endTs,startTsAdjusted,userEdited)
            VALUES ('my-whoop-noop',79200,108000,82800,1);
        """ : "")
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(try await store.currentToken())
    if !legacy {
        var moved = StoredSleep(start: at(79200), end: at(108000), userEdited: true)
        moved.adjustedStart = at(82800)
        try await store.save(moved, for: token)
    }
    let prior = try #require(try await store.sleep(from: at(80000), to: at(109000), source: token.id).first)
    let before = try await store.editRevision(source: token.id)
    // Visible sleep starts at 23:00, yet a 22:00–22:30 nap would reuse its raw key.
    let collision = StoredSleep(start: at(79200), end: at(81000), userEdited: true, origin: "nap")
    await #expect(throws: StorageError.concurrentChange) {
        try await store.save(collision, for: token)
    }
    let overlapping = StoredSleep(start: at(81000), end: at(84000), userEdited: true, origin: "nap")
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(overlapping, for: token)
    }
    #expect(try await store.editRevision(source: token.id) == before)
    #expect(try await store.sleep(from: at(79000), to: at(109000), source: token.id) == [prior])
    let adjacent = StoredSleep(start: at(81000), end: at(82800), userEdited: true, origin: "nap")
    try await store.save(adjacent, for: token)
    var update = prior
    update.adjustedStart = at(81600)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(update, for: token, replacing: prior)
    }
    update.adjustedStart = at(83600)
    try await store.save(update, for: token, replacing: prior)
    let revision = try await store.editRevision(source: token.id)
    await #expect(throws: StorageError.concurrentChange) {
        try await store.save(prior, for: token, replacing: prior)
    }
    await #expect(throws: StorageError.concurrentChange) {
        try await store.deleteSleep(start: prior.start, for: token, dismissDay: "1970-01-02", expecting: prior)
    }
    #expect(try await store.editRevision(source: token.id) == revision)
    #expect(try await store.blob(namespace: "sleep.dismissed", id: "1970-01-02", source: token.id) == nil)
    try await store.deleteSleep(start: update.start, for: token, expecting: update)
    await #expect(throws: StorageError.concurrentChange) {
        try await store.save(prior, for: token, replacing: update)
    }
    #expect(try await store.sleep(from: at(79000), to: at(109000), source: token.id) == [adjacent])
    try await store.save(update, for: token, replacing: nil)
    #expect(try await store.sleep(from: at(79000), to: at(109000), source: token.id) == [update, adjacent])
    await store.close()
}
