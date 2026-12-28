import Foundation
import NOOPStorage

/// The consent epoch and scope at capture. Credentials never enter the workout database.
public struct RunSharing: Codable, Sendable, Equatable {
    public let id: UUID
    public let since: Date
    public let route: Bool
    public let heart: Bool
    public let privateOnly: Bool

    public init(id: UUID, since: Date, route: Bool, heart: Bool, privateOnly: Bool = true) {
        self.id = id
        self.since = since
        self.route = route
        self.heart = heart
        self.privateOnly = privateOnly
    }

    /// A different grant, even for the same athlete, cannot authorize this file.
    public func isSubset(of grant: RunSharing) -> Bool {
        id == grant.id && since == grant.since && since.timeIntervalSince1970.isFinite
            && (!route || grant.route) && (!heart || grant.heart)
            && (privateOnly || !grant.privateOnly)
    }
}

public struct RunPost: Codable, Sendable, Equatable, Identifiable {
    public enum State: Codable, Equatable, Sendable {
        case queued, sending(UUID), processing(Int64), review(Problem)
    }
    public enum Problem: String, Codable, Sendable {
        case rejected, uncertain, missingSamples, expired
    }

    public let id: UUID
    public let sharing: RunSharing
    public let start: Date
    public var state: State = .queued
    public var retryAt: Date?
    public var attempts = 0
    /// Nil on older attempts. Assume the full original grant when revoking them.
    public var staged: RunSharing? = nil
    public var authorizationDenied: Bool? = nil

    public init(id: UUID, sharing: RunSharing, start: Date) {
        self.id = id
        self.sharing = sharing
        self.start = start
    }

    fileprivate var valid: Bool {
        guard start.timeIntervalSince1970.isFinite, sharing.since.timeIntervalSince1970.isFinite,
              start > sharing.since, attempts >= 0, retryAt?.timeIntervalSince1970.isFinite != false,
              staged?.isSubset(of: sharing) != false else { return false }
        if case .processing(let ticket) = state { return ticket > 0 }
        return true
    }

    fileprivate func canReplace(_ old: RunPost) -> Bool {
        guard valid, id == old.id, sharing == old.sharing, start == old.start else { return false }
        switch (old.state, state) {
        case (.queued, .sending): return true
        case (.sending(let prior), .sending(let next)):
            return prior == next && staged == old.staged
        case (.sending, _):
            return staged == nil || staged == old.staged
        case (.processing(let prior), .processing(let next)):
            return prior == next && staged == old.staged
        case (.queued, .queued), (_, .review):
            return staged == old.staged
        default:
            // A held or accepted upload must never turn into a fresh POST.
            return false
        }
    }
}

/// Only validated posts may authorize a transfer. A corrupt item is never a reason
/// to leave a background file running or to prevent revoking the other grants.
public struct RunQueue: Sendable {
    public fileprivate(set) var posts: [RunPost] = []
    public fileprivate(set) var damaged = false
}

public extension SourceSession {
    func runPosts() async throws -> [RunPost] {
        try await readQueue(strict: true).posts
    }

    func runQueue() async throws -> RunQueue {
        try await readQueue(strict: false)
    }

    private func readQueue(strict: Bool) async throws -> RunQueue {
        try await check()
        var queue = RunQueue()
        guard !store.isIsolated, source.kind == "liveBLE", source.peripheralID != nil else { return queue }
        var cursor = ""
        let decoder = JSONDecoder()
        let pageSize = 128
        while true {
            let keys = try await store.blobIDs(namespace: "strava.pending", source: id, after: cursor, limit: pageSize)
            for key in keys {
                guard let bytes = try await data(in: "strava.pending", for: key) else { continue }
                do {
                    let post = try decoder.decode(RunPost.self, from: bytes)
                    guard post.id.uuidString == key, post.valid else { throw StorageError.invalid("run post") }
                    queue.posts.append(post)
                } catch {
                    if strict { throw error }
                    queue.damaged = true
                }
            }
            guard let last = keys.last, keys.count == pageSize else { break }
            cursor = last
        }
        try await check()
        queue.posts.sort { $0.start == $1.start ? $0.id.uuidString < $1.id.uuidString : $0.start < $1.start }
        return queue
    }

    /// Explicit opt-out clears even unreadable queue entries, never recorded workouts.
    func clearRunQueue() async throws {
        try await check()
        guard !store.isIsolated, source.kind == "liveBLE", source.peripheralID != nil else { return }
        var cursor = ""
        while true {
            let keys = try await store.blobIDs(namespace: "strava.pending", source: id, after: cursor, limit: 128)
            guard let last = keys.last else { break }
            try await store.putBlobs(keys.map { BlobChange(namespace: "strava.pending", id: $0, data: nil) }, for: token)
            if keys.count < 128 { break }
            cursor = last
        }
    }

    /// Compare decoded state first, then fence the exact bytes read. A late
    /// transfer callback can never insert, revive or widen a previous grant.
    @discardableResult
    func replacePost(_ old: RunPost, with updated: RunPost?) async throws -> Bool {
        try await check()
        let key = old.id.uuidString
        guard old.valid, !store.isIsolated, source.kind == "liveBLE", source.peripheralID != nil,
              let bytes = try await data(in: "strava.pending", for: key),
              try JSONDecoder().decode(RunPost.self, from: bytes) == old else { return false }
        if let updated, !updated.canReplace(old) { return false }
        let change = BlobChange(namespace: "strava.pending", id: key, data: try updated.map(JSONEncoder().encode))
        return try await store.compareAndSet(change, expected: bytes, for: token)
    }

    /// Only before handing a file to URLSession. A cancelled worker cannot
    /// perform its own check(), so isolate this single exact compare-and-set.
    @discardableResult
    func rollbackClaim(_ claim: RunPost, to queued: RunPost) async throws -> Bool {
        guard case .sending = claim.state, queued.state == .queued, queued.canReplace(claim),
              claim.attempts == queued.attempts, claim.authorizationDenied == queued.authorizationDenied
        else { return false }
        return try await Task.detached(priority: .utility) {
            try await self.replacePost(claim, with: queued)
        }.value
    }
}
