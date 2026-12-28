import Foundation
import zlib

extension Data {
    func little(_ offset: Int, _ width: Int = 2) throws -> Int {
        guard offset >= 0, width <= 4, offset <= count - width else { throw ImportIssue.malformed }
        var n = 0
        for i in 0..<width { n |= Int(self[startIndex + offset + i]) << (8 * i) }
        return n
    }
}

/// Reads stored/DEFLATE CSV entries only. No archive name is ever used as a filesystem path.
public enum WorkbookZIP {
    public static func xmlFiles(_ data: Data) throws -> [String:Data] {
        guard data.count <= 8 << 20 else { throw ImportIssue.bounds }
        return try WhoopZIP.read(Data(data), workbook: true)
    }
}

enum WhoopZIP {
    static func files(_ data: Data) throws -> [Data] {
        try read(data, workbook: false).sorted { $0.key < $1.key }.map(\.value)
    }

    fileprivate static func read(_ data: Data, workbook: Bool) throws -> [String: Data] {
        guard data.count >= 22 else { throw ImportIssue.malformed }
        var end = data.count - 22
        while end >= max(0, data.count - 65557) {
            if try data.little(end, 4) == 0x06054b50,
               try end + 22 + data.little(end + 20) == data.count { break }
            end -= 1
        }
        guard end >= max(0, data.count - 65557), try data.little(end + 4, 4) == 0 else { throw ImportIssue.malformed }
        let count = try data.little(end + 10)
        var index = try data.little(end + 16, 4)
        guard (1...256).contains(count), try count == data.little(end + 8),
              try index + data.little(end + 12, 4) == end else { throw ImportIssue.bounds }

        var files = [String:Data]()
        var total = 0
        for _ in 0..<count {
            try Task.checkCancellation()
            guard try data.little(index, 4) == 0x02014b50 else { throw ImportIssue.malformed }
            let flags = try data.little(index + 8)
            let method = try data.little(index + 10)
            let checksum = try data.little(index + 16, 4)
            let length = try data.little(index + 20, 4)
            let expanded = try data.little(index + 24, 4)
            let nameLength = try data.little(index + 28)
            let name = index + 46 ..< index + 46 + nameLength
            let local = try data.little(index + 42, 4)
            index = try name.upperBound + data.little(index + 30) + data.little(index + 32)
            guard nameLength <= 2048, index <= end else { throw ImportIssue.bounds }
            let path = String(decoding: data[name], as: UTF8.self)
            if workbook {
                let direct = ["xl/sharedStrings.xml", "xl/workbook.xml", "xl/_rels/workbook.xml.rels"]
                let sheet = path.hasPrefix("xl/worksheets/sheet") && path.hasSuffix(".xml")
                    && path.dropFirst(19).dropLast(4).allSatisfy(\.isNumber)
                guard direct.contains(path) || sheet else { continue }
            } else {
                guard path.lowercased().hasSuffix(".csv"), !path.lowercased().contains("__macosx") else { continue }
            }
            guard expanded > 0 else { continue }
            guard files[path] == nil else { throw ImportIssue.duplicate }
            guard flags & 1 == 0 else { throw ImportIssue.encrypted }
            total += expanded
            guard total <= (workbook ? 16 : 32) << 20, expanded <= 24 << 20, files.count < (workbook ? 128 : 16) else { throw ImportIssue.bounds }
            guard try data.little(local, 4) == 0x04034b50, try data.little(local + 6) == flags,
                  try data.little(local + 8) == method, try data.little(local + 26) == nameLength else {
                throw ImportIssue.malformed
            }
            let offset = try local + 30 + nameLength + data.little(local + 28)
            guard offset + length <= end, data[local+30..<local+30+nameLength] == data[name] else {
                throw ImportIssue.malformed
            }
            let packed = data[offset..<offset+length]
            let contents: Data
            switch method {
            case 0 where length == expanded: contents = Data(packed)
            case 8: contents = try decompress(packed, size: expanded)
            default: throw ImportIssue.unsupported
            }
            let crc = contents.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            guard crc == checksum else { throw ImportIssue.checksum }
            files[path] = contents
        }
        guard index == end, !files.isEmpty else { throw ImportIssue.unsupported }
        return files
    }

    private static func decompress(_ packed: Data, size: Int) throws -> Data {
        var result = Data(count: size)
        var stream = z_stream()
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
        else { throw ImportIssue.malformed }
        defer { inflateEnd(&stream) }
        try packed.withUnsafeBytes { source in
            try result.withUnsafeMutableBytes { destination in
                stream.next_in = UnsafeMutablePointer(mutating: source.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(source.count)
                stream.next_out = destination.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(size)
                guard inflate(&stream, Z_FINISH) == Z_STREAM_END, stream.total_out == size, stream.avail_in == 0
                else { throw ImportIssue.malformed }
            }
        }
        return result
    }
}
