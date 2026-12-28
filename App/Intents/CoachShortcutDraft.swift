import Foundation
import NOOPPipeline
import NOOPStorage

/// A tap on Send in Coach is required. The draft is never written to disk,
/// and any consumption attempt discards it, even from a replacement session.
@MainActor
enum CoachShortcutDraft {
    private static var pending: (owner: SourceToken, text: String, time: ContinuousClock.Instant)?
    private static var expiry: Task<Void, Never>?

    static func stage(_ question: String, in source: SourceSession, now: ContinuousClock.Instant = .now) {
        expiry?.cancel()
        pending = (source.token, question, now)
        expiry = Task {
            try? await Task.sleep(for: .seconds(120))
            guard !Task.isCancelled else { return }
            pending = nil
            expiry = nil
        }
    }

    static func consume(in source: SourceSession, now: ContinuousClock.Instant = .now) -> String? {
        defer {
            expiry?.cancel()
            expiry = nil
            pending = nil
        }
        guard let pending, pending.owner == source.token,
              (Duration.zero ..< .seconds(120)).contains(pending.time.duration(to: now)) else { return nil }
        return pending.text
    }
}
