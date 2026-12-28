import Foundation
import NOOPPipeline
import NOOPStorage
import zlib

/// The iOS 2.0.4 exporter writes a self-contained rollback-journal snapshot plus optional
/// settings. Never extract arbitrary paths or carry settings, pairing consent or jobs forward.
enum LegacyBackup {
    private static let database = "noop-backup.sqlite"
    private static let chunk = 128 * 1024

    static func restore(_ file: URL, in session: SourceSession) async throws {
        try await session.check()
        let access = file.startAccessingSecurityScopedResource()
        defer { if access { file.stopAccessingSecurityScopedResource() } }
        let attrs = try file.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
        guard file.isFileURL, attrs.isRegularFile == true, attrs.isSymbolicLink != true,
              let size = attrs.fileSize, (22...1 << 30).contains(size) else { throw ImportIssue.bounds }
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: directory) }
        let snapshot = directory.appending(path: database)
        try extract(file, to: snapshot)
        try await session.check()
        try await session.store.restoreLegacyOnRestart(from: snapshot, for: session.token, validate: RestoreCheck.training)
    }

    /// Two-member ZIP32 subset of the original format. The directory and each declared
    /// output size are bounded before inflation. Only the database goes to disk.
    static func extract(_ file: URL, to snapshot: URL) throws {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        let size = try input.seekToEnd()
        guard (22...1 << 30).contains(size) else { throw ImportIssue.bounds }
        func read(_ offset: Int, _ count: Int) throws -> Data {
            guard offset >= 0, (1...chunk).contains(count), offset + count <= size else { throw ImportIssue.bounds }
            try input.seek(toOffset: UInt64(offset))
            guard let bytes = try input.read(upToCount: count), bytes.count == count else { throw ImportIssue.malformed }
            return bytes
        }
        let end = try read(Int(size) - 22, 22)
        guard try end.little(0,4) == 0x06054b50, try end.little(4,4) == 0, try end.little(20) == 0 else {
            throw ImportIssue.malformed
        }
        let count = try end.little(10), offset = try end.little(16,4), length = try end.little(12,4)
        guard (1...2).contains(count), try end.little(8) == count, offset + length == size - 22 else {
            throw ImportIssue.bounds
        }
        let directory = try read(offset, length)
        var names = Set<String>()
        var cursor = 0
        var regions = [Range<Int>]()
        for _ in 0..<count {
            guard try directory.little(cursor,4) == 0x02014b50 else { throw ImportIssue.malformed }
            let flags = try directory.little(cursor + 8), method = try directory.little(cursor + 10)
            let crc = try directory.little(cursor + 16,4), packed = try directory.little(cursor + 20,4)
            let expanded = try directory.little(cursor + 24,4), n = try directory.little(cursor + 28)
            let local = try directory.little(cursor + 42,4)
            let nameRange = cursor + 46 ..< cursor + 46 + n
            cursor = try nameRange.upperBound + directory.little(cursor + 30) + directory.little(cursor + 32)
            guard cursor <= length, n <= 64, flags & 1 == 0, [0,8].contains(method) else { throw ImportIssue.malformed }
            let name = String(decoding: directory[nameRange], as: UTF8.self)
            guard [database,"settings.json"].contains(name), names.insert(name).inserted else { throw ImportIssue.malformed }
            guard packed > 0, packed <= size, expanded > 0, expanded <= packed * 200,
                  expanded <= (name == database ? 0xFFFF_FFFE : 1 << 20) else { throw ImportIssue.bounds }
            let header = try read(local, 30 + n)
            let start = try local + 30 + n + header.little(28)
            let range = local..<start + packed
            guard try header.little(0,4) == 0x04034b50, try header.little(6) == flags,
                  try header.little(8) == method, try header.little(26) == n, header[30...] == directory[nameRange],
                  range.upperBound <= offset, !regions.contains(where: { range.overlaps($0) }) else { throw ImportIssue.malformed }
            regions.append(range)
            let output: FileHandle?
            if name == database {
                try Data().write(to: snapshot, options: .withoutOverwriting)
                output = try FileHandle(forWritingTo: snapshot)
            } else { output = nil }
            defer { try? output?.close() }
            try input.seek(toOffset: UInt64(start))
            try unpack(input, into: output, deflated: method == 8, packed: packed, expanded: expanded, checksum: crc)
            try output?.synchronize()
        }
        guard cursor == length, names.contains(database) else { throw ImportIssue.malformed }
    }

    private static func unpack(_ input: FileHandle, into output: FileHandle?, deflated: Bool,
                               packed: Int, expanded: Int, checksum: Int) throws {
        var remaining = packed, written = 0
        var crc: uLong = 0
        var buffer = Data(count: chunk)
        var stream = z_stream()
        var finished = false
        if deflated {
            guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK
            else { throw ImportIssue.malformed }
        }
        defer { if deflated { inflateEnd(&stream) } }
        func consume(_ bytes: Data) throws {
            try Task.checkCancellation()
            guard bytes.count <= expanded - written else { throw ImportIssue.bounds }
            crc = bytes.withUnsafeBytes { crc32(crc, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
            if !bytes.isEmpty { try output?.write(contentsOf: bytes) }
            written += bytes.count
        }
        while remaining > 0 {
            guard !finished, let bytes = try input.read(upToCount: min(chunk, remaining)), !bytes.isEmpty else {
                throw ImportIssue.malformed
            }
            remaining -= bytes.count
            if !deflated { try consume(bytes); continue }
            try bytes.withUnsafeBytes { raw in
                stream.next_in = UnsafeMutablePointer(mutating: raw.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(raw.count)
                repeat {
                    let status = buffer.withUnsafeMutableBytes { out in
                        stream.next_out = out.bindMemory(to: Bytef.self).baseAddress
                        stream.avail_out = uInt(out.count)
                        return inflate(&stream, Z_NO_FLUSH)
                    }
                    let used = chunk - Int(stream.avail_out)
                    if used > 0 { try consume(buffer.prefix(used)) }
                    if status == Z_STREAM_END {
                        guard stream.avail_in == 0 else { throw ImportIssue.malformed }
                        finished = true
                        break
                    }
                    guard status == Z_OK else { throw ImportIssue.malformed }
                } while stream.avail_in > 0 || (remaining == 0 && stream.avail_out == 0)
            }
        }
        guard written == expanded, !deflated || finished, crc == checksum else { throw ImportIssue.checksum }
    }
}
