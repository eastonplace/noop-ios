import Foundation

/// There is intentionally no public "write opcode" API. The two families share
/// some numeric commands but not their contracts (notably haptics and clocks).
enum Command: Equatable {
    case handshake, proof, clock, legacyClock, readClock, battery, range, history
    case syncPrompt, stopRaw, realtime(Bool), acknowledge(Data), broadcast(Bool)
    case zone(top: Bool)
    case buzz, legacyBuzz, alarm(UInt32?), readAlarm

    func body(_ family: StrapFamily, at seconds: UInt32) -> (id: UInt8, data: [UInt8]) {
        let four = family == .whoop4
        let effects: [UInt8] = [47, 152, 0, 0, 0, 0, 0, 0]
        var payload: [UInt8] = []
        switch self {
        case .handshake: return four ? (26, [0]) : (145, [1])
        case .proof: return (145, [1])
        case .clock, .legacyClock:
            if !four { payload.append(1) }
            payload.appendLE(seconds)
            payload += four ? [0, 0, 0, 0] : [0, 0]
            if self == .legacyClock { payload.append(0) }
            return (four ? 10 : 146, payload)
        case .readClock: return four ? (11, [0]) : (147, [1])
        case .syncPrompt:
            // Gen 5 timed sync notifications. Revision 2, two little-endian UInt16s.
            let interval = AdaptiveHeart.interval, duration = AdaptiveHeart.lifetime
            return (96, [2, UInt8(interval & 255), UInt8(interval >> 8),
                         UInt8(duration & 255), UInt8(duration >> 8)])
        case .stopRaw: return (63, [0])
        case .battery: return (26, [0])
        case .range: return (34, [0])
        case .history: return (22, [0])
        case .acknowledge(let token): return (23, [1] + token)
        case .realtime(let active): return (3, [active ? 1 : 0])
        case .broadcast(let active):
            if four { return (14, [active ? 1 : 0]) }
            payload = [1] + "whoop_live_hr_in_adv_ind_pkt".utf8
            payload.append(contentsOf: repeatElement(0, count: 33 - payload.count))
            payload.append(active ? 49 : 48)
            return (119, payload)
        case .zone(let top):
            // Ryan AppModel.coachZone and WhoopProtocol/HapticPayloads.swift.
            // One immediate pattern. 5/MG encodes additional repeats, 4 total pulses.
            let pulses: UInt8 = top ? 3 : 1
            if four { return (79, [2, pulses, 0, 0, 0]) }
            return (19, [1] + effects + [0, 0, pulses - 1])
        case .buzz:
            if four { return (79, [2, 3, 0, 0, 0]) }
            return (19, [1] + effects + [0, 0, 3])
        case .legacyBuzz: return (68, [1])
        case .alarm(let target):
            // On 5/MG, use slot 1 only. Never clear someone else's slots.
            guard let target else { return four ? (69, [1]) : (69, [2, 1]) }
            payload = four ? [1] : [4, 1]
            payload.appendLE(target)
            payload += [0, 0]
            if four { payload += [0, 0] }
            else { payload += effects + [0, 0, 7, 30, 0] }
            return (66, payload)
        case .readAlarm: return (67, four ? [1] : [4, 1])
        }
    }

    static func batteryPercent(_ data: [UInt8], family: StrapFamily) -> Int? {
        if family == .whoop4 {
            guard data.count >= 2, data.short(0) <= 1000 else { return nil }
            return (data.short(0) + 5) / 10
        }
        guard data.count >= 4 else { return nil }
        let value = data.word(0)
        return value <= 100 ? Int(value) : nil
    }

    static func alarmMatches(_ body: [UInt8], family: StrapFamily, requested: UInt32?) -> Bool {
        if family == .whoop5 {
            // An all-zero time can also be a read failure. It cannot prove disarm.
            guard let requested, body.count >= 21 else { return false }
            return body.starts(with: Command.alarm(requested).body(.whoop5, at: 0).data)
        }
        if body.count == 11 {
            return body[0] == 1 && body[1] == (requested == nil ? 0 : 1)
                && body.word(2) == (requested ?? 0)
        }
        guard let requested else { return false }
        switch body.count {
        case 4: return body.word(0) == requested
        case 5, 7, 9: return body.first == 1 && body.word(1) == requested
        default: return false
        }
    }

    static func rangeBounds(_ body: [UInt8], now: Date) -> ClosedRange<Int>? {
        guard body.count >= 65, body[0] == 1 else { return nil }
        let dates = stride(from: 33, through: 57, by: 8).map { Int(body.word($0)) }
            .filter { $0 >= 1_700_000_000 && Double($0) <= now.timeIntervalSince1970 + 300 }
        guard let start = dates.min(), let end = dates.max(), start < end else { return nil }
        return (start - 7 * 86400)...(end + 7 * 86400)
    }
}
