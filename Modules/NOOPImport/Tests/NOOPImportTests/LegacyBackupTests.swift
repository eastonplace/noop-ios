import Foundation
import Testing
import zlib
@testable import NOOPImport

private func zip(_ files: [(String,Data)], deflate: Bool) throws -> Data {
    var file = Data(), entries = Data()
    func bytes(_ value: Int, _ size: Int = 2) -> Data {
        Data((0..<size).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) })
    }
    for (name, original) in files {
        let path = Data(name.utf8)
        let crc = original.withUnsafeBytes { crc32(0, $0.bindMemory(to: Bytef.self).baseAddress, uInt($0.count)) }
        var body = original
        if deflate {
            var total = compressBound(uLong(original.count))
            var stream = Data(count: Int(total))
            let code = original.withUnsafeBytes { input in
                stream.withUnsafeMutableBytes { out in
                    compress(out.bindMemory(to: Bytef.self).baseAddress, &total,
                             input.bindMemory(to: Bytef.self).baseAddress, uLong(input.count))
                }
            }
            try #require(code == Z_OK)
            body = Data(stream[2..<Int(total) - 4])
        }
        var fields = bytes(20) + bytes(0) + bytes(deflate ? 8 : 0) + bytes(0,4)
        fields += bytes(Int(crc),4) + bytes(body.count,4) + bytes(original.count,4)
        fields += bytes(path.count) + bytes(0)
        entries += bytes(0x02014b50,4) + bytes(20) + fields + Data(repeating: 0, count: 10)
        entries += bytes(file.count,4) + path
        file += bytes(0x04034b50,4) + fields + path + body
    }
    let offset = file.count
    file += entries + bytes(0x06054b50,4) + bytes(0,4)
    file += bytes(files.count) + bytes(files.count) + bytes(entries.count,4) + bytes(offset,4) + bytes(0)
    return file
}

@Test(arguments: [false,true])
func backup204ReadsOnlyTheDatabaseAcrossChunksAndRejectsAnyCRCChange(deflate: Bool) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let data = Data((0..<270_000).map { UInt8(truncatingIfNeeded: $0 &* ($0 >> 7)) })
    let file = folder.appending(path: "test.noopbak")
    let db = folder.appending(path: "copy.sqlite")
    var bytes = try zip([("noop-backup.sqlite",data),("settings.json",Data("{}".utf8))], deflate: deflate)
    try bytes.write(to: file)
    try LegacyBackup.extract(file, to: db)
    #expect(try Data(contentsOf: db) == data)
    #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "settings.json").path))
    #expect(throws: (any Error).self) { try LegacyBackup.extract(file, to: db) }
    let central = try #require(bytes.range(of: Data([80,75,1,2]))).lowerBound
    bytes[central + 16] ^= 1
    try bytes.write(to: file)
    #expect(throws: ImportIssue.checksum) {
        try LegacyBackup.extract(file, to: folder.appending(path: "damaged.sqlite"))
    }
    #expect(try Data(contentsOf: db) == data)
}

@Test func backup204RejectsUnrecognizedNamesDuplicateRowsAndExpansion() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "input.noopbak")
    let sample = Data("synthetic".utf8)
    let dbName = "noop-backup.sqlite"
    for input in [[("../" + dbName,sample)], [(dbName,sample),(dbName,sample)],
                  [("settings.json",sample)], [(dbName,Data(repeating: 0, count: 1 << 20))]] {
        try zip(input, deflate: true).write(to: file)
        #expect(throws: ImportIssue.self) {
            try LegacyBackup.extract(file, to: folder.appending(path: UUID().uuidString))
        }
    }
}
