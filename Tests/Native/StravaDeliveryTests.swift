#if targetEnvironment(simulator)
import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOP

/// A real temporary database, a directory owned by this test, and no Internet or system credentials.
@MainActor
private final class TestDispatch: RunDispatcher {
    let directory: URL
    var onChange: (() -> Void)?
    var uploads: [RunTransfer] = []
    var activeTasks = Set<RunTransfer>()
    var requests: [URLRequest] = []

    init(root: URL) { directory = root.appending(path: "test-transfers") }
    func submit(_ transfer: RunTransfer, request: URLRequest) {
        activeTasks.insert(transfer)
        uploads.append(transfer)
        requests.append(request)
    }

    func reconcile(keeping allowed: Set<RunTransfer>, preserveReceipts: Bool) async -> Set<RunTransfer> {
        activeTasks.formIntersection(allowed)
        RunTransfer.sweep(directory, keeping: allowed, preserveReceipts: preserveReceipts)
        return activeTasks
    }
    func cancel(post: UUID?) async {
        for task in activeTasks where post == nil || task.post == post {
            activeTasks.remove(task)
            task.discard()
        }
    }

    func finish(_ result: RunUpload.Result) throws {
        let task = try #require(activeTasks.first)
        activeTasks.remove(task)
        try task.write(JSONEncoder().encode(result), to: task.receipt)
        try FileManager.default.removeItem(at: task.body)
        onChange?()
    }
}

@MainActor
private final class TestLogin: StravaLogin {
    weak var owner: StravaSharing?
    func cancelBeforeReturn() { owner?.cancelSignIn() }
    func start(_ client: StravaClient) async throws -> String { "test-code" }
    func receive(_ url: URL) {}
    func cancel() {}
}

private actor TestVault: StravaAccountStore {
    nonisolated let registered: Bool
    var saved: StravaAccount?
    init(link: StravaAccount?) {
        saved = link
        registered = link != nil
    }
    private var failure: StravaError?
    func fail(_ error: StravaError?) { failure = error }
    func load() throws -> StravaAccount? {
        if let failure { throw failure }
        return saved
    }
    func save(_ value: StravaAccount) { saved = value }
    func remove() { saved = nil; failure = nil }
}

private actor TestEndpoint {
    var requests = [URLRequest]()
    var scope = "activity:write"
    func setScope(_ value: String) { scope = value }
    func reply(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let url = try #require(request.url)
        let status = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        switch url.path {
        case "/oauth/token":
            let expires = Int(Date.now.timeIntervalSince1970) + 21_600
            return (Data(#"{"access_token":"rotated","refresh_token":"next","athlete":{"id":11},"scope":"\#(scope)","expires_at":\#(expires)}"#.utf8), status)
        case "/api/v3/uploads/982":
            return (Data(#"{"id":982,"activity_id":44}"#.utf8), status)
        case "/oauth/deauthorize": return (Data(), status)
        default: throw URLError(.unsupportedURL)
        }
    }
}

@MainActor
private struct RunContext {
    let root = FileManager.default.temporaryDirectory.appending(path: "RunDelivery-\(UUID())")
    let wire = TestEndpoint()
    let session: SourceSession
    let files: TestDispatch
    let vault: TestVault
    let service: StravaSharing
    let run: TrainingRecord

    init(expired: Bool = false, quiet: Bool = false, original: Bool = true, online: Bool = true,
         allFields: Bool = false, age: TimeInterval = 900) async throws {
        let store = try await StoreLocation.open(under: root)
        let source = Source(id: "test", model: "WHOOP", peripheralID: UUID())
        session = try await SourceSession.activate(source, in: store)
        let now = Date.now
        let date = now.addingTimeInterval(-age)
        let base = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: date,
                                  end: date.addingTimeInterval(600), meters: 1_520)
        let encoded = try JSONEncoder().encode(base)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object["recordedByNOOP"] = true
        run = try JSONDecoder().decode(TrainingRecord.self, from: JSONSerialization.data(withJSONObject: object))
        let client = try #require(StravaClient(id: "7", secret: "example"))
        let owner = try #require(StravaOwner(session: session, original: true, allowed: true))
        let token = StravaGrant(access: "first", refresh: "temporary", expires: now.addingTimeInterval(expired ? -30 : 1_500),
                                athlete: 11)
        var account = StravaAccount(installation: UUID(), owner: owner, client: client, grant: token)
        account.choices.set(.automatic, enabled: true, at: date.addingTimeInterval(-30))
        if allFields {
            for field in [RunPermissions.Choice.route, .heart, .useStravaVisibility] {
                account.choices.set(field, enabled: true, at: date.addingTimeInterval(-20))
            }
        }
        vault = TestVault(link: account)
        files = TestDispatch(root: root)
        let endpoint = wire
        let api = StravaAPI { try await endpoint.reply($0) }
        service = StravaSharing(vault: vault, dispatcher: files, api: api)
        service.bind(session, original: original, testing: quiet, offline: !online)
        await service.drain()
    }

    func record() async throws {
        let sharing = await service.consent(for: run, session: session)
        try await session.record(run, sharing: sharing)
        service.refresh()
        await service.drain()
    }

    /// Stage a prior process's local queue and completion without starting a URLSession.
    @discardableResult
    func stage(_ state: RunPost.State, offset: TimeInterval, receipt: RunUpload.Result? = nil) async throws -> RunPost {
        let start = run.start.addingTimeInterval(offset)
        let grant = try #require(service.choices.forRun(start: start))
        var post = RunPost(id: UUID(), sharing: grant, start: start)
        post.state = state
        try await session.set(JSONEncoder().encode(post), in: "strava.pending", for: post.id.uuidString)
        if case .sending(let attempt) = state, let receipt {
            let transfer = RunTransfer(post: post.id, attempt: attempt, directory: files.directory)
            try transfer.write(JSONEncoder().encode(receipt), to: transfer.receipt)
        }
        return post
    }

    func finish() async throws {
        await service.stop()
        await session.store.close()
        try FileManager.default.removeItem(at: root)
    }
}

@MainActor
struct StravaDeliveryTests {
    @Test func rotationUploadTicketPollThenSaveReplayDoesNotPostAgain() async throws {
        let c = try await RunContext(expired: true)
        try await c.record()
        let task = try #require(c.files.uploads.first)
        #expect(c.files.uploads.count == 1)
        #expect(task.body.deletingLastPathComponent().path == c.files.directory.path)
        #expect(FileManager.default.fileExists(atPath: task.body.path))
        #expect(c.files.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer rotated")
        #expect(await c.vault.saved?.grant.refresh == "next")
        for _ in 0..<8 { c.service.refresh() }
        await c.service.drain()
        #expect(c.files.uploads.count == 1)
        try c.files.finish(.pending(982))
        await c.service.drain()
        let post = try #require(c.service.posts.first)
        #expect(post.state == .processing(982))
        #expect(!FileManager.default.fileExists(atPath: task.receipt.path))
        var due = post
        due.retryAt = nil
        #expect(try await c.session.replacePost(post, with: due))
        c.service.refresh()
        await c.service.drain()
        #expect(c.service.lastPosted != nil)
        #expect(try await c.session.runPosts().isEmpty)
        try await c.record()
        #expect(c.files.uploads.count == 1)
        #expect(await c.wire.requests.map { $0.url?.path ?? "" } == ["/oauth/token", "/api/v3/uploads/982"])
        try await c.finish()
    }

    @Test func ambiguousUploadWaitsForReviewAndCannotBeAutoRetried() async throws {
        let c = try await RunContext()
        try await c.record()
        try c.files.finish(.uncertain)
        await c.service.drain()
        try await c.record()
        #expect(c.service.posts.first?.state == .review(.uncertain))
        #expect(c.files.uploads.count == 1)
        let item = try #require(c.service.posts.first)
        await c.service.remove(item)
        await c.service.drain()
        #expect(try await c.session.runPosts().isEmpty)
        #expect(try await c.session.loadRecorded(c.run.id) != nil)
        try await c.finish()
    }

    @Test func optOutCancelsInFlightAndPurgesWhileOffline() async throws {
        let c = try await RunContext()
        try await c.record()
        let task = try #require(c.files.uploads.first)
        await c.service.change(.automatic, to: false)
        await c.service.drain()
        #expect(c.files.activeTasks.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: task.body.path))
        #expect(try await c.session.runPosts().isEmpty)
        await c.service.change(.automatic, to: true)
        await c.service.drain()
        try await c.record()
        #expect(c.files.uploads.count == 1)
        #expect(await c.wire.requests.isEmpty)
        try await c.finish()
    }

    @Test func disconnectedRestoredAndPreviewLibrariesAreNeverSent() async throws {
        for (quiet, original, online) in [(true, true, true), (false, false, true), (false, true, false)] {
            let c = try await RunContext(quiet: quiet, original: original, online: online)
            try await c.record()
            #expect(!c.service.available)
            #expect(try await c.session.runPosts().isEmpty)
            #expect(c.files.uploads.isEmpty)
            #expect(await c.wire.requests.isEmpty)
            try await c.finish()
        }
    }

    @Test func narrowingAnyPermissionCancelsOfflineBytesAndHoldsTheRunForReview() async throws {
        for field in [RunPermissions.Choice.route, .heart, .useStravaVisibility] {
            let c = try await RunContext(allFields: true)
            try await c.record()
            let staged = try #require(c.files.uploads.first)
            #expect(FileManager.default.fileExists(atPath: staged.body.path))
            await c.service.change(field, to: false)
            await c.service.drain()
            #expect(c.files.activeTasks.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: staged.body.path))
            #expect(c.service.posts.first?.state == .review(.uncertain))
            await c.service.change(field, to: true)
            await c.service.drain()
            #expect(c.files.uploads.count == 1)
            try await c.finish()
        }
    }

    @Test func coldWakeSweepsAnOrphanAfterDeleteAndAFileCreatedBeforeClaim() async throws {
        let c = try await RunContext()
        try await c.record()
        let task = try #require(c.files.uploads.first)
        let orphan = RunTransfer(post: UUID(), attempt: UUID(), directory: c.files.directory)
        try orphan.write(Data([1]), to: orphan.body)
        try await c.session.store.deleteWorkout(id: c.run.id, for: c.session.token)
        let next = StravaSharing(vault: c.vault, dispatcher: c.files, api: c.service.api)
        next.bind(c.session, original: true, testing: false, offline: false)
        await next.drain()
        #expect(c.files.activeTasks.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: task.body.path))
        #expect(!FileManager.default.fileExists(atPath: orphan.body.path))
        #expect(c.files.uploads.count == 1)
        await next.stop()
        try await c.finish()
    }

    @Test func receiptDuringSourceSwitchStaysBoundToItsRunAndOnlyStatusIsFetched() async throws {
        let c = try await RunContext()
        try await c.record()
        c.files.onChange = nil
        try c.files.finish(.pending(982))
        await c.service.stop()
        c.service.bind(c.session, original: true, testing: false, offline: false)
        await c.service.drain()
        let post = try #require(c.service.posts.first)
        #expect(post.state == .processing(982))
        var due = post
        due.retryAt = nil
        #expect(try await c.session.replacePost(post, with: due))
        c.service.refresh()
        await c.service.drain()
        #expect(c.service.posts.isEmpty)
        #expect(c.files.uploads.count == 1)
        #expect(await c.wire.requests.map { $0.url?.path ?? "" } == ["/api/v3/uploads/982"])
        try await c.finish()
    }

    @Test func expiredRunsRespectSavedProofWithoutStartingAnotherRequest() async throws {
        let c = try await RunContext(age: 8 * 86_400)
        try await c.stage(.sending(UUID()), offset: 0, receipt: .done)
        try await c.stage(.sending(UUID()), offset: 1, receipt: .refused)
        try await c.stage(.sending(UUID()), offset: 2, receipt: .pending(982))
        try await c.stage(.processing(983), offset: 3)
        try await c.stage(.sending(UUID()), offset: 4, receipt: .unauthorized)
        try await c.stage(.queued, offset: 5)
        c.service.refresh()
        await c.service.drain()
        #expect(c.service.lastPosted != nil)
        #expect(c.service.posts.map(\.state) == [
            .review(.rejected), .review(.uncertain), .review(.uncertain), .review(.expired), .review(.expired)
        ])
        #expect(!c.service.reconnectNeeded)
        #expect(c.files.uploads.isEmpty)
        #expect(await c.wire.requests.isEmpty)
        try await c.finish()
    }

    @Test func newerReceiptsGateOlderWorkUntilTheLongestAccountLimit() async throws {
        let c = try await RunContext()
        let until = Date.now.addingTimeInterval(3_600)
        let ticket = try await c.stage(.processing(982), offset: 0)
        try await c.stage(.sending(UUID()), offset: 1, receipt: .retry(until))
        try await c.stage(.sending(UUID()), offset: 2, receipt: .retry(until.addingTimeInterval(-900)))
        c.service.refresh()
        await c.service.drain()
        let limit = try #require(c.service.account?.limitedUntil)
        #expect(limit == until)
        #expect(c.service.posts.first == ticket)
        #expect(c.service.posts.count == 3)
        #expect(c.service.posts.allSatisfy { $0.wakeDate(limit: limit) == until })
        #expect(StravaSharing.nextWake(for: c.service.posts, limit: limit) == until)
        #expect(c.files.uploads.isEmpty)
        #expect(await c.wire.requests.isEmpty)
        try await c.finish()
    }

    @Test func coldWakeDoesNotKeepAnUploadAfterGrantNarrowedDuringTermination() async throws {
        let c = try await RunContext(allFields: true)
        try await c.record()
        var value = try #require(await c.vault.saved)
        value.choices.set(.route, enabled: false, at: .now)
        await c.vault.save(value)
        let next = StravaSharing(vault: c.vault, dispatcher: c.files, api: c.service.api)
        next.bind(c.session, original: true, testing: false, offline: false)
        await next.drain()
        #expect(c.files.activeTasks.isEmpty)
        #expect(next.posts.first?.state == .review(.uncertain))
        await next.stop()
        try await c.finish()
    }

    @Test func networkBackoffBeforeFirstUnauthorizedGetsOneRotation() async throws {
        let c = try await RunContext()
        try await c.record()
        try c.files.finish(.offline)
        await c.service.drain()
        var post = try #require(c.service.posts.first)
        var due = post
        due.retryAt = nil
        #expect(try await c.session.replacePost(post, with: due))
        c.service.refresh()
        await c.service.drain()
        try c.files.finish(.unauthorized)
        await c.service.drain()
        #expect(!c.service.reconnectNeeded)
        post = try #require(c.service.posts.first)
        due = post
        due.retryAt = nil
        #expect(try await c.session.replacePost(post, with: due))
        c.service.refresh()
        await c.service.drain()
        #expect(c.files.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer rotated")
        try c.files.finish(.unauthorized)
        await c.service.drain()
        #expect(c.service.reconnectNeeded)
        #expect(await c.vault.saved?.needsAuthorization == true)
        let initialCount = c.files.uploads.count
        let calls = await c.wire.requests.count
        await c.service.stop()
        let denied = try #require(try await c.session.runPosts().first)
        var ready = denied
        ready.retryAt = nil
        #expect(try await c.session.replacePost(denied, with: ready))
        c.service.bind(c.session, original: true, testing: false, offline: false)
        await c.service.drain()
        #expect(c.service.reconnectNeeded)
        #expect(c.files.uploads.count == initialCount)
        #expect(await c.wire.requests.count == calls)
        try await c.service.resetDenials([ready], in: c.session)
        let reset = try #require(try await c.session.runPosts().first)
        #expect(reset.authorizationDenied == nil && reset.state == .queued)
        try await c.finish()
    }

    @Test func damagedQueueNeverBlocksNarrowingOrRetainsUnverifiableFiles() async throws {
        let c = try await RunContext(allFields: true)
        try await c.record()
        let transfer = try #require(c.files.uploads.first)
        let bad = UUID()
        try await c.session.set(Data([0]), in: "strava.pending", for: bad.uuidString)
        let orphan = RunTransfer(post: bad, attempt: UUID(), directory: c.files.directory)
        try orphan.write(Data([1]), to: orphan.body)
        c.files.activeTasks.insert(orphan)
        await c.service.change(.route, to: false)
        await c.service.drain()
        #expect(c.files.activeTasks.isEmpty)
        #expect(c.service.damagedQueue)
        #expect(c.service.posts.first?.state == .review(.uncertain))
        #expect(!FileManager.default.fileExists(atPath: orphan.body.path))
        #expect(!FileManager.default.fileExists(atPath: transfer.body.path))
        transfer.complete(.done)
        #expect(transfer.outcome() == nil)
        await c.service.stop()
        c.service.bind(c.session, original: true, testing: false, offline: false)
        await c.service.drain()
        #expect(c.service.damagedQueue && c.files.uploads.count == 1)
        await c.service.change(.automatic, to: false)
        await c.service.drain()
        #expect(!c.service.damagedQueue)
        #expect(try await c.session.runPosts().isEmpty)
        #expect(try await c.session.loadRecorded(c.run.id) != nil)
        try await c.finish()
    }

    @Test func lockedAndCorruptCredentialsRequireDifferentRecovery() async throws {
        let c = try await RunContext()
        try await c.record()
        await c.service.stop()
        await c.vault.fail(.storage)
        c.service.bind(c.session, original: true, testing: false, offline: false)
        await c.service.drain()
        #expect(!c.service.unreadableRegistration)
        await c.service.forgetUnreadable()
        #expect(await c.vault.saved != nil)
        await c.vault.fail(.unreadable)
        c.service.refresh()
        await c.service.drain()
        #expect(c.service.unreadableRegistration)
        // Conditions can change while the confirmation is on screen.
        await c.vault.fail(.storage)
        await c.service.forgetUnreadable()
        await c.service.drain()
        #expect(await c.vault.saved != nil)
        await c.vault.fail(.unreadable)
        c.service.refresh()
        await c.service.drain()
        await c.service.forgetUnreadable()
        await c.service.drain()
        #expect(await c.vault.saved == nil)
        #expect(!c.service.unreadableRegistration)
        #expect(try await c.session.runPosts().isEmpty)
        #expect(try await c.session.loadRecorded(c.run.id) != nil)
        #expect(await c.wire.requests.isEmpty)
        try await c.finish()
    }

    @Test func disappearingTransferEndsInReviewWithoutAnotherSubmission() async throws {
        let c = try await RunContext()
        try await c.record()
        let task = try #require(c.files.uploads.first)
        c.files.activeTasks.remove(task)
        let post = try #require(c.service.posts.first)
        var elapsed = post
        elapsed.retryAt = Date().addingTimeInterval(-60)
        #expect(try await c.session.replacePost(post, with: elapsed))
        c.service.refresh()
        await c.service.drain()
        #expect(c.service.posts.first?.state == .review(.uncertain))
        #expect(c.files.uploads.count == 1)
        #expect(!FileManager.default.fileExists(atPath: task.body.path))
        try await c.finish()
    }

    @Test func newSignInDoesNotEnableAnySharing() async throws {
        let c = try await RunContext()
        await c.service.stop()
        let vault = TestVault(link: nil)
        let service = StravaSharing(vault: vault, dispatcher: c.files, api: c.service.api, signIn: TestLogin())
        service.bind(c.session, original: true, testing: false, offline: false)
        let client = try #require(StravaClient(id: "7", secret: "example"))
        await service.connect(client)
        #expect(service.connected && !service.signingIn)
        #expect(!service.choices.enabled(.automatic) && !service.choices.enabled(.heart))
        #expect(!service.choices.enabled(.route) && !service.choices.enabled(.useStravaVisibility))
        #expect(service.choices.forRun(start: Date().addingTimeInterval(300)) == nil)
        #expect(c.files.uploads.isEmpty)
        #expect(await c.wire.requests.map { $0.url?.path } == ["/oauth/token"])
        await service.stop()
        try await c.finish()
    }

    @Test func lostWriteScopePausesAcrossRestartAndCancellationKeepsTheHold() async throws {
        let c = try await RunContext(expired: true)
        await c.wire.setScope("activity:read")
        try await c.record()
        let held = try #require(c.service.posts.first)
        #expect(held.state == .queued)
        #expect(c.service.reconnectNeeded)
        #expect(await c.vault.saved?.needsAuthorization == true)
        #expect(c.files.uploads.isEmpty)
        await c.service.stop()
        await c.wire.setScope("activity:write")
        let endpoint = c.wire
        let login = TestLogin()
        let api = StravaAPI { request in
            let result = try await endpoint.reply(request)
            await login.cancelBeforeReturn()
            return result
        }
        let service = StravaSharing(vault: c.vault, dispatcher: c.files, api: api, signIn: login)
        login.owner = service
        service.bind(c.session, original: true, testing: false, offline: false)
        await service.drain()
        #expect(service.reconnectNeeded)
        #expect(await endpoint.requests.count == 1)
        await service.reconnect()
        await service.drain()
        #expect(!service.signingIn && service.reconnectNeeded)
        #expect(await c.vault.saved?.grant.access == "first")
        #expect(await c.vault.saved?.needsAuthorization == true)
        #expect(try await c.session.runPosts() == [held])
        #expect(c.files.uploads.isEmpty)
        login.owner = nil
        await service.reconnect()
        await service.drain()
        #expect(!service.reconnectNeeded && !service.signingIn)
        #expect(await c.vault.saved?.grant.access == "rotated")
        #expect(c.files.uploads.map(\.post) == [held.id])
        await service.stop()
        try await c.finish()
    }

    @Test func unreadableSignInRemovesOnlySelectedHistoryQueue() async throws {
        let c = try await RunContext()
        let pending = try await c.stage(.queued, offset: 0)
        await c.service.stop()
        let next = try await SourceSession.activate(
            Source(id: "another", model: "WHOOP", peripheralID: UUID()), in: c.session.store)
        try await next.set(JSONEncoder().encode(pending), in: "strava.pending", for: pending.id.uuidString)
        await c.vault.fail(.unreadable)
        c.service.bind(next, original: true, testing: false, offline: false)
        await c.service.drain()
        await c.service.forgetUnreadable()
        await c.service.drain()
        #expect(try await next.runPosts().isEmpty)
        #expect(c.service.message?.contains("Only this WHOOP history") == true)
        await c.service.stop()
        let original = try await SourceSession.activate(c.session.source, in: c.session.store)
        #expect(try await original.runPosts() == [pending])
        #expect(await c.wire.requests.isEmpty)
        #expect(c.files.uploads.isEmpty)
        try await c.finish()
    }

    @Test func disconnectClearsLocalAccessAndRevokesExactlyOnce() async throws {
        let c = try await RunContext()
        try await c.record()
        await c.service.disconnect()
        await c.service.drain()
        #expect(!c.service.connected)
        #expect(await c.vault.saved == nil)
        #expect(try await c.session.runPosts().isEmpty)
        #expect(c.files.activeTasks.isEmpty)
        #expect(await c.wire.requests.map { $0.url?.path ?? "" } == ["/oauth/deauthorize"])
        try await c.finish()
    }
}
#endif
