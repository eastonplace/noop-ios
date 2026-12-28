import Testing
import Foundation
@testable import NOOPStorage

struct Sandbox {
    let folder: URL
    var db: URL { folder.appendingPathComponent("NOOP3/noop.sqlite") }
    var legacy: URL { folder.appendingPathComponent("2.0.4 # fixture.sqlite") }
    init() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    func destroy() { try? FileManager.default.removeItem(at: folder) }
    func seed(_ sql: String = "") throws {
        let file = try #require(Bundle.module.url(forResource: "v62", withExtension: "sql", subdirectory: "Schema"))
        let ref = try Database(legacy)
        try ref.exec("PRAGMA journal_mode=WAL")
        try ref.exec(String(contentsOf: file, encoding: .utf8))
        try ref.exec("""
           INSERT INTO todayHealthSnapshotDatabase VALUES('D0F9F080-49CA-4F5C-A317-EACADD082161');
           INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt,peripheralId)
           VALUES('my-whoop','WHOOP','4.0','liveBLE','hr,hrv','active',0,0,'598155EE-7159-42D4-8114-A4252F34A99D');
           """)
        try ref.exec(sql)
        ref.close()
    }
}

@Test func opening() async throws {
    let files = try Sandbox()
    defer { files.destroy() }
    try files.seed()
    let store = try HealthStore(url: files.db, legacyURL: files.legacy)
    let source = try await store.activeSource()
    #expect(source?.id == "my-whoop")
    #expect(source?.peripheralID?.uuidString == "598155EE-7159-42D4-8114-A4252F34A99D")
    await store.close()
}
