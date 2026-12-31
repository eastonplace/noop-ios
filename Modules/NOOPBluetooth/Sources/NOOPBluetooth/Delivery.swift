import Foundation

extension StrapClient {
    func receive(_ c: Connection, _ device: StrapDevice, _ channel: UInt8, _ data: Data) {
        let family = device.family
        switch channel {
        case 19:
            // WHOOP 4 reports a constant 100 via 2A19. Never overwrite the command reading.
            if family == .whoop5, data.count == 1, let level = data.first, level <= 100 { battery(c, Int(level)) }
            return
        case 37:
            if let sample = Sensors.standard(data, device: device, now: now()) { live(c, sample) }
            return
        default:
            guard c.notifications.contains(channel), c.phase == .ready || c.phase == .proving else { return }
        }
        let results = c.fragments[channel, default: Deframer(family)].read(data)
        for result in results {
            guard current === c else { return }
            guard case .packet(let bytes) = result else {
                if c.history != nil { stopHistory(c, .incomplete("WHOOP history was damaged in transit. Try syncing again.")) }
                continue
            }
            let type = bytes[family.headerSize]
            if type == 36 || (family == .whoop5 && type == 38) {
                if channel == 3 { response(c, bytes, family: family) }
                continue
            }
            guard c.phase == .ready else { continue }
            switch type {
            case 40:
                if let sample = Sensors.live(bytes, device: device, now: now()) { live(c, sample) }
            case 43 where family == .whoop4:
                // Unsolicited realtime raw readings can flood a WHOOP 4 link.
                // They are never history progress, even during an open block.
                continue
            case 48:
                if channel == 5, c.history?.startMarker != nil {
                    // Preserve every event in its block. Only WHOOP 4 battery
                    // events also qualify for the independently fresh gauge.
                    if family == .whoop4, bytes[family.headerSize + 2] == 3 {
                        event(c, device, bytes, channel: channel)
                    }
                    offload(c, bytes)
                } else {
                    event(c, device, bytes, channel: channel)
                }
            case 47, 49, 56: offload(c, bytes)
            default:
                if c.history?.startMarker != nil {
                    offload(c, bytes)
                }
            }
        }
    }

    /// Recheck after suspension. A reconnect to the same device retires
    /// every prior link, even if its queued events have yet to drain.
    public func isCurrent(_ reading: StrapBattery) -> Bool {
        guard let c = ready else { return false }
        return reading.deviceID == c.id && reading.link == c.link
    }

    func battery(_ c: Connection, _ percent: Int, observedAt: Date? = nil) {
        guard ready === c, (0...100).contains(percent) else { return }
        let received = now()
        let date = min(observedAt ?? received, received)
        guard date >= (c.batteryDate ?? .distantPast) else { return }
        let previous = maintenanceSeconds(c)
        c.level = percent
        c.batteryDate = date
        // A verified notification is as useful as a solicited read. Keep
        // monotonic freshness separate from the event's wall-clock ordering.
        c.lastBatteryObservation = .now
        if maintenanceSeconds(c) != previous { scheduleMaintenance(c) }
        stream.yield(.battery(StrapBattery(c, level: percent, observedAt: date)))
    }

    func charge(_ c: Connection, _ charging: Bool, at date: Date) {
        guard ready === c, date >= (c.chargeReading?.date ?? .distantPast) else { return }
        let previous = maintenanceSeconds(c)
        c.chargeReading = (charging, .now, date)
        if maintenanceSeconds(c) != previous { scheduleMaintenance(c) }
    }

    private func event(_ c: Connection, _ device: StrapDevice, _ bytes: [UInt8], channel: UInt8) {
        let h = device.family.headerSize, end = bytes.count - 4
        guard h + 8 <= end else { return }
        let code = bytes[h + 2], time = bytes.word(h + 4)
        if code == 96 || code == 98 {
            guard device.family == .whoop5, channel == 4, bytes[h + 3] == 0, h + 12 <= end,
                  bytes.short(h + 10) <= end - h - 12,
                  c.heart.requested != nil, c.heart.accepted else { return }
        }
        let date = Date(timeIntervalSince1970: Double(time))
        let received = now()
        guard abs(received.timeIntervalSince(date)) <= 45, (c.lastEvent[code] ?? 0) < time else { return }
        // Keep raw time for event de-duplication. A fast strap clock must
        // never push the gauge ahead of a subsequent solicited reading.
        let powerDate = min(date, received)
        if device.family == .whoop5 {
            switch code {
            case 3, 7, 8, 21, 22, 109:
                guard bytes[h + 3] == 0 else { return }
                powerEvent(c, code: code, bytes: bytes, body: h + 12, time: time, date: powerDate)
                return
            default: break
            }
        }
        if code == 3 {
            // WHOOP 4 only. A truncated event must not consume the timestamp
            // or read its charging flag out of the CRC trailer.
            guard device.family == .whoop4, end > 26, bytes[26] <= 1, bytes.short(17) <= 1000,
                  powerDate > (c.batteryDate ?? .distantPast) else { return }
            c.lastEvent[code] = time
            charge(c, bytes[26] == 1, at: powerDate)
            stream.yield(.powerChanged)
            battery(c, (bytes.short(17) + 5) / 10, observedAt: powerDate)
            return
        }
        c.lastEvent[code] = time
        switch code {
        case 7, 8:
            charge(c, code == 7, at: powerDate)
            stream.yield(.powerChanged)
        case 9, 10:
            var sample = StrapSample(deviceID: device.id, family: device.family, transport: .event, date: date)
            sample.worn = code == 9
            live(c, sample)
        case 96: heartPrompt(c)
        case 98:
            c.heart.rejected = true
            reconcileHeart(c)
        case 14: stream.yield(.tap(c.id, date))
        case 57: stream.yield(.alarm(c.id, .fired(date)))
        default: break
        }
    }

    private func live(_ c: Connection, _ sample: StrapSample) {
        if let worn = sample.worn { c.worn = worn }
        if sample.bpm != nil && sample.worn != false {
            ledger.pulse()
            c.latestPulse = sample.date
            c.lastLive = .now
            if sample.transport == .realtime { c.realtimeAt = c.lastLive }
            if ready === c, signal.state != .monitoring { checkSignal(c, at: .now) }
        } else if sample.worn == false {
            c.latestPulse = nil
            c.realtimeAt = nil
        }
        guard liveQueued < 256 else {
            startLiveWriter()
            fail(c, allowsHistory ? "Live sample storage is behind. Reconnecting to recover history." :
                 "Live sample storage is behind. Check iPhone storage. Live readings may have gaps.")
            return
        }
        ledger.counts.liveSamples += 1
        stream.yield(.sample(sample))
        // Coalesce bursts directly in contiguous storage. A reconnect to the
        // same identifier still starts an independent run of observations.
        if livePending.last?.link == c.link {
            livePending[livePending.count - 1].samples.append(sample)
        } else {
            livePending.append(.init(link: c.link, samples: [sample]))
        }
        liveQueued += 1
        startLiveWriter()
    }

    // Retain a failed batch separately so new readings never change its
    // idempotency key. Retry on new input or an explicit drain, never in a loop.
    func startLiveWriter() {
        guard liveWriter == nil, liveInFlight != nil || !livePending.isEmpty else { return }
        // A synchronous disconnect can drop the owner's last reference before
        // this task starts. Hold accepted samples until the commit resolves.
        liveWriter = Task {
            defer { self.liveWriter = nil }
            while self.liveInFlight != nil || !self.livePending.isEmpty {
                let run: LiveRun
                if let retry = self.liveInFlight {
                    run = retry
                } else {
                    run = self.livePending.removeFirst()
                    self.liveQueued -= run.samples.count
                    self.liveInFlight = run
                }
                let first = run.samples[0]
                let batch = StrapBatch(deviceID: first.deviceID, family: first.family,
                                       samples: run.samples, frames: [], historical: false,
                                       endToken: nil, endTimestamp: nil)
                do {
                    try await self.commit(batch)
                    self.liveInFlight = nil
                    // A disconnect (including quiesce) retires the link. A new
                    // connection to the same device cannot inherit its callbacks.
                    if self.current?.link == run.link { self.onLiveCommit?(first.deviceID) }
                } catch {
                    if let c = self.ready, c.link == run.link {
                        c.heart.rejected = true
                        self.reconcileHeart(c)
                    }
                    if self.current?.link == run.link {
                        self.issue("A live reading couldn’t be saved. Check available iPhone storage.")
                    }
                    throw error
                }
            }
        }
    }
}
