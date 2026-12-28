import Foundation
import NOOPStorage

/// 2.0.4 stored only a global preference, with no source or session ID.
/// A reviewed choice belongs to one library and source. It never competes
/// with a measured 3.0 calibration for the same storage key.
struct LegacyPaceChoice: Codable, Sendable {
    let accepted: Calibration?
    static let key = "z.legacyPace"

    static func read(_ defaults: UserDefaults, now: Date) -> Calibration? {
        guard let bpm = defaults.object(forKey: "biofeedback.resonanceBpm") as? Double,
              [4.5, 5, 5.5, 6, 6.5, 7].contains(bpm),
              let stamp = defaults.object(forKey: "biofeedback.resonanceLockedAt") as? Double,
              stamp.isFinite, stamp >= 1_700_000_000, stamp <= now.timeIntervalSince1970
        else { return nil }
        return Calibration(pace: bpm, date: Date(timeIntervalSince1970: stamp))
    }
}

extension BreathLedger {
    func originalLibrary() async throws -> Bool {
        guard !session.store.isIsolated, session.store.legacyUpgrade?.resolution == .unchanged,
              session.store.legacyUpgrade?.pairing == .remembered, try await !session.store.requiresReconnect()
        else { return false }
        return try await session.store.libraries().contains { $0.open && $0.next && $0.restoredAt == nil }
    }

    /// Match the original, unchanged paired owner used for legacy workout
    /// review. Never consult device-wide preferences for a different history.
    @MainActor func priorPace(defaults: UserDefaults = .standard, now: Date = .now) async throws -> Calibration? {
        guard session.token.generation == 1, session.source.kind == "liveBLE", session.source.peripheralID != nil,
              try await originalLibrary(), try await session.store.activeSource() == session.source,
              try await session.data(in: "breathe", for: "z.pace") == nil,
              try await session.data(in: "breathe", for: LegacyPaceChoice.key) == nil else { return nil }
        return LegacyPaceChoice.read(defaults, now: now)
    }

    @MainActor func review(_ value: Calibration, use: Bool, defaults: UserDefaults = .standard,
                           now: Date = .now) async throws {
        guard try await priorPace(defaults: defaults, now: now) == value else { throw StorageError.staleSource }
        let choice = LegacyPaceChoice(accepted: use ? value : nil)
        let change = BlobChange(namespace: "breathe", id: LegacyPaceChoice.key, data: try JSONEncoder().encode(choice))
        guard try await session.store.compareAndSet(change, expected: nil, for: session.token)
        else { throw StorageError.concurrentChange }
        try await session.check()
    }
}
