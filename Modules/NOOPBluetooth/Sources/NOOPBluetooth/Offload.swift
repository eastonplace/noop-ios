import Foundation

@MainActor
final class Offload {
    let id = UUID()
    var bounds: ClosedRange<Int>?
    var requested = false
    var startedOnWire = false
    var startMarker: [UInt8]?
    var frames: [[UInt8]] = []
    var byteCount = 0
    var awaitingCommit = false
    var awaitingATT = false
    var deferred: [[UInt8]] = []
    var lastActivity = ContinuousClock.now
    var lastProgress = ContinuousClock.now
    var lastToken: Data?
    var repetitions = 0
    var confirmed = Set<Data>()
    var sampleCount = 0
    var coverage = PulseCoverage()
    var latestSample: Date?
    var committing: (count: Int, latest: Date?, coverage: PulseCoverage)?

    // Large WHOOP 4 live bursts can leave long gaps between genuine blocks.
    // Live traffic and END retries must not extend this idle deadline.
    func stalled(at instant: ContinuousClock.Instant) -> Bool {
        lastActivity.duration(to: instant) >= .seconds(60)
    }

    func watchdogDelay(at instant: ContinuousClock.Instant, background: Bool) -> Double {
        let deadline = min(lastActivity.advanced(by: .seconds(60)),
                           lastProgress.advanced(by: .seconds(background ? 120 : 600)))
        let remaining = instant.duration(to: deadline).components
        return max(0, Double(remaining.seconds) + Double(remaining.attoseconds) / 1e18)
    }

    func append(_ packet: [UInt8]) -> Bool {
        guard let startMarker else { return false }
        let added = packet.count + (frames.isEmpty ? startMarker.count : 0)
        guard frames.count < 4096, byteCount + added <= 4 * 1024 * 1024 else { return false }
        byteCount += added
        if frames.isEmpty { frames.append(startMarker) }
        frames.append(packet)
        return true
    }
}

extension StrapClient {
    func requestHistory(_ c: Connection) {
        guard allowsHistory, !historyHeld, ready === c, c.history == nil, let device = c.device else { return }
        c.needsInitialSync = false
        c.autoSync?.cancel()
        c.autoSync = nil
        let transfer = Offload()
        c.history = transfer
        ledger.enter(.syncing)
        ledger.counts.syncStarts += 1
        transition(.syncing(device))
        if device.family == .whoop5 {
            enqueue(c, [.range], transferID: transfer.id)
        } else { sendHistory(c) }
    }

    func sendHistory(_ c: Connection) {
        guard current === c, let transfer = c.history, !transfer.requested else { return }
        c.rangeTimeout?.cancel()
        c.waiting[34] = nil
        transfer.requested = true
        transfer.lastActivity = .now
        monitor(c, transfer)
        enqueue(c, [.history], transferID: transfer.id)
    }

    func monitor(_ c: Connection, _ transfer: Offload) {
        // Incoming frames move deadlines forward. Only re-evaluate at the
        // earliest deadline, or immediately on a background policy change.
        c.historyTimeout?.cancel()
        c.historyTimeout = later(transfer.watchdogDelay(at: .now, background: background)) { [weak c, weak transfer] client in
            guard let c, let transfer, client.ready === c, c.history === transfer else { return }
            if transfer.stalled(at: .now) {
                client.stopHistory(c, .stalled)
            } else if transfer.lastProgress.duration(to: .now) >= .seconds(client.background ? 120 : 600) {
                client.stopHistory(c, .stalled, retry: false)
            } else { client.monitor(c, transfer) }
        }
    }

    func stopHistory(_ c: Connection, _ failure: StrapSyncFailure, retry: Bool = true) {
        guard current === c, let device = c.device, c.history != nil else { return }
        let ackOnWire = c.history?.awaitingATT == true
        c.historyTimeout?.cancel()
        c.rangeTimeout?.cancel()
        c.queue.removeAll { $0.transferID != nil }
        c.history = nil
        ledger.enter(.connected)
        ledger.counts.syncFailures += 1
        stream.yield(.syncFailed(c.id, failure))
        if ackOnWire, case .acknowledge = c.writing?.command { fail(c, failure.message); return }
        transition(.ready(device))
        c.lastFailure = .now
        c.heart.completed(PulseCoverage(), now: now())
        reconcileHeart(c)
        c.historyAttempts += 1
        if retry && !historyHeld && c.historyAttempts <= 2 {
            c.autoSync = later(c.historyAttempts == 1 ? 5 : 30) { [weak c] client in
                guard let c, client.ready === c else { return }
                c.autoSync = nil
                guard !client.workout else { return }
                client.requestHistory(c)
            }
        }
        scheduleMaintenance(c)
    }

    // Only reassembled, CRC-checked packets from a verified generation arrive here.
    func offload(_ c: Connection, _ packet: [UInt8]) {
        guard allowsHistory, let transfer = c.history, transfer.startedOnWire, let device = c.device else { return }
        let h = device.family.headerSize
        if transfer.awaitingATT {
            guard case .acknowledge = c.writing?.command else {
                stopHistory(c, .incomplete("WHOOP advanced before the history acknowledgement."))
                return
            }
            // iOS can deliver next chunk notifications just before the write confirmation.
            guard transfer.deferred.count < 128 else { stopHistory(c, .incomplete("WHOOP sync queue is full.")); return }
            transfer.deferred.append(packet)
            return
        }
        let meta = packet[h] == 49 || (device.family == .whoop5 && packet[h] == 56)
        let marker = meta ? packet[h + 2] : 0
        let tokenStart = h + 13
        if transfer.awaitingCommit {
            // The strap can repeat END (with a new clock) during slow storage.
            if marker == 2, tokenStart + 8 <= packet.count - 4,
               transfer.lastToken == Data(packet[tokenStart..<(tokenStart + 8)]) { return }
            stopHistory(c, .incomplete("Unexpected WHOOP history while saving."))
            return
        }
        transfer.lastActivity = .now
        switch marker {
        case 1:
            guard transfer.frames.isEmpty else {
                stopHistory(c, .incomplete("WHOOP restarted an incomplete block."))
                return
            }
            // One START can cover many ENDs. Retain that exact frame with each
            // block so even the second block can be replayed independently.
            transfer.startMarker = packet
        case 2:
            guard transfer.startMarker != nil, tokenStart + 8 <= packet.count - 4 else {
                stopHistory(c, .incomplete("Incomplete WHOOP history marker."))
                return
            }
            let token = Data(packet[tokenStart..<(tokenStart + 8)])
            let cursor = packet.word(tokenStart)
            guard cursor != UInt32.max, ![0xfefefefe, 0xfdfdfdfd].contains(cursor) else {
                stopHistory(c, .incomplete("Unsupported WHOOP history marker."), retry: false)
                return
            }
            let repeated = token == transfer.lastToken
            transfer.repetitions = repeated ? transfer.repetitions + 1 : 0
            guard transfer.repetitions <= 4 else { stopHistory(c, .incomplete("WHOOP history cursor did not advance.")); return }
            if repeated && transfer.frames.isEmpty {
                // This exact token was durably saved on this verified session.
                transfer.awaitingATT = true
                enqueue(c, [.acknowledge(token)], transferID: transfer.id)
                return
            }
            guard transfer.append(packet) else {
                stopHistory(c, .incomplete("WHOOP history exceeded the block limit."))
                return
            }
            transfer.lastToken = token
            persist(c, transfer, device, token, packet.word(h + 3))
        case 3:
            guard transfer.frames.isEmpty else {
                stopHistory(c, .incomplete("WHOOP ended sync before the block was saved."))
                return
            }
            c.historyTimeout?.cancel()
            c.historyAttempts = 0
            c.history = nil
            ledger.enter(.connected)
            ledger.counts.syncCompletions += 1
            c.emptyTransfers = transfer.sampleCount > 0 ? 0 : min(4, c.emptyTransfers + 1)
            c.lastFailure = nil
            c.lastHistory = .now
            c.heart.completed(transfer.coverage, now: now())
            reconcileHeart(c)
            scheduleMaintenance(c)
            transition(.ready(device))
            stream.yield(.synced(device.id, now()))
        default:
            guard transfer.startMarker != nil else {
                if packet[h] == 47 { stopHistory(c, .incomplete("WHOOP history arrived without a start marker.")) }
                return
            }
            if !transfer.append(packet) { stopHistory(c, .incomplete("WHOOP history exceeded the block limit.")) }
        }
    }

    private func persist(_ c: Connection, _ transfer: Offload, _ device: StrapDevice,
                         _ token: Data, _ timestamp: UInt32) {
        transfer.awaitingCommit = true
        let frames = transfer.frames
        transfer.frames = []
        transfer.byteCount = 0
        let bounds = transfer.bounds, observed = now(), save = commit
        let priorCoverage = transfer.coverage
        Task { [weak self, weak c, weak transfer] in
            do {
                let (batch, latest, coverage) = await Task.detached(priority: .utility) {
                    let samples = frames.compactMap {
                        Sensors.history($0, device: device, now: observed, bounds: bounds)
                    }
                    let batch = StrapBatch(deviceID: device.id, family: device.family, samples: samples,
                                           frames: frames.map { Data($0) }, historical: true,
                                           endToken: token, endTimestamp: timestamp)
                    var coverage = priorCoverage
                    if device.family == .whoop5 { coverage.append(samples) }
                    return (batch, samples.lazy.map(\.date).max(), coverage)
                }.value
                guard let self, let c, let transfer, self.ready === c, c.history === transfer else { return }
                try await save(batch)
                guard self.ready === c, c.history === transfer else { return }
                transfer.committing = (batch.samples.count, latest, coverage)
                transfer.awaitingCommit = false
                transfer.awaitingATT = true
                transfer.lastActivity = .now
                self.enqueue(c, [.acknowledge(token)], transferID: transfer.id)
            } catch {
                guard let self, let c, let transfer, self.ready === c, c.history === transfer else { return }
                self.stopHistory(c, .saveFailed)
            }
        }
    }

    func acknowledged(_ c: Connection, _ transfer: Offload) {
        transfer.awaitingATT = false
        transfer.lastActivity = .now
        // Never count an echoed END as progress, even if it carries a new clock.
        let saved = transfer.committing
        transfer.committing = nil
        if let token = transfer.lastToken, let saved, transfer.confirmed.insert(token).inserted {
            transfer.lastProgress = transfer.lastActivity
            transfer.coverage = saved.coverage
            transfer.sampleCount += saved.count
            ledger.counts.acknowledgedBlocks += 1
            ledger.counts.historicalSamples += saved.count
            if let latest = saved.latest, latest > (transfer.latestSample ?? .distantPast) {
                transfer.latestSample = latest
            }
            // A deep catch-up can stall more than twice. Replenish retries only
            // when a newer real observation survives commit and write completion.
            if let latest = saved.latest, latest > (c.newestConfirmed ?? .distantPast) {
                c.newestConfirmed = latest
                c.historyAttempts = 0
                c.emptyTransfers = 0
            }
            onSyncProgress?(.init(deviceID: c.id, transferID: transfer.id,
                                  blocks: transfer.confirmed.count, samples: transfer.sampleCount,
                                  latestSample: transfer.latestSample))
            guard ready === c, c.history === transfer else { return }
        }
        let waiting = transfer.deferred
        transfer.deferred = []
        for packet in waiting {
            guard c.history === transfer else { return }
            offload(c, packet)
        }
    }
}
