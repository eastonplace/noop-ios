import Foundation
import Testing
@testable import NOOPBluetooth

// Published packet fixtures from the fork's Whoop4HistoricalV24HardwareTests,
// Whoop5HistoricalTests and Whoop5CommandResponseTests. Never use a user's database.
enum Captures {
    static let old = hex("aa6400a12f18054c1c0a023ed0266a5037805418016d022b0234020000000000006b07ff00" +
                          "85593c1f65cebed7b3e63eb85a5f3f000080401f65cebed7b3e63eb85a5f3f500264025d03" +
                          "640229014009010c020c00000000000f0001c4020000000000008fdeb278")
    static let new = hex("aa01740001003fb12f1280733d8401b69f266a66460066025a0265020000000000007b0a8d656463ff0012163cf6a439bf2924fd3ed763fe3e3200aa000000000000000000f7000901f10b0007010c020c00000000000000000000000000000000000000000000000100656f1e1e0000009d61a7c00000003e862817")
    static let start = hex("aa012c0001002cd1312c0184a3266ad7230d0000005200000000000000320000002600000001000000000000000b010034497926")
    static let end = hex("aa011c00010023d1316a0284a3266a0a373d00000041b601001000000000000044d21e3d")
    static let now = Date(timeIntervalSince1970: 1_800_000_000)
    static func device(_ family: StrapFamily) -> StrapDevice {
        StrapDevice(id: UUID(), name: family.title, family: family, rssi: nil)
    }
    static func hex(_ value: String) -> [UInt8] {
        let items = Array(value)
        return stride(from: 0, to: items.count, by: 2).map { UInt8(String(items[$0...($0 + 1)]), radix: 16)! }
    }
    static func frame(_ family: StrapFamily, _ command: Command, _ origin: UInt8 = 0) -> [UInt8] {
        let pair = command.body(family, at: 1_800_000_000)
        return Wire.encode(family, [35, origin, pair.id] + pair.data)
    }
}

struct WireTests {
    @Test func standardNotificationsHandleNonzeroOffsetsAndEveryTruncation() {
        let d = Captures.device(.whoop4)
        let bytes = Data([0xFF, 31, 90, 0, 55, 0, 0, 4, 0, 2]).dropFirst()
        let decoded = Sensors.standard(bytes, device: d, now: Captures.now)
        #expect(decoded?.bpm == 90 && decoded?.rr == [1000, 500])
        for n in 0..<bytes.count {
            let short = Sensors.standard(bytes.prefix(n), device: d, now: Captures.now)
            if n == 7 { #expect(short?.rr == [1000]) }
            else { #expect(short == nil) }
        }
    }

    @Test func knownCommands() {
        #expect(Captures.frame(.whoop5, .handshake, 1) == Captures.hex("aa0108000001e67123019101363e5c8d"))
        let end = Data(Captures.end[21..<29])
        #expect(Captures.frame(.whoop5, .acknowledge(end)) == Captures.hex("aa0110000001e0d12300170141b6010010000000667da4fb"))
        #expect(Command.clock.body(.whoop5, at: 1).data == [1,1,0,0,0,0,0])
        #expect(Command.clock.body(.whoop4, at: 1).data == [1,0,0,0,0,0,0,0])
        #expect(Command.legacyClock.body(.whoop4, at: 1).data.count == 9)
        #expect(Command.alarm(0x44332211).body(.whoop4, at: 0).data == [1,17,34,51,68,0,0,0,0])
        #expect(Command.alarm(nil).body(.whoop5, at: 0).data == [2,1])
        #expect(Command.broadcast(true).body(.whoop4, at: 0) == (14, [1]))
        #expect(Command.broadcast(false).body(.whoop5, at: 0).data.count == 34)
        #expect(Command.broadcast(false).body(.whoop5, at: 0).data.last == 48)
        #expect(Command.buzz.body(.whoop4, at: 0).id == 79)
        #expect(Command.buzz.body(.whoop5, at: 0).id == 19)
    }

    @Test func readbackRequiresExactStoredValue() {
        let epoch: UInt32 = 0x70332211
        let old: [UInt8] = [1,1,17,34,51,112,0,0,0,0,0]
        #expect(Command.alarmMatches(old, family: .whoop4, requested: epoch))
        #expect(!Command.alarmMatches(old, family: .whoop4, requested: epoch + 1))
        #expect(!Command.alarmMatches(old, family: .whoop4, requested: nil))
        #expect(!Command.alarmMatches([1], family: .whoop4, requested: nil))
        #expect(Command.alarmMatches([1] + Array(repeating: 0, count: 10), family: .whoop4, requested: nil))
        var rev4 = Command.alarm(epoch).body(.whoop5, at: 0).data
        #expect(rev4.count == 21)
        #expect(Command.alarmMatches(rev4, family: .whoop5, requested: epoch))
        rev4[8] = 0
        #expect(!Command.alarmMatches(rev4, family: .whoop5, requested: epoch))
        #expect(!Command.alarmMatches(Array(repeating: 0, count: 21), family: .whoop5, requested: nil))
    }

    @Test func publishedPacketsEverySplitAndAdjacent() {
        for (family, b) in [(StrapFamily.whoop4, Captures.old), (.whoop5, Captures.new),
                            (.whoop5, Captures.start), (.whoop5, Captures.end)] {
            for i in 0...b.count {
                var d = Deframer(family)
                let first = d.read(Data(b.prefix(i)))
                let second = d.read(Data(b.dropFirst(i) + b))
                #expect(first + second == [.packet(b), .packet(b)])
            }
            var other = Deframer(family == .whoop5 ? .whoop4 : .whoop5)
            #expect(!other.read(Data(b)).contains(.packet(b)))
        }
    }

    @Test func rejectEveryByteCorruptionAndRecover() {
        for (family, b) in [(StrapFamily.whoop4, Captures.old), (.whoop5, Captures.new)] {
            for i in b.indices {
                var d = Deframer(family)
                var bad = b
                bad[i] ^= 0x01
                #expect(d.read(Data(bad)) == [.corrupt])
                #expect(d.read(Data(b)) == [.packet(b)])
            }
            var d = Deframer(family)
            #expect(d.read(Data(repeating: 170, count: 20000)) == [.corrupt])
            #expect(d.read(Data([0,0,0] + b)) == [.corrupt, .packet(b)])
        }
    }

    @Test func invalidPuffinAlignmentAndLength() {
        var d = Deframer(.whoop5)
        for n in [0, 4, 7, 9, 8192, 65535] {
            var h: [UInt8] = [170,1,UInt8(truncatingIfNeeded: n),UInt8(n >> 8),1,0]
            let sum = Wire.puffin(h, 0)
            h += [UInt8(truncatingIfNeeded: sum), UInt8(sum >> 8)]
            #expect(d.read(Data(h)) == [.corrupt])
        }
    }

    @Test func sampleProvenance() throws {
        let old = try #require(Sensors.history(Captures.old, device: Captures.device(.whoop4), now: Captures.now))
        #expect(old.bpm == 109 && old.rr == [555,564])
        #expect(old.layout == 24 && old.gravity != nil)
        #expect(old.red == 592 && old.infrared == 612 && old.skinTemperatureRaw == 861)
        #expect(old.spo2 == nil && old.skinTemperature == nil && old.respiratoryRate == nil)
        let new = try #require(Sensors.history(Captures.new, device: Captures.device(.whoop5), now: Captures.now))
        #expect(new.bpm == 102 && new.rr == [602,613])
        #expect(new.gravity != nil && new.motion != nil)
        #expect(new.skinTemperature == 30.57 && new.stepCounter == 50)
        #expect(new.sleepState == 0 && new.activityClass == 0)
        #expect(new.spo2 == nil && new.respiratoryRate == nil)
        #expect(new.date.timeIntervalSince1970 == Double(Captures.new.word(15)))
    }

    @Test func noOutOfRangeHistoryOrInventedValues() {
        let d = Captures.device(.whoop5)
        #expect(Sensors.history(Captures.new, device: d, now: .distantPast) == nil)
        #expect(Sensors.history(Captures.new, device: d, now: Captures.now, bounds: 0...100) == nil)
        var b = Captures.new
        b[23] = 255
        #expect(Sensors.history(b, device: d, now: Captures.now) == nil)
        b[23] = 0
        b[9] = 27
        #expect(Sensors.history(b, device: d, now: Captures.now) == nil)
        b[9] = 18
        b.replaceSubrange(41...56, with: repeatElement(UInt8(255), count: 16))
        let s = Sensors.history(b, device: d, now: Captures.now)
        #expect(s?.gravity == nil && s?.motion == nil)
    }

    @Test func standardHeartRateFlags() {
        let d = Captures.device(.whoop4)
        let wide = Sensors.standard([31,90,0,55,0,0,4,0,2], device: d, now: Captures.now)
        #expect(wide?.bpm == 90 && wide?.rr == [1000,500] && wide?.worn == true)
        for bad: [UInt8] in [[], [1,60], [8,60], [0,0], [16,65,1], [16,65], [4,63], [0,255]] {
            #expect(Sensors.standard(bad, device: d, now: Captures.now) == nil)
        }
        #expect(Command.batteryPercent([171,1], family: .whoop4) == 43)
        #expect(Command.batteryPercent([47,0,0,0], family: .whoop5) == 47)
        #expect(Command.batteryPercent([47,1,0,0], family: .whoop5) == nil)
        #expect(Command.batteryPercent([255,255], family: .whoop4) == nil)
    }

    @Test func passiveWaveformsBoundedAndIndependent() {
        var r = [UInt8](repeating: 0, count: 1572)
        r[0] = 47; r[1] = 16; r[24] = 3
        r.replaceSubrange(26..<35, with: [3,255,255,2,0,0,1,255,255])
        let frame = Data(Wire.encode(.whoop5, r))
        #expect(StrapWaveform.decode(frame) == .ecg(revision: 16, samples: [-1,-131072,131071]))
        #expect(StrapWaveform.decode(frame + Data([0])) == nil)
        var damaged = frame
        damaged[100] ^= 4
        #expect(StrapWaveform.decode(damaged) == nil)
        r[25] = 2
        #expect(StrapWaveform.decode(Data(Wire.encode(.whoop5, r))) == nil)
        r = Array(r.prefix(228))
        r[1] = 17; r[24] = 1; r[25] = 0; r[26] = 0; r[27] = 128
        #expect(StrapWaveform.decode(Data(Wire.encode(.whoop5, r))) == .ecg(revision: 17, samples: [-32768]))
        r[24] = 101
        #expect(StrapWaveform.decode(Data(Wire.encode(.whoop5, r))) == nil)
        r = [UInt8](repeating: 0, count: 2128)
        r[0] = 47; r[1] = 20; r[18] = 1
        guard case .multichannelOptical(let columns) = StrapWaveform.decode(Data(Wire.encode(.whoop5, r))) else {
            Issue.record("Optical record rejected"); return
        }
        #expect(columns.count == 10 && columns[0] == [0])
        r[18] = 51
        #expect(StrapWaveform.decode(Data(Wire.encode(.whoop5, r))) == nil)
    }
}
