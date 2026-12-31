import Foundation
import Testing
@testable import NOOPBluetooth

@MainActor
struct PowerTests {
    /// Revision 1 with synthetic identity bytes and a gauge in tenths of a percent.
    private func pack(_ tenths: Int) -> [UInt8] {
        var body = [UInt8](repeating: 0, count: 28)
        body[0] = 1
        body[1] = 42
        body[23] = UInt8(truncatingIfNeeded: tenths)
        body[24] = UInt8(tenths >> 8)
        return body
    }

    private func send(_ f: Fixture, _ code: UInt8, _ ago: UInt32, _ body: [UInt8] = [], length: UInt8? = nil) {
        var data: [UInt8] = [48, 1, code, 0]
        data.appendLE(1_800_000_000 - ago)
        data += [0, 0, length ?? UInt8(body.count), 0]
        f.radio.notify(Wire.encode(f.family, data + body))
    }

    @Test func packNeverMakesBatteryHistoryOrChangesLowPowerPolicy() async throws {
        let f = Fixture(), client = f.client
        client.setSyncPolicy(.init(powerSaving: true))
        f.verify()
        let c = try #require(client.ready)
        client.battery(c, 12)
        let writes = f.writes
        send(f, 21, 12)
        #expect(client.power.pack != nil && client.power.pack?.level == nil)
        send(f, 109, 11, pack(0))
        #expect(client.power.pack?.level == 0 && client.isCharging == nil)
        #expect(client.backgroundMinutes == 45)
        send(f, 109, 9, pack(569))
        #expect(client.power.pack?.level == 57 && client.power.chargingAt == nil)
        send(f, 7, 8)
        #expect(client.power.chargingAt != nil && client.backgroundMinutes == 15)
        send(f, 8, 7)
        #expect(client.isCharging == false && client.power.pack?.level == 57)
        #expect(client.backgroundMinutes == 45)
        send(f, 22, 4)
        send(f, 109, 5, pack(790))
        send(f, 21, 4)
        #expect(client.power.pack == nil && client.isCharging == false)
        #expect(f.writes == writes && c.level == 12)
        client.stream.finish()
        var levels = [Int](), changes = 0
        for await event in client.events {
            if case .battery(let reading) = event { levels.append(reading.level) }
            if case .powerChanged = event { changes += 1 }
        }
        #expect(levels == [12] && changes == 6)
    }

    @Test func invalidAbsentExpiredOrReplayedPacksAreNeverDisplayed() throws {
        let f = Fixture()
        f.verify()
        send(f, 109, 46, pack(440))
        send(f, 109, 8, Array(pack(440).prefix(24)))
        send(f, 109, 8, pack(440), length: 40)
        send(f, 109, 8, pack(1001))
        var bad = pack(700)
        bad[0] = 2
        send(f, 109, 8, bad)
        #expect(f.client.power.pack == nil)
        send(f, 109, 8, pack(1000))
        send(f, 21, 8)
        #expect(f.client.power.pack?.level == 100)
        send(f, 7, 3)
        let aged = f.client.power.fresh(at: Captures.now.addingTimeInterval(892))
        #expect(aged.pack == nil && aged.chargingAt != nil)
        #expect(aged.fresh(at: Captures.now.addingTimeInterval(900)) == StrapPower())
        var empty = pack(0)
        empty[1] = 0
        send(f, 109, 2, empty)
        #expect(f.client.power.pack == nil)
        send(f, 109, 1, pack(741))
        f.client.disconnect()
        f.verify()
        #expect(f.client.power == StrapPower())
        f.sync()
        f.radio.notify(Captures.start)
        send(f, 109, 0, pack(750))
        #expect(f.client.power.pack == nil)
        let four = Fixture(.whoop4)
        four.verify()
        send(four, 109, 0, pack(500))
        #expect(four.client.power.pack == nil)
    }

    @Test func freshGaugeRestoresChargingEvenWithNoAttachmentEvent() {
        let f = Fixture()
        f.verify()
        var gauge: [UInt8] = [2]
        gauge.appendLE(683)
        gauge.appendLE(3920)
        gauge += [1] + Array(repeating: 0, count: 9)
        send(f, 3, 7, gauge, length: 14)
        #expect(f.client.power == StrapPower() && f.client.ready?.level == nil)
        send(f, 3, 7, gauge)
        #expect(f.client.ready?.level == 68 && f.client.power.chargingAt != nil)
        #expect(f.client.power.pack == nil)
        send(f, 22, 1)
        send(f, 7, 2)
        send(f, 3, 1, gauge)
        #expect(f.client.isCharging == false && f.client.power == StrapPower())
    }
}
