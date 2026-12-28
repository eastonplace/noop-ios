import Foundation
import WhoopProtocol
import NOOPBluetooth

@main
enum Compare {
    static let device = UUID()
    static let when = 1_800_000_000
    static let observed = Date(timeIntervalSince1970: Double(when))
    static let count = 256

    // Untimed fixture setup. Only timestamps and their body checksums vary.
    static func fixture(_ name: String) throws -> Data {
        let source = try String(contentsOfFile: "Tests/NOOPBluetoothTests/WireTests.swift", encoding: .utf8)
        let key = "static let \(name) = hex(\""
        let field = source.components(separatedBy: key)[1].prefix(while: { $0 != "\"" })
        let hex = Array(field)
        return Data(stride(from: 0, to: hex.count, by: 2).map { UInt8(String(hex[$0...($0 + 1)]), radix: 16)! })
    }
    static func inputs() throws -> [Data] {
        let sample = try fixture("new")
        var frames = [try fixture("start")]
        for i in 0..<count {
            var frame = sample
            withUnsafeBytes(of: UInt32(when - count + i).littleEndian) { frame.replaceSubrange(15..<19, with: $0) }
            let end = frame.count
            withUnsafeBytes(of: crc32(Array(frame), 8, end - 4).littleEndian) { frame.replaceSubrange((end-4)..<end, with: $0) }
            frames.append(frame)
        }
        frames.append(try fixture("end"))
        return frames
    }

    static func old(_ frames: [Data]) -> Streams {
        let parsed = frames.map { parseFrame(Array($0), family: .whoop5) }
        return extractHistoricalStreams(parsed, family: .whoop5, deviceClockRef: when, wallClockRef: when)
    }
    static func new(_ frames: [Data]) throws -> StrapBatch {
        try StrapReplay.decode(frames, family: .whoop5, deviceID: device, observedAt: observed)
    }

    static func verify(_ a: Streams, _ b: StrapBatch) {
        precondition(a.hr.count == count && b.samples.count == count)
        precondition(a.rr.map(\.rrMs) == b.samples.flatMap(\.rr))
        precondition(a.skinTemp.map(\.raw) == b.samples.compactMap(\.skinTemperatureRaw))
        precondition(a.steps.map(\.counter) == b.samples.compactMap(\.stepCounter))
        precondition(a.steps.map(\.activityClass) == b.samples.map(\.activityClass))
        precondition(a.sleepState.map(\.state) == b.samples.compactMap(\.sleepState))
        precondition(a.gravity.map { SIMD3($0.x, $0.y, $0.z) } == b.samples.compactMap(\.gravity))
        for (row, sample) in zip(a.hr, b.samples) {
            precondition(row.ts == Int(sample.date.timeIntervalSince1970) && row.bpm == sample.bpm)
        }
    }

    struct Trial {
        let cpu, wall: Double
        init(_ decode: () throws -> Int) rethrows {
            let before = clock()
            let start = DispatchTime.now().uptimeNanoseconds
            let n = try decode()
            wall = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
            cpu = Double(clock() - before) * 1000 / Double(CLOCKS_PER_SEC)
            precondition(n == count)
        }
    }

    static func main() throws {
        let frames = try inputs()
        verify(old(frames), try new(frames))
        print("WHOOP 5 v18, \(count) rows. HR, time, RR, temperature raw, counter, activity, gravity, sleep match.")
        var baseline: [Trial] = [], current: [Trial] = []
        for i in 0..<35 {
            func ref() -> Trial { Trial { old(frames).hr.count } }
            func rewrite() throws -> Trial { try Trial { try new(frames).samples.count } }
            if i.isMultiple(of: 2) {
                baseline.append(ref())
                current.append(try rewrite())
            } else {
                current.append(try rewrite())
                baseline.append(ref())
            }
        }
        print("31 alternating timed pairs after 4 warmups, milliseconds per block")
        for (name, key) in [("wall", \Trial.wall), ("process CPU", \Trial.cpu)] {
            let a = baseline.dropFirst(4).map { $0[keyPath: key] }.sorted()
            let b = current.dropFirst(4).map { $0[keyPath: key] }.sorted()
            print(name, String(format: "2.0.4 p50 %.3f p95 %.3f, 3.0 p50 %.3f p95 %.3f, %.1f%% lower median",
                               a[15], a[29], b[15], b[29], 100 * (1 - b[15]/a[15])))
        }
    }
}
