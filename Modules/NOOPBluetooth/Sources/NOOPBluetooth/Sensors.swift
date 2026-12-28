import Foundation

enum Sensors {
    private static func validHR(_ value: Int) -> Int? { (25...240).contains(value) ? value : nil }

    static func standard<Bytes: ContiguousBytes & Collection>(_ input: Bytes, device: StrapDevice, now: Date)
        -> StrapSample? where Bytes.Element == UInt8 {
        input.withUnsafeBytes { standardReading($0, device: device, now: now) }
    }

    // The raw buffer is valid only during withUnsafeBytes. Validate all field
    // widths before indexing. Decoded values never retain the notification.
    private static func standardReading(_ bytes: UnsafeRawBufferPointer, device: StrapDevice, now: Date) -> StrapSample? {
        func short(_ i: Int) -> Int { Int(bytes[i]) | Int(bytes[i + 1]) << 8 }
        guard let flags = bytes.first, flags & 0xe0 == 0 else { return nil }
        let wide = flags & 1 != 0
        var cursor = wide ? 3 : 2
        if flags & 8 != 0 { cursor += 2 }
        guard bytes.count >= cursor, flags & 6 != 4,
              let bpm = validHR(wide ? short(1) : Int(bytes[1])) else { return nil }
        var sample = StrapSample(deviceID: device.id, family: device.family, transport: .standard, date: now)
        sample.bpm = bpm
        if flags & 4 != 0 { sample.worn = true }
        if flags & 16 != 0 {
            guard cursor < bytes.count, (bytes.count - cursor).isMultiple(of: 2) else { return nil }
            sample.rr.reserveCapacity((bytes.count - cursor) / 2)
            while cursor < bytes.count {
                let ms = (short(cursor) * 1000 + 512) / 1024
                if ms != 0 { sample.rr.append(ms) }
                cursor += 2
            }
        }
        return sample
    }

    static func live(_ bytes: [UInt8], device: StrapDevice, now: Date) -> StrapSample? {
        let head = device.family.headerSize
        let end = bytes.count - 4
        guard end >= head + 10, let bpm = validHR(Int(bytes[head + 8])) else { return nil }
        // Use receipt time for a live reading. Some 4.0 firmware reports uptime here.
        var sample = StrapSample(deviceID: device.id, family: device.family, transport: .realtime, date: now)
        sample.bpm = bpm
        guard appendRR(bytes, at: head + 9, end: end, to: &sample) else { return nil }
        return sample
    }

    private static func appendRR(_ b: [UInt8], at i: Int, end: Int, to s: inout StrapSample) -> Bool {
        let count = Int(b[i])
        guard count <= 4, i + 1 + 2 * count <= end else { return false }
        if count > 1 { s.rr.reserveCapacity(count) }
        for j in 0..<count {
            let ms = b.short(i + 1 + 2 * j)
            if ms > 0 { s.rr.append(ms) }
        }
        return true
    }

    static func history(_ b: [UInt8], device: StrapDevice, now: Date,
                        bounds: ClosedRange<Int>? = nil) -> StrapSample? {
        let v4 = device.family == .whoop4
        let h = device.family.headerSize
        let end = b.count - 4
        guard end >= h + 11 else { return nil }
        let raw = b[h] == 43
        guard b[h] == 47 || (raw && v4 && b.count == 1928) else { return nil }
        let seconds = Int(b.word(h + 7))
        guard seconds >= 1_700_000_000, Double(seconds) <= now.timeIntervalSince1970 + 300,
              bounds?.contains(seconds) != false else { return nil }
        let version = b[h + 1]
        var sample = StrapSample(deviceID: device.id, family: device.family,
                                 transport: raw ? .raw : .historical,
                                 date: Date(timeIntervalSince1970: Double(seconds)))
        sample.layout = version
        sample.recordIndex = b.word(h + 3)

        func float(_ i: Int) -> Double { Double(Float(bitPattern: b.word(i))) }
        func axis(_ i: Int) -> Double { Double(Int16(truncatingIfNeeded: b.short(i))) / 16384 }
        func gravity(_ v: SIMD3<Double>) -> SIMD3<Double>? {
            let n = (v * v).sum()
            return (0.25...2.25).contains(n) ? v : nil
        }
        if v4 && !raw && version == 25 {
            guard end >= 79 else { return nil }
            sample.gravity = gravity(.init(axis(73), axis(75), axis(77)))
            return sample.gravity == nil ? nil : sample
        }
        guard (v4 ? raw || [5, 7, 9, 12, 24].contains(version) : version == 18) else { return nil }
        let hr = v4 ? 21 : 22
        guard end >= hr + 2, appendRR(b, at: hr + 1, end: end, to: &sample) else { return nil }
        sample.bpm = validHR(Int(b[hr]))
        if !raw && v4 && (version == 12 || version == 24) {
            if end >= 52 { sample.gravity = gravity(.init(float(40), float(44), float(48))) }
            if end >= 72 {
                sample.red = b.short(68)
                sample.infrared = b.short(70)
            }
            // These are ADC channels, not a calibrated temperature, oxygen percentage or bpm.
            if end >= 74 { sample.skinTemperatureRaw = b.short(72) }
            if end >= 82 { sample.respirationRaw = b.short(80) }
        } else if !v4 {
            if end >= 45, (0...8).contains(float(41)) { sample.motion = float(41) }
            if end >= 57 { sample.gravity = gravity(.init(float(45), float(49), float(53))) }
            if end >= 59 { sample.stepCounter = b.short(57) }
            if end >= 64, b[63] < 3 { sample.activityClass = Int(b[63]) }
            if end >= 75 {
                let temp = b.short(73)
                sample.skinTemperatureRaw = temp
                if (1500...4500).contains(temp) { sample.skinTemperature = Double(temp) / 100 }
            }
            if end >= 82 { sample.sleepState = Int(b[81] >> 4 & 3) }
        }
        guard sample.bpm != nil || !sample.rr.isEmpty || sample.gravity != nil ||
              sample.stepCounter != nil || sample.skinTemperatureRaw != nil else { return nil }
        return sample
    }
}

/// Optional raw research streams. Preserve these independently from scored vital signs.
/// All offsets refer to a WHOOP 5/MG packet with both checksums verified.
public enum StrapWaveform: Sendable, Equatable {
    case optical([Int16])
    case multichannelOptical(columns: [[Int32]])
    case accelerometerAndGyro(columns: [[Int16]])
    case ecg(revision: UInt8, samples: [Int32])

    public static func decode(_ packet: Data) -> Self? {
        guard packet.count <= Wire.frameLimit else { return nil }
        var decoder = Deframer(.whoop5)
        let outputs = decoder.read(packet)
        guard outputs.count == 1, case .packet(let b) = outputs[0],
              b.count == packet.count, b.count >= 40, b[8] == 47 || b[8] == 43 else { return nil }
        func signed(_ offset: Int, _ count: Int) -> [Int16] {
            (0..<count).map { Int16(truncatingIfNeeded: b.short(offset + 2 * $0)) }
        }
        switch (b[8], b[9]) {
        case (47, 26) where b.count == 88:
            return .optical(signed(27, 24))
        case (47, 20) where b.count == 2140:
            var columns: [[Int32]] = []
            for block in 0..<5 {
                let base = 26 + 422 * block
                let count = Int(b[base])
                guard count <= 50 else { return nil }
                for slot in [base + 21, base + 221] {
                    let series = (0..<count).map { Int32(bitPattern: b.word(slot + $0 * 4)) }
                    guard series.allSatisfy({ (-524288...524287).contains($0) }) else { return nil }
                    columns.append(series)
                }
            }
            return .multichannelOptical(columns: columns)
        case (47, 21) where b.count == 1244 && b.short(24) == 100 && b.short(630) == 100:
            return .accelerometerAndGyro(columns: [28, 228, 428, 640, 840, 1040].map { signed($0, 100) })
        case (47, 16) where b.count == 1584 && b.short(32) <= 500:
            // Sign extend the 18-bit value. Two tag bits and lead status stay in the archived frame.
            var values: [Int32] = []
            values.reserveCapacity(b.short(32))
            for i in 0..<b.short(32) {
                let p = 34 + 3 * i
                let high = Int32(b[p] & 3) << 16
                let value = high | (Int32(b[p+1]) << 8) | Int32(b[p+2])
                values.append((value << 14) >> 14)
            }
            return .ecg(revision: 16, samples: values)
        case (47, 17), (43, 17):
            let count = b.short(32)
            guard count <= 100, 34 + count * 2 <= b.count - 4 else { return nil }
            return .ecg(revision: 17, samples: signed(34, count).map(Int32.init))
        default:
            return nil
        }
    }
}
