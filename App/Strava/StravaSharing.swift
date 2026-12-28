import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Observation

/// One account, one source, one worker. Only an explicit user action can authorize posting.
/// The app can start offline and all training operations remain local.
@MainActor @Observable
final class StravaSharing {
    private(set) var available = false
    private(set) var differentOwner = false
    private(set) var connected = false
    enum SignInPhase { case idle, waiting, saving }
    private(set) var signInPhase = SignInPhase.idle
    var signingIn: Bool { signInPhase != .idle }
    private(set) var busy = false
    private(set) var reconnectNeeded = false
    private(set) var unreadableRegistration = false
    private(set) var damagedQueue = false
    private(set) var choices = RunPermissions()
    private(set) var posts: [RunPost] = []
    private(set) var lastPosted: Date?
    var message: String?

    @ObservationIgnored let signIn: any StravaLogin
    @ObservationIgnored private let vault: any StravaAccountStore
    @ObservationIgnored let dispatcher: any RunDispatcher
    @ObservationIgnored let api: StravaAPI
    @ObservationIgnored private var session: SourceSession?
    @ObservationIgnored private var owner: StravaOwner?
    @ObservationIgnored private(set) var account: StravaAccount?
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored var requiresReconciliation = true
    @ObservationIgnored private var dirty = false
    @ObservationIgnored private var revision = 0
    @ObservationIgnored private var disabled = true

    init(vault: any StravaAccountStore = StravaVault(), dispatcher: any RunDispatcher = StravaTransfers.shared,
         api: StravaAPI = .live, signIn: any StravaLogin = StravaSignIn()) {
        self.signIn = signIn
        self.vault = vault
        self.dispatcher = dispatcher
        self.api = api
    }

    #if targetEnvironment(simulator)
    /// Only for rendering the disconnected and connected settings in an isolated QA library.
    func preview(connected: Bool) {
        guard disabled, owner == nil, account == nil else { return }
        available = true
        self.connected = connected
        guard connected else { return }
        let today = Date.now
        let start = today.addingTimeInterval(-2_340)
        choices.set(.automatic, enabled: true, at: today.addingTimeInterval(-86_400))
        if let sharing = choices.forRun(start: start) {
            var post = RunPost(id: UUID(), sharing: sharing, start: start)
            post.retryAt = today.addingTimeInterval(300)
            posts = [post]
        }
        lastPosted = today.addingTimeInterval(-92_100)
    }
    #endif

    func bind(_ session: SourceSession, original: Bool, testing: Bool, offline: Bool) {
        self.session = session
        requiresReconciliation = true
        disabled = testing || session.store.isIsolated
        owner = StravaOwner(session: session, original: original, allowed: !disabled)
        available = owner != nil && !offline
        guard !disabled else {
            if !testing && vault.registered {
                worker = Task { _ = await dispatcher.reconcile(keeping: [], preserveReceipts: true) }
            }
            return
        }
        dispatcher.onChange = { [weak self] in self?.refresh() }
        refresh()
    }

    func stop() async {
        let wasActive = !disabled && (account != nil || vault.registered)
        disabled = true
        available = false
        revision += 1
        signIn.cancel()
        dispatcher.onChange = nil
        await stopWorker()
        if wasActive { _ = await dispatcher.reconcile(keeping: [], preserveReceipts: true) }
        session = nil
        owner = nil
        apply(nil)
        posts = []
        busy = false
        signInPhase = .idle
        reconnectNeeded = false
        message = nil
    }

    private func apply(_ link: StravaAccount?) {
        differentOwner = link != nil && link?.owner != owner
        account = differentOwner ? nil : link
        unreadableRegistration = false
        reconnectNeeded = account?.needsAuthorization == true
        if account == nil { damagedQueue = false }
        connected = account != nil
        choices = account?.choices ?? RunPermissions()
        lastPosted = account?.lastPosted
    }

    private func restore() async throws {
        guard !disabled, account == nil, vault.registered else { return }
        let current = revision
        let link = try await vault.load()
        guard revision == current, !disabled, !Task.isCancelled else { throw CancellationError() }
        apply(link)
    }

    /// Never block a run on Strava or perform a network request in the save path.
    func consent(for record: TrainingRecord, session: SourceSession) async -> RunSharing? {
        guard available, session.token == self.session?.token, StravaRun.isEligible(record) else { return nil }
        do {
            try await restore()
            // A run can finish while an unrelated item is removed. The saved grant
            // is always intersected with current permissions before any transfer.
            guard available, session.token == self.session?.token else { return nil }
            return account?.choices.forRun(start: record.start)
        } catch {
            message = "Your run stays on this iPhone. Check the Strava connection."
            return nil
        }
    }

    func connect(_ client: StravaClient) async {
        guard !connected, !differentOwner, !vault.registered else { refresh(); return }
        await authorize(client)
    }

    func reconnect() async {
        guard let link = account else { return }
        await authorize(link.client)
    }

    private func authorize(_ client: StravaClient) async {
        guard !disabled, available, let owner, !busy, let session else { return }
        busy = true
        signInPhase = .waiting
        message = nil
        let current = revision
        defer {
            if revision == current {
                busy = false
                signInPhase = .idle
                refresh()
            }
        }
        await stopWorker()
        do {
            try await session.check()
            guard current == revision, signInPhase == .waiting, !Task.isCancelled else { return }
            let code = try await signIn.start(client)
            guard current == revision, signInPhase == .waiting, !Task.isCancelled else { return }
            let data = try await api.request(client.token(code: code))
            let grant = try StravaGrant.parse(data, now: Date())
            try await session.check()
            guard current == revision, signInPhase == .waiting, !Task.isCancelled else { return }
            var link: StravaAccount
            var pending: [RunPost] = []
            if var existing = account {
                guard existing.grant.athlete == grant.athlete, existing.client == client else {
                    message = "That’s a different athlete. Sign in with the original Strava account."
                    return
                }
                pending = try await queue(session)
                existing.grant = grant
                existing.needsAuthorization = nil
                existing.refreshRequired = false
                link = existing
            } else {
                link = StravaAccount(installation: UUID(), owner: owner, client: client, grant: grant)
            }
            // Keep the queue and saved authorization untouched until the last
            // cancellable read finishes. No suspension between the check and commit.
            guard current == revision, signInPhase == .waiting, !Task.isCancelled else { return }
            signInPhase = .saving
            try await resetDenials(pending, in: session)
            guard current == revision, !Task.isCancelled else { return }
            try await save(link)
            reconnectNeeded = false
        } catch is CancellationError { }
        catch { if revision == current, signingIn { show(error) } }
    }

    /// A new grant from the same athlete permits one fresh authentication cycle.
    /// Never turn an accepted ticket or uncertain attempt into a new upload.
    func resetDenials(_ pending: [RunPost], in session: SourceSession) async throws {
        for post in pending where post.authorizationDenied == true {
            if case .review = post.state { continue }
            var updated = post
            if case .sending(let id) = post.state {
                let transfer = RunTransfer(post: post.id, attempt: id, directory: dispatcher.directory)
                if transfer.outcome() == .unauthorized,
                   let next = RunUpload.next(post, result: .unauthorized, now: .now) {
                    updated = next
                }
            }
            updated.authorizationDenied = nil
            try await session.replacePost(post, with: updated)
        }
    }

    func cancelSignIn() {
        guard signInPhase == .waiting else { return }
        signInPhase = .idle
        signIn.cancel()
    }

    func change(_ choice: RunPermissions.Choice, to enabled: Bool) async {
        guard available, connected, !busy else { return }
        await edit { session, link in
            var updated = link
            updated.choices.set(choice, enabled: enabled, at: .now)
            // Stop unsafe work before persisting the change. If iOS terminates
            // mid-edit, no newly disallowed file is left waiting for a network.
            if !enabled {
                if choice == .automatic { await self.dispatcher.cancel(post: nil) }
                else {
                    let pending = try await self.queue(session)
                    let allowed = self.permittedTransfers(in: pending, account: updated)
                    _ = await self.dispatcher.reconcile(keeping: allowed, preserveReceipts: true)
                }
            }
            try await self.save(updated)
            if choice == .automatic, !enabled {
                try await self.clear(session)
            } else if !enabled {
                for post in try await self.queue(session) {
                    guard case .sending = post.state, let grant = updated.choices.allowed(post),
                          !(post.staged ?? post.sharing).isSubset(of: grant) else { continue }
                    // A definitive receipt should still resolve the attempted run.
                    if case .sending(let id) = post.state,
                       RunTransfer(post: post.id, attempt: id, directory: self.dispatcher.directory).outcome() != nil { continue }
                    var held = post
                    held.state = .review(.uncertain)
                    held.staged = nil
                    held.retryAt = nil
                    try await session.replacePost(post, with: held)
                }
            }
        }
    }

    func remove(_ post: RunPost) async {
        await edit { session, _ in
            await self.dispatcher.cancel(post: post.id)
            guard try await session.replacePost(post, with: nil) else {
                self.message = "The upload changed. Check its latest status."
                return
            }
        }
    }

    func deleted(_ id: UUID, in session: SourceSession) async {
        guard self.session?.token == session.token, !disabled, vault.registered else { return }
        await dispatcher.cancel(post: id)
        refresh()
    }

    private func clear(_ session: SourceSession) async throws {
        try await session.clearRunQueue()
        posts = []
        damagedQueue = false
    }

    func queue(_ session: SourceSession) async throws -> [RunPost] {
        do {
            let result = try await session.runQueue()
            damagedQueue = result.damaged
            return result.posts
        } catch {
            if !Task.isCancelled {
                _ = await dispatcher.reconcile(keeping: [], preserveReceipts: true)
                requiresReconciliation = true
            }
            throw error
        }
    }

    /// Recovery for a damaged Keychain item only. A locked phone is never
    /// mistaken for a broken credential, even after the confirmation dialog.
    func forgetUnreadable() async {
        guard unreadableRegistration, !disabled, !busy, let session else { return }
        let current = revision
        busy = true
        defer { if current == revision { busy = false; refresh() } }
        await stopWorker()
        do {
            try await session.check()
            do { _ = try await vault.load(); return }
            catch StravaError.unreadable { }
            guard current == revision else { return }
            await dispatcher.cancel(post: nil)
            try await vault.remove()
            guard current == revision else { return }
            apply(nil)
            try await clear(session)
            message = "Connection removed. Only this WHOOP history’s queue was cleared. Revoke access in Strava under My Apps."
        } catch { if current == revision { show(error) } }
    }

    func disconnect() async {
        await edit { session, link in
            // Withdraw local permission even if the phone cannot currently reach Strava.
            await self.dispatcher.cancel(post: nil)
            try await self.vault.remove()
            self.apply(nil)
            self.reconnectNeeded = false
            self.posts = []
            let cleaned = (try? await self.clear(session)) != nil
            do {
                var token = link.grant
                if token.expires <= .now {
                    let reply = try await self.api.request(link.client.refresh(token.refresh))
                    token = try StravaGrant.parse(reply, athlete: token.athlete, now: .now)
                }
                _ = try await self.api.request(StravaClient.revoke(token.access))
                self.message = cleaned ? "Disconnected. Saved access and queued runs were removed."
                    : "Disconnected. Couldn’t clear all local upload records."
            } catch {
                self.message = "Disconnected on this iPhone. Remove access in Strava under My Apps."
            }
        }
    }

    private func edit(_ action: @MainActor (SourceSession, StravaAccount) async throws -> Void) async {
        guard !busy, !disabled, let session else { return }
        let current = revision
        busy = true
        message = nil
        defer {
            if revision == current {
                busy = false
                refresh()
            }
        }
        await stopWorker()
        do {
            try await session.check()
            guard let account, current == revision else { return }
            try await action(session, account)
        } catch { if current == revision { show(error) } }
    }

    func save(_ value: StravaAccount) async throws {
        guard !disabled, value.owner == owner else { throw CancellationError() }
        let current = revision
        try await vault.save(value)
        guard !disabled, revision == current else { throw CancellationError() }
        apply(value)
    }

    func drain() async {
        await worker?.value
    }

    private func stopWorker() async {
        timer?.cancel()
        timer = nil
        worker?.cancel()
        await worker?.value
        worker = nil
    }

    func refresh() {
        guard !disabled, !busy, let session, vault.registered else { return }
        if worker != nil { dirty = true; return }
        timer?.cancel()
        timer = nil
        worker = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            defer { worker = nil }
            repeat {
                dirty = false
                do {
                    try await restore()
                    try await session.check()
                    guard !busy else { return }
                    guard let account, available else {
                        if requiresReconciliation {
                            _ = await dispatcher.reconcile(keeping: [], preserveReceipts: true)
                            requiresReconciliation = false
                        }
                        return
                    }
                    if !account.choices.enabled(.automatic) {
                        if requiresReconciliation {
                            await dispatcher.cancel(post: nil)
                            requiresReconciliation = false
                        }
                        try await clear(session)
                        return
                    }
                    if reconnectNeeded {
                        if requiresReconciliation {
                            _ = await dispatcher.reconcile(keeping: [], preserveReceipts: true)
                            requiresReconciliation = false
                        }
                    } else { try await deliver(session) }
                    posts = try await queue(session)
                    if !Task.isCancelled, !reconnectNeeded { scheduleRetry() }
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled else { return }
                    show(error)
                    if case StravaError.unreadable = error { unreadableRegistration = true }
                    if let failure = error as? StravaError, failure == .authorize || failure == .denied, var link = account {
                        reconnectNeeded = true
                        if link.needsAuthorization != true {
                            link.needsAuthorization = true
                            do { try await save(link) } catch { show(error) }
                        }
                        posts = (try? await queue(session)) ?? posts
                    }
                    if reconnectNeeded || account == nil {
                        _ = await dispatcher.reconcile(keeping: [], preserveReceipts: true)
                        requiresReconciliation = true
                    }
                }
            } while dirty && !Task.isCancelled && !busy
        }
    }

    private func scheduleRetry() {
        timer?.cancel()
        guard let date = Self.nextWake(for: posts, limit: account?.limitedUntil) else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow))) }
            catch { return }
            self?.refresh()
        }
    }

    /// A limit may apply to another run in the same batch. Its retry date
    /// still matters when the first run is removed. Receipts need no network.
    static func nextWake(for posts: [RunPost], limit: Date?) -> Date? {
        posts.compactMap { $0.wakeDate(limit: limit) }.min()
    }

    private func show(_ error: Error) {
        message = (error as? StravaError ?? .connection).localizedDescription
    }
}

extension RunPost {
    func wakeDate(limit: Date?) -> Date? {
        switch state {
        case .review: return nil
        case .sending: return retryAt
        case .queued, .processing:
            guard let retry = retryAt ?? limit else { return nil }
            return max(retry, limit ?? .distantPast)
        }
    }
}
