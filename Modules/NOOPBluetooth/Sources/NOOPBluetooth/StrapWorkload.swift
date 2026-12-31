import Foundation

/// Snapshot of app-level Bluetooth traffic. No identifiers, payloads, signal
/// readings or dates. Not an estimate of RF airtime, energy or battery life.
public struct StrapWorkload: Sendable, Equatable {
    public internal(set) var elapsedSeconds = 0
    public internal(set) var connectedSeconds = 0
    public internal(set) var syncingSeconds = 0
    public internal(set) var connectionAttempts = 0
    public internal(set) var verifiedLinks = 0
    public internal(set) var linkFailures = 0
    public internal(set) var writes = 0
    public internal(set) var writtenBytes = 0
    public internal(set) var receivedValues = 0
    public internal(set) var receivedBytes = 0
    public internal(set) var standardValues = 0
    public internal(set) var standardBytes = 0
    public internal(set) var batteryReads = 0
    public internal(set) var realtimeRequests = 0
    public internal(set) var syncPrompts = 0
    public internal(set) var streamingSeconds = 0
    public internal(set) var syncStarts = 0
    public internal(set) var syncCompletions = 0
    public internal(set) var syncFailures = 0
    public internal(set) var acknowledgedBlocks = 0
    public internal(set) var historicalSamples = 0
    public internal(set) var liveSamples = 0
}

/// Keep full-resolution monotonic intervals across short transfers. A read
/// projects the open interval without moving the start or rounding each link.
struct WorkloadLedger {
    enum Phase { case offline, connected, syncing }
    var counts = StrapWorkload()
    private let start: ContinuousClock.Instant
    private var last: ContinuousClock.Instant
    private var phase: Phase
    private var connected = Duration.zero
    private var syncing = Duration.zero
    private var streaming = Duration.zero
    private var lastPulse: ContinuousClock.Instant?

    // Measure observed traffic, not requested time. Never bridge a missing feed,
    // double-count overlapping channels, or infer a stream while disconnected.
    mutating func pulse(at instant: ContinuousClock.Instant = .now) {
        guard phase != .offline else { return }
        if let lastPulse {
            let gap = lastPulse.duration(to: instant)
            if gap > .zero && gap <= .seconds(3) { streaming += gap }
        }
        lastPulse = instant
    }

    init(_ phase: Phase = .offline, at instant: ContinuousClock.Instant = .now) {
        start = instant
        last = instant
        self.phase = phase
    }
    mutating func enter(_ next: Phase, at instant: ContinuousClock.Instant = .now) {
        let delta = last.duration(to: instant)
        if phase != .offline { connected += delta }
        if phase == .syncing { syncing += delta }
        last = instant
        if next == .offline { lastPulse = nil }
        phase = next
    }
    func snapshot(at instant: ContinuousClock.Instant = .now) -> StrapWorkload {
        var copy = self
        copy.enter(.offline, at: instant)
        var result = counts
        result.streamingSeconds = Int(streaming.components.seconds)
        result.elapsedSeconds = Int(start.duration(to: instant).components.seconds)
        result.connectedSeconds = Int(copy.connected.components.seconds)
        result.syncingSeconds = Int(copy.syncing.components.seconds)
        return result
    }
}

extension StrapClient {
    /// Read on demand. No timer or observable updates on the live path.
    public var workload: StrapWorkload { ledger.snapshot() }

    /// Only resets measurement. Counts are edges since reset, so a transfer
    /// already open at reset may complete without a corresponding start.
    public func resetWorkload() {
        ledger = WorkloadLedger(ready == nil ? .offline : ready?.history == nil ? .connected : .syncing)
    }
}
