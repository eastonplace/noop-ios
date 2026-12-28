import Foundation

extension StrapFamily {
    var headerSize: Int { self == .whoop4 ? 4 : 8 }
    var channels: [UInt8] { self == .whoop4 ? [3, 4, 5] : [3, 4, 5, 7] }
    func uuid(_ channel: UInt8 = 1) -> String {
        let base = self == .whoop4 ? "610800%02x-8d6d-82b8-614a-1c8cb0f8dcc6" : "fd4b00%02x-cce1-4033-93ce-002d5875f58a"
        return String(format: base, channel)
    }
}

extension Array where Element == UInt8 {
    // Caller bounds offsets to the checksum-protected body before loading.
    func short(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
    func word(_ i: Int) -> UInt32 { UInt32(short(i)) | UInt32(short(i + 2)) << 16 }
    mutating func appendLE(_ value: UInt32) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }
}

enum Wire {
    static let frameLimit = 8192

    // Generate constant tables once instead of allocating slices or running bit loops per packet.
    private static let bodyTable: [UInt32] = (0..<256).map { index in
        var r = UInt32(index)
        for _ in 0..<8 { r = r >> 1 ^ (r & 1 == 0 ? 0 : 0xedb88320) }
        return r
    }
    private static let harvardTable: [UInt8] = (0..<256).map { index in
        var r = UInt8(index)
        for _ in 0..<8 { r = r << 1 ^ (r < 128 ? 0 : 7) }
        return r
    }
    private static let puffinTable: [UInt16] = (0..<256).map { index in
        var r = UInt16(index)
        for _ in 0..<8 { r = r >> 1 ^ (r & 1 == 0 ? 0 : 0xa001) }
        return r
    }
    static func checksum(_ bytes: [UInt8], _ range: Range<Int>) -> UInt32 {
        var c = UInt32.max
        for i in range { c = (c >> 8) ^ bodyTable[Int(UInt8(truncatingIfNeeded: c) ^ bytes[i])] }
        return ~c
    }
    static func harvard(_ bytes: [UInt8], _ i: Int) -> UInt8 {
        harvardTable[Int(harvardTable[Int(bytes[i + 1])] ^ bytes[i + 2])]
    }
    static func puffin(_ bytes: [UInt8], _ i: Int) -> UInt16 {
        var c = UInt16.max
        for j in i..<(i + 6) { c = (c >> 8) ^ puffinTable[Int(UInt8(truncatingIfNeeded: c) ^ bytes[j])] }
        return c
    }

    static func encode(_ family: StrapFamily, _ body: [UInt8]) -> [UInt8] {
        precondition((2...frameLimit - 12).contains(body.count))
        let padding = family == .whoop4 ? 0 : (-body.count) & 3
        let length = body.count + padding + 4
        let lo = UInt8(truncatingIfNeeded: length), hi = UInt8(length >> 8)
        var packet: [UInt8] = []
        packet.reserveCapacity(length + family.headerSize)
        if family == .whoop4 {
            packet += [170, lo, hi]
            packet.append(harvard(packet, 0))
        } else {
            packet += [170, 1, lo, hi, 0, 1]
            let c = puffin(packet, 0)
            packet.append(UInt8(truncatingIfNeeded: c))
            packet.append(UInt8(c >> 8))
        }
        packet += body
        for _ in 0..<padding { packet.append(0) }
        packet.appendLE(checksum(packet, family.headerSize..<packet.count))
        return packet
    }
}

/// Per-characteristic state. Never append a partial packet to another stream.
/// A loss anywhere during an offload invalidates its ACK, even after resynchronization.
struct Deframer {
    let family: StrapFamily
    private var buffer: [UInt8] = []
    init(_ family: StrapFamily) { self.family = family }

    enum Output: Equatable { case corrupt, packet([UInt8]) }

    mutating func read(_ fragment: Data) -> [Output] {
        guard fragment.count <= 2 * Wire.frameLimit else {
            buffer.removeAll(keepingCapacity: true)
            return [.corrupt]
        }
        buffer.append(contentsOf: fragment)
        let head = family.headerSize
        var cursor = 0, results: [Output] = []
        func corrupt() {
            if case .corrupt = results.last { return }
            results.append(.corrupt)
        }
        while cursor < buffer.count {
            guard buffer[cursor] == 170 else { corrupt(); cursor += 1; continue }
            guard buffer.count - cursor >= head else { break }
            let valid: Bool
            let n: Int
            switch family {
            case .whoop4:
                valid = Wire.harvard(buffer, cursor) == buffer[cursor + 3]
                n = buffer.short(cursor + 1)
            case .whoop5:
                n = buffer.short(cursor + 2)
                valid = n.isMultiple(of: 4) && buffer[cursor + 1] == 1
                    && Wire.puffin(buffer, cursor) == buffer.short(cursor + 6)
            }
            guard valid, n >= 7, n + head <= Wire.frameLimit else { corrupt(); cursor += 1; continue }
            let end = cursor + head + n
            guard end <= buffer.count else { break }
            if Wire.checksum(buffer, cursor + head..<end - 4) == buffer.word(end - 4) {
                results.append(.packet(Array(buffer[cursor..<end])))
            } else {
                corrupt()
            }
            cursor = end
        }
        if cursor == buffer.count { buffer.removeAll(keepingCapacity: true) }
        else if cursor > 0 { buffer.removeFirst(cursor) }
        return results
    }
}
