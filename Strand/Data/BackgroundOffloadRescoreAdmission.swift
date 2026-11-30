import Foundation

/// Spaces repeated background offloads while the existing receipt journal remains the only debt owner.
/// Foreground, source transitions, timestamp heals and processing grants still drain immediately. Signals
/// arriving during a running pass reach the runtime's lossless gate so its follow-up pass is preserved.
@MainActor
final class BackgroundOffloadRescoreAdmission {
    struct Outcome: Equatable, Sendable {
        let result: HistoricalPipelineRuntimeResult
        let deferredForOffloadSpacing: Bool

        /// Broad maintenance must not overtake the receipts that this offload left unadmitted, or spend
        /// the CPU the spacing saved. Independent maintenance grants retain their normal admission.
        func shouldSignalBroadMaintenance(requested: Bool) -> Bool {
            requested && !deferredForOffloadSpacing
        }
    }

    private struct Attempt: Codable, Equatable {
        let token: UUID
        let sourceContext: String
        let startedAt: TimeInterval
    }

    static let attemptKey = "noop.backgroundOffloadRescore.lastAttempt.v1"
    private let defaults: UserDefaults
    private let now: () -> Date
    private var inFlight = 0

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    /// A source transition retires its timing metadata along with the source's presentation context.
    func reset() {
        defaults.removeObject(forKey: Self.attemptKey)
    }

    func run(
        isBackground: Bool,
        trigger: RescoreBackgroundPolicy.Trigger,
        hasBackgroundGrant: Bool,
        sourceContext: String,
        runtimePassInProgress: Bool = false,
        scheduleFallback: () -> Void,
        log: (String) -> Void,
        operation: () async -> HistoricalPipelineRuntimeResult
    ) async -> Outcome {
        let previousData = defaults.data(forKey: Self.attemptKey)
        let previous = previousData.flatMap { try? JSONDecoder().decode(Attempt.self, from: $0) }
        let startedAt = now().timeIntervalSince1970
        let since = previous.flatMap { attempt -> TimeInterval? in
            guard attempt.sourceContext == sourceContext else { return nil }
            return startedAt - attempt.startedAt
        }
        let admission = RescoreBackgroundPolicy.decide(
            isBackground: isBackground,
            trigger: trigger,
            hasBackgroundGrant: hasBackgroundGrant,
            secondsSinceLastAttempt: since,
            passInProgress: inFlight > 0 || runtimePassInProgress
        )
        if admission == .deferToBackgroundTask || admission == .skip {
            // A wake is best effort. Even if iOS rejects it, the unadmitted receipts survive a relaunch
            // and the next eligible offload, foreground signal or processing grant consumes them.
            scheduleFallback()
            log("Historical pipeline: background offload deferred; scoring is spaced at least 30 minutes apart. Durable receipts remain pending.")
            return Outcome(
                result: HistoricalPipelineRuntimeResult(
                    admittedReceipts: 0, completedWork: 0, deferredWork: 1,
                    pendingWork: nil, alreadyRunning: false),
                deferredForOffloadSpacing: admission == .deferToBackgroundTask)
        }
        if admission == .runWithBackgroundFallback {
            scheduleFallback()
            log("Historical pipeline: paced background scoring started; recovery wake armed.")
        }

        let attempt = Attempt(token: UUID(), sourceContext: sourceContext, startedAt: startedAt)
        // One timestamp per actual drain, not per waiter; a coalesced signal must not slide the window.
        let ownsAttempt = inFlight == 0 && !runtimePassInProgress && startedAt.isFinite
        if ownsAttempt, let data = try? JSONEncoder().encode(attempt) {
            defaults.set(data, forKey: Self.attemptKey)
        }
        inFlight += 1
        defer { inFlight -= 1 }
        let result = await operation()

        // Launch/source-change signals can find an empty journal. Such a no-op must not delay the first
        // real offload. Failed or interrupted work keeps its start timestamp and its durable retry route.
        if ownsAttempt, result.admittedReceipts == 0, result.completedWork == 0,
           result.deferredWork == 0, result.pendingWork == 0, !result.alreadyRunning,
           let current = defaults.data(forKey: Self.attemptKey),
           (try? JSONDecoder().decode(Attempt.self, from: current)) == attempt {
            if let previousData { defaults.set(previousData, forKey: Self.attemptKey) }
            else { defaults.removeObject(forKey: Self.attemptKey) }
        }
        return Outcome(result: result, deferredForOffloadSpacing: false)
    }
}
