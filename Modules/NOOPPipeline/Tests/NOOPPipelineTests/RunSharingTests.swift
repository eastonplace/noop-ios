import Foundation
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOPPipeline

struct RunSharingTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000.125)
    private var grant: RunSharing {
        RunSharing(id: UUID(), since: now.addingTimeInterval(-1), route: false, heart: true)
    }

    private func run(_ offset: Double = 0, sport: String = "Running", native: Bool = true) throws -> TrainingRecord {
        let start = now.addingTimeInterval(offset)
        let record = TrainingRecord(id: UUID(), title: "Private", sport: sport, start: start,
                                    end: start.addingTimeInterval(600), seconds: 600, note: "Private note")
        guard native else { return record }
        // Model a native receipt without relaxing Training's restricted provenance setter.
        let data = try JSONEncoder().encode(record)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["recordedByNOOP"] = true
        return try JSONDecoder().decode(TrainingRecord.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func failedSaveRollsBackBothRowsAndOnlyOneConcurrentClaimWins() async throws {
        let c = try await Context()
        let run = try run(), consent = grant
        let row = StoredWorkout(id: run.id, start: run.start, end: run.end, sport: run.sport, origin: "noop")
        let post = RunPost(id: run.id, sharing: consent, start: run.start)
        let bytes = try JSONEncoder().encode(post)
        // Invalid companion metadata fails after both inserts, before commit.
        await #expect(throws: StorageError.invalid("identifier")) {
            try await c.store.save(row, for: c.client.token, blobs: [.init(namespace: "finished", id: "", data: nil)],
                                   newRunPost: bytes)
        }
        #expect(try await c.client.runPosts().isEmpty)
        #expect(try await c.store.workouts(from: run.start, to: run.end, source: c.client.id).isEmpty)
        try await c.client.record(run, sharing: consent)
        let wins = try await withThrowingTaskGroup(of: Bool.self) { tasks in
            for _ in 0..<8 {
                tasks.addTask {
                    var claim = post
                    claim.state = .sending(UUID())
                    return try await c.client.replacePost(post, with: claim)
                }
            }
            var count = 0
            for try await won in tasks where won { count += 1 }
            return count
        }
        #expect(wins == 1)
        try await c.finish()
    }

    @Test func unreadableQueueEntriesCannotAuthorizeFilesOrPreventRevocation() async throws {
        let c = try await Context()
        let valid = try run()
        try await c.client.record(valid, sharing: grant)
        let items = (0..<130).map { i in BlobChange(namespace: "strava.pending", id: "bad-\(i)", data: Data([1])) }
        try await c.store.putBlobs(items, for: c.client.token)
        let jobs = try await c.client.runQueue()
        #expect(jobs.damaged)
        #expect(jobs.posts.map(\.id) == [valid.id])
        await #expect(throws: DecodingError.self) { try await c.client.runPosts() }
        try await c.client.clearRunQueue()
        #expect(try await c.client.runPosts().isEmpty)
        #expect(try await c.client.loadRecorded(valid.id) != nil)
        try await c.finish()
    }

    @Test func firstSaveOnlyAndExactCallbackFence() async throws {
        let c = try await Context()
        var item = try run()
        let scope = grant
        try await c.client.record(item, sharing: scope)
        let initial = try #require(await c.client.runPosts().first)
        #expect(initial == RunPost(id: item.id, sharing: scope, start: item.start))
        #expect(initial.sharing.privateOnly && initial.attempts == 0 && initial.retryAt == nil)
        let raw = try #require(await c.client.data(in: "strava.pending", for: item.id.uuidString))
        #expect(!String(decoding: raw, as: UTF8.self).contains("Private"))
        let different = RunPost(id: item.id, sharing: grant, start: item.start)
        #expect(try await !c.client.replacePost(initial, with: different))
        var sending = initial
        sending.attempts = 1
        sending.state = .sending(UUID())
        #expect(try await c.client.replacePost(initial, with: sending))
        item.note = "Edited"
        try await c.client.record(item, sharing: grant)
        #expect(try await c.client.runPosts() == [sending])
        #expect(try await !c.client.replacePost(initial, with: nil))
        var processing = sending
        processing.state = .processing(8_000_000_000)
        processing.retryAt = now.addingTimeInterval(90)
        #expect(try await c.client.replacePost(sending, with: processing))
        #expect(try await c.client.replacePost(processing, with: nil))
        #expect(try await !c.client.replacePost(processing, with: sending))
        try await c.client.record(item, sharing: scope)
        #expect(try await c.client.runPosts().isEmpty)
        try await c.finish()
    }

    @Test func preconsentOfflineAndNonRunSavesNeverBackfill() async throws {
        let c = try await Context()
        let offline = try run()
        try await c.client.record(offline)
        try await c.client.record(offline, sharing: grant)
        try await c.client.record(run(-1), sharing: grant)
        try await c.client.record(run(-2), sharing: grant)
        try await c.client.record(run(30, sport: "Cycling"), sharing: grant)
        try await c.client.record(run(60, native: false), sharing: grant)
        #expect(try await c.client.runPosts().isEmpty)
        for source in [Source(id: "local", model: "WHOOP"),
                       Source(id: "history", model: "5", peripheralID: UUID(), kind: "historyBLE")] {
            let active = try await SourceSession.activate(source, in: c.store)
            let item = try run()
            try await active.record(item, sharing: grant)
            #expect(try await active.data(in: "strava.pending", for: item.id.uuidString) == nil)
        }
        let prior = try #require(await c.store.currentToken())
        let token = try await c.store.openOffline(c.client.source, replacing: prior)
        let resumed = try SourceSession(store: c.store, source: c.client.source, token: token)
        let saved = try run(120)
        try await resumed.record(saved, sharing: grant)
        try await c.store.allowReconnect(for: token)
        try await resumed.record(saved, sharing: grant)
        #expect(try await resumed.runPosts().isEmpty)
        try await c.finish()
    }

    @Test func restartDeletionAndRestoreCannotResurrectJobs() async throws {
        let c = try await Context()
        let first = try run(), second = try run(1800, sport: "Treadmill run")
        let scope = RunSharing(id: UUID(), since: now.addingTimeInterval(-60), route: true, heart: false, privateOnly: false)
        try await c.client.record(second, sharing: scope)
        try await c.client.record(first, sharing: scope)
        let posts = try await c.client.runPosts()
        #expect(posts.map(\.id) == [first.id, second.id])
        let old = try #require(posts.first)
        let reactivated = try await SourceSession.activate(c.client.source, in: c.store)
        await #expect(throws: StorageError.staleSource) { try await c.client.replacePost(old, with: nil) }
        try await c.store.deleteWorkout(id: first.id, for: reactivated.token)
        #expect(try await !reactivated.replacePost(old, with: old))
        await #expect(throws: StorageError.protectedRecord) { try await reactivated.record(first, sharing: scope) }
        await c.store.close()
        let reopened = try await StoreLocation.open(under: c.root)
        let active = try #require(await SourceSession.current(in: reopened))
        #expect(try await active.runPosts().map(\.id) == [second.id])
        let archive = c.root.appending(path: "backup")
        try await reopened.backup(to: archive)
        try await reopened.restoreOnRestart(from: archive, for: active.token)
        await reopened.close()
        let restored = try await StoreLocation.open(under: c.root)
        let copy = try #require(await SourceSession.current(in: restored))
        #expect(try await copy.runPosts().isEmpty)
        #expect(try await copy.loadRecorded(second.id) == second)
        await restored.close()
        try await c.finish()
    }
}

extension RunSharingTests {
    @Test func stagedPermissionCannotChangeEpochOrWidenAndIsFrozenOnTheWire() async throws {
        let c = try await Context()
        let scope = grant
        try await c.client.record(run(), sharing: scope)
        let queued = try #require(await c.client.runPosts().first)
        #expect(queued.authorizationDenied == nil && queued.staged == nil)
        let minimal = RunSharing(id: scope.id, since: scope.since, route: false, heart: false)
        #expect(minimal.isSubset(of: scope))
        #expect(!scope.isSubset(of: minimal))
        var sending = queued
        sending.state = .sending(UUID())
        for invalid in [
            grant,
            RunSharing(id: scope.id, since: now, route: false, heart: false),
            RunSharing(id: scope.id, since: scope.since, route: true, heart: false),
            RunSharing(id: scope.id, since: scope.since, route: false, heart: false, privateOnly: false)
        ] {
            sending.staged = invalid
            #expect(!invalid.isSubset(of: scope))
            #expect(try await !c.client.replacePost(queued, with: sending))
        }
        sending.staged = minimal
        var early = queued
        early.staged = minimal
        #expect(try await !c.client.replacePost(queued, with: early))
        #expect(try await c.client.replacePost(queued, with: sending))
        for scope in [nil, scope] {
            var mutated = sending
            mutated.staged = scope
            #expect(try await !c.client.replacePost(sending, with: mutated))
        }
        var retry = sending
        retry.staged = nil
        retry.state = .queued
        retry.authorizationDenied = true
        retry.attempts += 1
        #expect(try await c.client.replacePost(sending, with: retry))
        #expect(try await c.client.runPosts() == [retry])
        try await c.finish()
    }

    @Test func cancellationReleasesOnlyItsOwnUnsubmittedClaim() async throws {
        let c = try await Context()
        try await c.client.record(run(), sharing: grant)
        let queued = try #require(await c.client.runPosts().first)
        var sending = queued
        sending.state = .sending(UUID())
        sending.staged = queued.sharing
        sending.retryAt = now.addingTimeInterval(30)
        let claim = sending
        #expect(try await c.client.replacePost(queued, with: claim))
        var wrong = queued
        wrong.attempts += 1
        #expect(try await !c.client.rollbackClaim(claim, to: wrong))
        let other = RunPost(id: queued.id, sharing: grant, start: queued.start)
        #expect(try await !c.client.rollbackClaim(claim, to: other))
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await c.client.rollbackClaim(claim, to: queued)
        }
        #expect(try await cancelled.value)
        #expect(try await c.client.runPosts() == [queued])
        var newer = claim
        newer.state = .sending(UUID())
        #expect(try await c.client.replacePost(queued, with: newer))
        #expect(try await !c.client.rollbackClaim(claim, to: queued))
        #expect(try await c.client.replacePost(newer, with: nil))
        #expect(try await !c.client.rollbackClaim(newer, to: queued))
        #expect(try await c.client.runPosts().isEmpty)
        try await c.finish()
    }

    @Test func oldReceiptsDecodeButInvalidOrAcceptedStateCannotBecomeFreshUploads() async throws {
        let c = try await Context()
        let scope = grant
        let queued = RunPost(id: UUID(), sharing: scope, start: now)
        let key = queued.id.uuidString
        var old = queued
        old.state = .sending(UUID())
        let bytes = try JSONEncoder().encode(old)
        let json = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["staged"] == nil && json["authorizationDenied"] == nil)
        try await c.client.set(bytes, in: "strava.pending", for: key)
        #expect(try await c.client.runPosts() == [old])
        var accepted = old
        accepted.state = .processing(1)
        #expect(try await c.client.replacePost(old, with: accepted))
        #expect(try await !c.client.replacePost(accepted, with: queued))
        #expect(try await !c.client.rollbackClaim(accepted, to: queued))
        var malformed = old
        malformed.staged = grant
        try await c.client.save(malformed, in: "strava.pending", for: key)
        await #expect(throws: StorageError.invalid("run post")) { try await c.client.runPosts() }
        malformed.staged = nil
        malformed.state = .processing(0)
        try await c.client.save(malformed, in: "strava.pending", for: key)
        await #expect(throws: StorageError.invalid("run post")) { try await c.client.runPosts() }
        var unknown = json
        unknown["state"] = ["unexpected": [:] as [String: String]]
        try await c.client.set(JSONSerialization.data(withJSONObject: unknown), in: "strava.pending", for: key)
        await #expect(throws: DecodingError.self) { try await c.client.runPosts() }
        try await c.finish()
    }
}
