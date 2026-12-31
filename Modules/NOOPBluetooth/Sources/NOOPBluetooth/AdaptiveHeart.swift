import Foundation

/// A bounded, contiguous suffix of the history that made it through storage and ACK.
/// A COMPLETE marker alone can mean empty, stale, unsupported or pulse-only history.
struct PulseCoverage: Sendable {
    private(set) var first: Date?
    private(set) var last: Date?
    private(set) var beat: Date?

    mutating func append(_ samples: [StrapSample]) {
        for sample in samples where sample.transport == .historical && sample.bpm != nil {
            let date = sample.date
            if let last, date <= last { continue }
            if first == nil || date.timeIntervalSince(last ?? date) > 2 ||
                date.timeIntervalSince(beat ?? first ?? date) > 60 {
                first = date
                beat = nil
            }
            last = date
            if sample.rr.contains(where: { (300...2000).contains($0) && !sample.suspectBeat($0) }) {
                beat = date
            }
        }
    }
}

/// Scoped to one verified link. Keep live capture until two independent transfers
/// prove fresh, overlapping coverage AND a timed notification actually arrives.
struct AdaptiveHeart {
    var paused = false
    var checkResume = false
    var through: Date?
    var reliable = false
    var rejected = false
    var requested: ContinuousClock.Instant?
    var accepted = false
    var prompt: ContinuousClock.Instant?
    static let interval = 180
    static let lifetime = 7200

    mutating func completed(_ coverage: PulseCoverage, now: Date) {
        guard let first = coverage.first, let last = coverage.last, let beat = coverage.beat,
              (0...60).contains(now.timeIntervalSince(last)),
              last.timeIntervalSince(beat) <= 60,
              last.timeIntervalSince(first) >= 60 else {
            if paused { rejected = true }
            through = nil
            reliable = false
            return
        }
        reliable = through.map { first.timeIntervalSince($0) <= 2 && last > $0 && beat > $0 } ?? false
        if paused && !reliable { rejected = true }
        through = last
    }

    func timely(at instant: ContinuousClock.Instant) -> Bool {
        guard accepted, let requested, let prompt, prompt >= requested, prompt <= instant else { return false }
        return requested.duration(to: instant) < .seconds(Self.lifetime)
            && prompt.duration(to: instant) <= .seconds(Self.interval + 30)
    }
}

extension StrapClient {
    /// Shared by the app's live views and the separate timed HRV measurement.
    /// Check the current demand again on each sync and wake, even with the UI asleep.
    public func refreshHeartDemand() {
        if let c = ready { reconcileHeart(c) }
    }

    public func setSpotCheck(_ active: Bool) {
        spotCheck = active
        refreshHeartDemand()
    }

    func adaptiveCandidate(_ c: Connection) -> Bool {
        guard ready === c, c.device?.family == .whoop5, backgroundHistoryEligible,
              !syncPolicy.alwaysLive, !spotCheck, !c.heart.rejected,
              c.heart.reliable, let last = c.heart.through,
              (0...Double(maintenanceSeconds(c) + 60)).contains(now().timeIntervalSince(last)),
              requiresLiveHeart?() == false else { return false }
        return true
    }

    func reconcileHeart(_ c: Connection, at instant: ContinuousClock.Instant = .now) {
        guard ready === c else { return }
        if c.heart.paused && c.heart.requested != nil && !c.heart.timely(at: instant) { c.heart.rejected = true }
        let candidate = adaptiveCandidate(c)
        let pause = candidate && c.heart.timely(at: instant)
        if pause != c.heart.paused {
            // Never switch off during a transfer. Resuming is always allowed.
            if pause && c.history != nil { return }
            c.queue.removeAll { $0.command == .realtime(pause) }
            c.heart.paused = pause
            signal.paused = pause
            c.heart.checkResume = !pause
            c.resumeTimer?.cancel()
            if pause {
                c.signalTimer?.cancel()
                c.signalTimer = nil
                signal.state = .monitoring
            } else {
                c.lastLive = instant
                c.realtimeAt = nil
                checkSignal(c, at: instant)
            }
            if !c.contains(.realtime(!pause)) { enqueue(c, [.realtime(!pause)]) }
        }
        guard candidate, c.history == nil, c.writing == nil, c.queue.isEmpty,
              c.heart.requested == nil else { return }
        enqueue(c, [.syncPrompt])
    }

    /// The timed prompt is only a wake opportunity. Existing due times, in-flight
    /// commits, workout holds, failed-transfer retries and charging policy still win.
    func heartPrompt(_ c: Connection, at instant: ContinuousClock.Instant = .now) {
        guard ready === c, let start = c.heart.requested, c.heart.accepted,
              !c.heart.rejected else { return }
        let elapsed = (c.heart.prompt ?? start).duration(to: instant)
        guard elapsed >= .seconds(AdaptiveHeart.interval - 15) else { return }
        if elapsed > .seconds(AdaptiveHeart.interval + 30) { c.heart.rejected = true }
        c.heart.prompt = instant
        ledger.counts.syncPrompts += 1
        if start.duration(to: instant) >= .seconds(AdaptiveHeart.lifetime - 600) {
            // Re-prove a new lease with the stream on. No permanent strap setting.
            c.heart.requested = nil
            c.heart.accepted = false
            c.heart.prompt = nil
        }
        c.promptTimer?.cancel()
        if c.heart.accepted && !c.heart.rejected {
            // iOS may suspend us. Check this same deadline on the first packet
            // after a wake, even when the timer has not yet had a chance to run.
            c.promptTimer = later(Double(AdaptiveHeart.interval + 31)) { [weak c] client in
                guard let c, client.ready === c, c.heart.prompt == instant else { return }
                client.reconcileHeart(c)
            }
        }
        if background && c.lastFailure == nil { syncIfDue() }
        reconcileHeart(c, at: instant)
    }

    /// One retry after an automatic resume. Only an actual proprietary reading
    /// proves the requested stream returned. Never retry over a pending transfer.
    func checkResume(_ c: Connection, sent: ContinuousClock.Instant) {
        guard ready === c, !c.heart.paused, c.history == nil, !c.contains(.realtime(true)),
              c.realtimeAt.map({ $0 < sent }) ?? true else { return }
        c.lastRearm = .now
        enqueue(c, [.realtime(true)])
    }
}
