import Foundation
import NOOPPipeline
import NOOPTraining

extension StravaSharing {
    /// Reconcile completed transfers before starting fresh ones. There is no polling while
    /// the OS is holding an upload for connectivity, or while the queue is empty.
    func deliver(_ session: SourceSession) async throws {
        let pending = try await queue(session)
        guard let account else { return }
        let allowed = permittedTransfers(in: pending, account: account)
        let active: Set<RunTransfer>
        let hasUploads = pending.contains(where: \.isSending)
        if requiresReconciliation || damagedQueue || hasUploads {
            active = await dispatcher.reconcile(keeping: allowed, preserveReceipts: true)
            requiresReconciliation = false
        } else { active = [] }
        guard !pending.isEmpty else { return }
        // An earlier run may be due before a newer run's rate-limit receipt is read.
        // Resolve every local outcome first, preserving chronological order within each group.
        let batch = hasUploads ? pending.sorted { $0.isSending && !$1.isSending } : pending
        for post in batch {
            try Task.checkCancellation()
            guard let link = self.account, available, link.needsAuthorization != true else { return }
            guard let permission = link.choices.allowed(post) else {
                try await session.replacePost(post, with: nil)
                await dispatcher.cancel(post: post.id)
                continue
            }
            if case .review = post.state { continue }
            let expired = post.uploadExpired
            if case .sending(let attempt) = post.state {
                let transfer = RunTransfer(post: post.id, attempt: attempt, directory: dispatcher.directory)
                if let result = transfer.outcome() {
                    // The deadline bars new network requests, not proof of delivery.
                    switch (expired, result) {
                    case (true, .pending):
                        try await hold(post, reason: .uncertain, session: session)
                    case (true, .unauthorized), (true, .offline):
                        try await hold(post, reason: .expired, session: session)
                    default:
                        try await apply(result, to: post, in: session)
                    }
                    transfer.discard()
                } else if !allowed.contains(transfer) {
                    try await hold(post, reason: .uncertain, session: session)
                    transfer.discard()
                } else if active.contains(transfer) {
                    // A completion delegate wakes the worker. The watchdog is only for the gap
                    // between claiming the record and resuming a task across a process death.
                    if post.retryAt != nil {
                        var copy = post
                        copy.retryAt = nil
                        try await session.replacePost(post, with: copy)
                    }
                } else if post.retryAt == nil {
                    // allTasks can empty just before the serial delegate writes its receipt.
                    var copy = post
                    copy.retryAt = .now.addingTimeInterval(12)
                    try await session.replacePost(post, with: copy)
                } else if (post.retryAt ?? .distantPast) <= .now {
                    try await hold(post, reason: .uncertain, session: session)
                    transfer.discard()
                }
                continue
            }
            if expired {
                // An accepted ticket may already have become an activity on Strava.
                if case .processing = post.state { try await hold(post, reason: .uncertain, session: session) }
                else { try await hold(post, reason: .expired, session: session) }
                continue
            }
            guard (post.wakeDate(limit: link.limitedUntil) ?? .distantPast) <= .now else { continue }
            do {
                let access = try await accessToken(link)
                try await session.check()
                try Task.checkCancellation()
                switch post.state {
                case .queued:
                    try await enqueue(post, permission: permission, access: access, in: session)
                case .processing(let ticket):
                    let (data, response) = try await api.send(RunUpload.status(ticket, access: access))
                    try await session.check()
                    let result = RunUpload.result(data, response: response, now: .now, checking: ticket)
                    try await apply(result, to: post, in: session)
                default: break
                }
            } catch let error as StravaError {
                switch error {
                case .throttle(let date): try await apply(.retry(date), to: post, in: session)
                case .connection: try await apply(.offline, to: post, in: session)
                default: throw error
                }
            } catch is URLError {
                try Task.checkCancellation()
                try await apply(.offline, to: post, in: session)
            }
        }
    }

    func permittedTransfers(in posts: [RunPost], account: StravaAccount) -> Set<RunTransfer> {
        guard available, account.needsAuthorization != true else { return [] }
        return Set(posts.compactMap { post in
            guard case .sending(let attempt) = post.state, !post.uploadExpired,
                  let allowed = account.choices.allowed(post), (post.staged ?? post.sharing).isSubset(of: allowed)
            else { return nil }
            return RunTransfer(post: post.id, attempt: attempt, directory: dispatcher.directory)
        })
    }

    private func accessToken(_ link: StravaAccount) async throws -> String {
        if !link.refreshRequired, link.grant.expires.timeIntervalSinceNow > 300 { return link.grant.access }
        let data = try await api.request(link.client.refresh(link.grant.refresh))
        var updated = link
        updated.grant = try StravaGrant.parse(data, athlete: link.grant.athlete, now: .now)
        updated.refreshRequired = false
        updated.limitedUntil = nil
        // A rotation invalidates the old refresh token. Save it before sending any file.
        try await save(updated)
        return updated.grant.access
    }

    private func enqueue(_ post: RunPost, permission: RunSharing, access: String, in session: SourceSession) async throws {
        guard let record = try await session.loadRecorded(post.id),
              record.start == post.start, StravaRun.isEligible(record) else {
            try await hold(post, reason: .rejected, session: session)
            return
        }
        let transfer = RunTransfer(post: post.id, attempt: UUID(), directory: dispatcher.directory)
        do {
            let request = try await Task.detached(priority: .utility) {
                let packet = try RunUpload.Packet(record: record, sharing: permission)
                try transfer.write(packet.file, to: transfer.body)
                return packet.request(access: access)
            }.value
            try await session.check()
            var claim = post
            claim.state = .sending(transfer.attempt)
            claim.staged = permission
            claim.retryAt = .now.addingTimeInterval(30)
            guard try await session.replacePost(post, with: claim) else { transfer.discard(); return }
            // This is the last cancellation boundary before handing ownership to the system.
            guard !Task.isCancelled, available, account?.choices.allowed(post) == permission else {
                _ = try await session.rollbackClaim(claim, to: post)
                transfer.discard()
                return
            }
            dispatcher.submit(transfer, request: request)
        } catch let error as StravaRun.Failure {
            transfer.discard()
            try await hold(post, reason: error == .missingSamples ? .missingSamples : .rejected, session: session)
        } catch is TrainingRouteExport.Failure {
            transfer.discard()
            try await hold(post, reason: .rejected, session: session)
        } catch {
            transfer.discard()
            throw error
        }
    }

    private func apply(_ outcome: RunUpload.Result, to post: RunPost, in session: SourceSession) async throws {
        guard var link = account else { return }
        let now = Date()
        let next = RunUpload.next(post, result: outcome, now: now)
        switch outcome {
        case .unauthorized:
            // Only a confirmed rejection can lead to another POST. A second rejection requires sign-in.
            link.refreshRequired = true
            if post.authorizationDenied == true { link.needsAuthorization = true }
            try await save(link)
            if post.authorizationDenied == true {
                _ = try await session.replacePost(post, with: next)
                throw StravaError.authorize
            }
        case .retry(let until):
            if until > (link.limitedUntil ?? .distantPast) {
                link.limitedUntil = until
                try await save(link)
            }
            if post.uploadExpired {
                try await hold(post, reason: .expired, session: session)
                return
            }
        default: break
        }
        if try await session.replacePost(post, with: next), outcome == .done {
            link.lastPosted = now
            try await save(link)
        }
    }

    private func hold(_ post: RunPost, reason: RunPost.Problem, session: SourceSession) async throws {
        var held = post
        held.state = .review(reason)
        held.retryAt = nil
        held.staged = nil
        try await session.replacePost(post, with: held)
    }
}

private extension RunPost {
    var uploadExpired: Bool { start.timeIntervalSinceNow < -7 * 86_400 }

    var isSending: Bool {
        if case .sending = state { return true }
        return false
    }
}
