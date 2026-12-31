import Foundation

struct Request {
    let command: Command
    let ticket: UInt64
    let alarmID: UUID?
    let transferID: UUID?
    var origin: UInt8 = 0
    var sent = ContinuousClock.now
}

struct AlarmRequest {
    let id = UUID()
    let target: UInt32?
    let retry: Bool
    var att = false
    var matched = false
    var clockVerified = false
}

extension StrapClient {
    func enqueue(_ c: Connection, _ commands: [Command], alarmID: UUID? = nil, transferID: UUID? = nil) {
        guard current === c else { return }
        guard c.queue.count + commands.count <= 32 else {
            fail(c, "WHOOP command backlog. Reconnecting safely.")
            return
        }
        for command in commands {
            ticket &+= 1
            if case .broadcast(let target) = command {
                c.latestBroadcastTicket = ticket
                broadcastStatus.update(.requested, target: target)
            }
            c.queue.append(Request(command: command, ticket: ticket, alarmID: alarmID, transferID: transferID))
        }
        pump(c)
    }

    func pump(_ c: Connection) {
        guard current === c, let device = c.device, c.writing == nil, c.sendDelay == nil else { return }
        while !c.queue.isEmpty {
            var request = c.queue.removeFirst()
            if !allowsHistory {
                switch request.command {
                case .history, .range, .acknowledge: continue
                default: break
                }
            }
            if let id = request.alarmID, id != c.alarm?.id { continue }
            if let id = request.transferID, id != c.history?.id { continue }
            switch (c.phase, request.command) {
            case (.bonding, .handshake), (.proving, .proof), (.ready, _): break
            default: continue
            }
            if request.command == .syncPrompt {
                guard adaptiveCandidate(c), c.history == nil else { continue }
                c.heart.requested = .now
            }
            if request.command == .realtime(false) && (!c.heart.paused || !adaptiveCandidate(c) || !c.heart.timely(at: .now) || c.history != nil) {
                c.heart.paused = false
                signal.paused = false
                checkSignal(c, at: .now)
                continue
            }
            let seconds = now().timeIntervalSince1970
            guard seconds.isFinite, seconds >= 1_700_000_000, seconds <= Double(UInt32.max) else {
                fail(c, "Check iPhone date and time before syncing.")
                return
            }
            if case .alarm(let target?) = request.command, Double(target) <= seconds {
                c.alarm = nil
                stream.yield(.alarm(device.id, .unverified))
                continue
            }
            let command = request.command.body(device.family, at: UInt32(seconds))
            if request.command == .handshake && device.family == .whoop5 { request.origin = 1 }
            else {
                sequence &+= 1
                if sequence == 1 { sequence &+= 1 } // reserved for CLIENT_HELLO
                request.origin = sequence
            }
            request.sent = .now
            if request.command == .battery { c.lastBatteryRequest = request.sent }
            if request.command == .history { c.history?.startedOnWire = true }
            c.writing = request
            switch request.command {
            case .syncPrompt, .proof, .range, .battery, .readAlarm, .readClock, .broadcast, .alarm:
                c.waiting[command.id] = request
            default: break
            }
            let bytes = Wire.encode(device.family, [35, request.origin, command.id] + command.data)
            let expected = request.ticket
            c.writeTimeout = later(request.command == .handshake ? 25 : 8) { [weak c] client in
                guard let c, c.writing?.ticket == expected else { return }
                client.fail(c, "WHOOP write timed out.")
            }
            ledger.counts.writes += 1
            ledger.counts.writtenBytes += bytes.count
            if request.command == .realtime(true) { ledger.counts.realtimeRequests += 1 }
            radio.write(Data(bytes), link: c.link, ticket: expected)
            return
        }
    }

    func completed(_ c: Connection) {
        guard let request = c.writing else { return }
        c.writeTimeout?.cancel()
        c.writing = nil
        switch request.command {
        case .broadcast(let target):
            if c.latestBroadcastTicket == request.ticket, broadcastStatus.stage == .requested {
                broadcastStatus.update(.sent, target: target)
            }
        case .handshake:
            c.phase = .subscribing
            radio.subscribe(c.link)
        case .proof:
            c.proofATT = true
            authorize(c)
        case .realtime(true) where c.heart.checkResume:
            c.heart.checkResume = false
            c.resumeTimer = later(5) { [weak c] client in
                if let c { client.checkResume(c, sent: request.sent) }
            }
        case .acknowledge:
            if let transfer = c.history, request.transferID == transfer.id { acknowledged(c, transfer) }
        case .range:
            if let active = c.history, active.id == request.transferID, !active.requested {
                c.rangeTimeout = later(1.5) { [weak c] client in
                    guard let c, c.history?.id == request.transferID else { return }
                    client.sendHistory(c)
                }
            }
        case .readAlarm:
            if request.alarmID == c.alarm?.id {
                c.alarm?.att = true
                confirm(c)
                if c.alarm != nil {
                    c.alarmTimeout = later(2) { [weak c] client in
                        guard let c, client.ready === c, let a = c.alarm, a.id == request.alarmID else { return }
                        if a.retry {
                            c.alarm = nil
                            client.stream.yield(.alarm(c.id, .unverified))
                        } else { client.arm(c, target: a.target, retry: true) }
                    }
                }
            }
        default: break
        }
        if let id = request.alarmID, id == c.alarm?.id, request.command != .readAlarm {
            let delay: Double = if case .alarm = request.command { 1 } else { 0.15 }
            c.sendDelay = later(delay) { [weak c] client in
                guard let c else { return }
                c.sendDelay = nil
                client.pump(c)
            }
        } else { pump(c) }
    }

    func arm(_ c: Connection, target: UInt32?, retry: Bool) {
        c.alarmTimeout?.cancel()
        c.queue.removeAll { $0.alarmID != nil }
        let a = AlarmRequest(target: target, retry: retry)
        c.alarm = a
        var commands: [Command] = []
        if target != nil {
            commands.append(.clock)
            if c.device?.family == .whoop4 { commands.append(.legacyClock) }
            commands.append(.readClock)
        }
        // A delayed read must not re-trigger a side effect. Retry only clock/readback.
        if !retry { commands.append(.alarm(target)) }
        commands.append(.readAlarm)
        enqueue(c, commands, alarmID: a.id)
    }

    private func confirm(_ c: Connection) {
        guard let a = c.alarm, a.att && a.matched, a.target == nil || a.clockVerified else { return }
        c.alarm = nil
        c.alarmTimeout?.cancel()
        let date = a.target.map { Date(timeIntervalSince1970: Double($0)) }
        stream.yield(.alarm(c.id, .confirmed(date)))
    }

    // ATT delivery and matching command response are independent evidence. Never
    // infer a successful physical action from a transport callback.
    func response(_ c: Connection, _ bytes: [UInt8], family: StrapFamily) {
        let h = family.headerSize
        let end = bytes.count - 4
        guard end >= h + 5 else { return }
        let cmd = bytes[h + 2]
        guard let req = c.waiting[cmd], req.origin == bytes[h + 3],
              req.sent.duration(to: .now) < .seconds(15) else { return }
        if let id = req.alarmID, c.alarm?.id != id { return }
        if let id = req.transferID, c.history?.id != id { return }
        let result = bytes[h + 4]
        if result == 2 { return } // pending, including revision-1 GET_HELLO
        c.waiting[cmd] = nil
        let payload = Array(bytes[h + 5..<end])
        if req.command == .syncPrompt {
            c.heart.accepted = result == 1
            if result != 1 { c.heart.rejected = true }
            return
        }
        if req.command == .proof {
            guard c.phase == .proving, family == .whoop5 else { return }
            guard result == 1, payload.count >= 107, payload.first == 1,
                  payload.dropFirst().contains(where: { $0 != 0 }) else {
                fail(c, "WHOOP 5/MG rejected the session check.")
                return
            }
            c.proofResponse = true
            authorize(c)
            return
        }
        guard result == 1 else {
            if case .broadcast(let target) = req.command, c.latestBroadcastTicket == req.ticket {
                broadcastStatus.update(.declined, target: target)
                broadcast = nil
                issue("WHOOP did not accept HR broadcast.")
            }
            if case .alarm = req.command { issue("WHOOP did not accept the alarm update.") }
            return
        }
        switch req.command {
        case .range:
            c.history?.bounds = Command.rangeBounds(payload, now: now())
            sendHistory(c)
        case .battery:
            if let level = Command.batteryPercent(payload, family: family) { battery(c, level) }
        case .readAlarm:
            guard let a = c.alarm, a.id == req.alarmID else { return }
            c.alarm?.matched = Command.alarmMatches(payload, family: family, requested: a.target)
            confirm(c)
        case .readClock:
            let shift = family == .whoop4 ? 0 : 1
            guard payload.count >= shift + 4, shift == 0 || payload[0] == 1 else { return }
            let skew = now().timeIntervalSince1970 - Double(payload.word(shift))
            if abs(skew) > 60 {
                issue("WHOOP clock differs from iPhone. Check wake alarms.")
                if req.alarmID != nil {
                    c.alarm = nil
                    stream.yield(.alarm(c.id, .unverified))
                }
            } else if req.alarmID != nil {
                c.alarm?.clockVerified = true
                confirm(c)
            }
        default: break
        }
    }
}
