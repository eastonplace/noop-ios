import Foundation

/// Live, link-local signals. The strap and the pack report on different clocks.
public struct StrapPower: Equatable, Sendable {
    public static let lifetime: TimeInterval = 15 * 60

    public struct Pack: Equatable, Sendable {
        /// Nil between attachment and the first gauge report. Zero is a real reading.
        public let level: Int?
        public let observedAt: Date

        public init(level: Int?, observedAt: Date) {
            self.level = level
            self.observedAt = observedAt
        }
    }

    public let chargingAt: Date?
    public let pack: Pack?

    public init(chargingAt: Date? = nil, pack: Pack? = nil) {
        self.chargingAt = chargingAt
        self.pack = pack
    }

    public func fresh(at now: Date) -> Self {
        func current(_ date: Date) -> Bool { (0..<Self.lifetime).contains(now.timeIntervalSince(date)) }
        return Self(chargingAt: chargingAt.flatMap { current($0) ? $0 : nil },
                    pack: pack.flatMap { current($0.observedAt) ? $0 : nil })
    }
}

extension StrapClient {
    public var power: StrapPower {
        guard let c = ready else { return StrapPower() }
        return StrapPower(chargingAt: c.charging == true ? c.chargeReading?.date : nil, pack: c.pack)
            .fresh(at: now())
    }

    /// Called only for fresh, live Gen 5 events. Compare strap timestamps
    /// before clamping to receipt time, since the strap clock may run ahead.
    func powerEvent(_ c: Connection, code: UInt8, bytes: [UInt8], body: Int, time: UInt32, date: Date) {
        let end = bytes.count - 4
        guard time > (c.lastEvent[22] ?? 0) else { return }
        switch code {
        case 21, 22, 109:
            guard time >= (c.lastEvent[109] ?? 0), time >= (c.lastEvent[21] ?? 0) else { return }
            if code == 109 {
                guard packReport(c, bytes, body: body, end: end, at: date) else { return }
            } else if code == 21 {
                // An empty pack can attach without ever starting a charge.
                if c.pack == nil || time > (c.lastEvent[109] ?? 0) {
                    c.pack = .init(level: nil, observedAt: date)
                }
            } else {
                c.pack = nil
                if time >= (c.lastEvent[7] ?? 0), time >= (c.lastEvent[3] ?? 0) {
                    charge(c, false, at: date)
                }
            }
            c.lastEvent[code] = time
            stream.yield(.powerChanged)
        case 3, 7, 8:
            guard time >= (c.lastEvent[3] ?? 0), time >= (c.lastEvent[7] ?? 0),
                  time > (c.lastEvent[8] ?? 0) else { return }
            if code == 3 {
                // Live revision 2 gauges restore charging after reconnect and
                // refresh it during long charges. Gen 4 uses different offsets.
                guard body + 19 <= end, (19...20).contains(bytes.short(body - 2)),
                      body + bytes.short(body - 2) <= end, bytes[body] == 2,
                      bytes.word(body + 1) <= 1000, bytes[body + 9] <= 1 else { return }
                charge(c, bytes[body + 9] == 1, at: date)
                if date > (c.batteryDate ?? .distantPast) {
                    battery(c, (bytes.short(body + 1) + 5) / 10, observedAt: date)
                }
            } else {
                charge(c, code == 7, at: date)
            }
            c.lastEvent[code] = time
            stream.yield(.powerChanged)
        default: break
        }
    }

    /// WHOOP 5/MG event 109. The first byte is a revision on some firmware,
    /// even when the rest of the record is empty. Never retain accessory IDs.
    private func packReport(_ c: Connection, _ bytes: [UInt8], body: Int, end: Int, at date: Date) -> Bool {
        guard body + 27 <= end, (27...28).contains(bytes.short(body - 2)),
              body + bytes.short(body - 2) <= end, bytes[body] <= 1 else { return false }
        let raw = bytes.short(body + 23)
        guard raw <= 1000 else { return false }
        if !bytes[(body + 1)..<(body + 23)].contains(where: { $0 != 0 }) {
            guard raw == 0 else { return false }
            c.pack = nil
        } else {
            guard bytes[body] == 1 else { return false }
            c.pack = .init(level: (raw + 5) / 10, observedAt: date)
        }
        return true
    }
}
