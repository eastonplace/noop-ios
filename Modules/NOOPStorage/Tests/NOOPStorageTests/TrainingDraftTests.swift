import Foundation
import Testing
@testable import NOOPStorage

private struct RouteDraft: Codable {
    struct Session: Codable { let id: UUID, blocks: Int }
    let current: Session?
}

private extension HealthStore {
    // Fail the final draft write after the route mutations have run, as if the
    // disk ran out of space. A temporary trigger disappears on reopen.
    func rejectDraftWrite() throws {
        try db.exec("""
            CREATE TEMP TRIGGER stop_draft BEFORE INSERT ON blob
            WHEN NEW.namespace='training' AND NEW.id='training.draft.v1'
            BEGIN SELECT RAISE(ABORT, 'test draft write failure'); END
            """)
    }
}

@Test func routeCheckpointAndDiscardRollBackTogether() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let key = "training.draft.v1"
    let id = UUID()
    let route = "training.route.\(id.uuidString).0"
    let points = Data([1, 2, 3])
    let encoder = PropertyListEncoder()
    let old = try encoder.encode(RouteDraft(current: .init(id: id, blocks: 0)))
    let next = try encoder.encode(RouteDraft(current: .init(id: id, blocks: 1)))
    let empty = try encoder.encode(RouteDraft(current: nil))
    let first = try HealthStore(url: box.db)
    let token = try await first.activate(Source(id: "run", model: "WHOOP 4.0"))
    try await first.putBlob(old, namespace: "training", id: key, for: token)
    try await first.rejectDraftWrite()
    await #expect(throws: StorageError.self) {
        try await first.commitTrainingDraft(next, blocks: [route: points], removingRoute: nil, for: token)
    }
    await first.close()

    let second = try HealthStore(url: box.db)
    #expect(try await second.blob(namespace: "training", id: key, source: token.id) == old)
    #expect(try await second.blob(namespace: "training", id: route, source: token.id) == nil)
    try await second.commitTrainingDraft(next, blocks: [route: points], removingRoute: nil, for: token)
    try await second.rejectDraftWrite()
    await #expect(throws: StorageError.self) {
        try await second.commitTrainingDraft(empty, blocks: [:], removingRoute: id, for: token)
    }
    await second.close()

    let retry = try HealthStore(url: box.db)
    #expect(try await retry.blob(namespace: "training", id: key, source: token.id) == next)
    #expect(try await retry.blob(namespace: "training", id: route, source: token.id) == points)
    try await retry.commitTrainingDraft(empty, blocks: [:], removingRoute: id, for: token)
    #expect(try await retry.blob(namespace: "training", id: key, source: token.id) == empty)
    #expect(try await retry.blob(namespace: "training", id: route, source: token.id) == nil)
    await retry.close()
}

@Test func routeCleanupOnlyRemovesMatchingSourceAndSessionIncludingUnlistedBlocks() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let first = try await store.activate(Source(id: "other", model: "WHOOP 4.0"))
    let id = UUID(), other = UUID()
    let unlisted = "training.route.\(id.uuidString).4"
    let unrelated = "training.route.\(other.uuidString).0"
    let points = Data([4, 5])
    try await store.putBlob(points, namespace: "training", id: unlisted, for: first)
    let token = try await store.activate(Source(id: "current", model: "WHOOP 5"))
    let draft = try PropertyListEncoder().encode(RouteDraft(current: .init(id: id, blocks: 0)))
    let empty = try PropertyListEncoder().encode(RouteDraft(current: nil))
    try await store.putBlob(draft, namespace: "training", id: "training.draft.v1", for: token)
    try await store.putBlob(points, namespace: "training", id: unlisted, for: token)
    try await store.putBlob(points, namespace: "training", id: unrelated, for: token)
    await #expect(throws: StorageError.staleSource) {
        try await store.commitTrainingDraft(empty, blocks: [:], removingRoute: id, for: first)
    }
    await #expect(throws: StorageError.concurrentChange) {
        try await store.commitTrainingDraft(empty, blocks: [:], removingRoute: other, for: token)
    }
    await #expect(throws: StorageError.self) {
        try await store.commitTrainingDraft(draft, blocks: [unrelated: Data()], removingRoute: nil, for: token)
    }
    try await store.commitTrainingDraft(empty, blocks: [:], removingRoute: id, for: token)
    #expect(try await store.blob(namespace: "training", id: unlisted, source: token.id) == nil)
    #expect(try await store.blob(namespace: "training", id: unrelated, source: token.id) == points)
    #expect(try await store.blob(namespace: "training", id: unlisted, source: first.id) == points)
    await store.close()
}
