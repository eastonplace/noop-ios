import Foundation
import Observation

/// A quiet pulse stream is not proof of a dropped link. This state never
/// grants access or triggers a radio operation.
@MainActor @Observable
public final class LiveSignal {
    public enum State: Sendable { case monitoring, silent, requesting }
    public internal(set) var paused = false
    public internal(set) var state: State = .monitoring
}

extension StrapClient {
    /// Schedule one monotonic deadline. Live readings move the reference
    /// instant without cancelling and recreating tasks at sensor frequency.
    func checkSignal(_ c: Connection, at instant: ContinuousClock.Instant) {
        guard ready === c, !c.heart.paused, let device = c.device else { return }
        c.signalTimer?.cancel()
        let threshold: Duration = device.family == .whoop4 ? .seconds(120) : .seconds(600)
        let deadline = c.lastLive.advanced(by: threshold)
        guard instant < deadline else {
            c.signalTimer = nil
            signal.state = .silent
            return
        }
        if signal.state != .monitoring { signal.state = .monitoring }
        scheduleSignalCheck(c, deadline: deadline)
    }

    private func scheduleSignalCheck(_ c: Connection, deadline: ContinuousClock.Instant) {
        c.signalTimer = Task { [weak self, weak c] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, let c, !Task.isCancelled, self.ready === c else { return }
            self.checkSignal(c, at: .now)
        }
    }

    /// User action only. Never drop the link, interfere with a history block
    /// or claim a successful refresh based on command transmission.
    public func retrySignal(for owner: UUID) {
        guard signal.state == .silent, let c = ready, c.id == owner,
              c.history == nil, !c.contains(.realtime(true)) else { return }
        signal.state = .requesting
        scheduleSignalCheck(c, deadline: .now.advanced(by: .seconds(15)))
        enqueue(c, [.realtime(true)])
    }
}
