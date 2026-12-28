import Foundation
import Testing
@_spi(History) @testable import NOOPStorage

private struct RecoveryFixture {
    let device = UUID()
    let cursor = Data(0..<8)
    let wire = Data([7, 3, 8])
    let box: Sandbox
    let store: HealthStore
    let token: SourceToken
    let row = SensorSample(.heartRate, at: Date(timeIntervalSince1970: 1_800_000_000), value: 80, transport: "historical")
    var batchID: String { "history.\(device.uuidString).fixture" }

    init() async throws {
        box = try Sandbox()
        store = try HealthStore(url: box.db)
        token = try await store.activate(.init(id: "a", model: "WHOOP 5", peripheralID: device))
        try await store.ingest(packet([]), for: token)
    }

    func packet(_ rows: [SensorSample], raw: Data? = nil, end: Data? = nil) -> SensorBatch {
        SensorBatch(id: batchID, samples: rows, raw: raw ?? wire, cursor: end ?? cursor)
    }
}

struct ReceiptProjectionTests {
    @Test func cannotSubstituteWireTokenProjectionOrOwner() async throws {
        let f = try await RecoveryFixture()
        defer { f.box.destroy() }
        let store = f.store
        let packet = f.packet([f.row])
        let anchor = try await store.historyAnchor(packet, device: f.device, for: f.token)
        await #expect(throws: StorageError.conflictingReceipt) { try await store.ingest(packet, for: f.token) }
        for invalid in [f.packet([f.row], raw: Data([7, 3, 9])), f.packet([f.row], end: Data(1...8))] {
            await #expect(throws: StorageError.conflictingReceipt) {
                try await store.historyAnchor(invalid, device: f.device, for: f.token)
            }
            await #expect(throws: StorageError.conflictingReceipt) {
                try await store.extendHistory(invalid, anchor: anchor, decoded: [f.row])
            }
        }
        let different = SensorSample(.heartRate, at: f.row.timestamp, value: 79, transport: "historical")
        await #expect(throws: StorageError.conflictingReceipt) {
            try await store.extendHistory(packet, anchor: anchor, decoded: [different])
        }
        await #expect(throws: StorageError.staleSource) {
            try await store.historyAnchor(packet, device: UUID(), for: f.token)
        }
        _ = try await store.activate(.init(id: "b", model: "WHOOP 4", peripheralID: UUID()))
        _ = try await store.activate(.init(id: "a", model: "WHOOP 5", peripheralID: f.device))
        await #expect(throws: StorageError.staleSource) {
            try await store.extendHistory(packet, anchor: anchor, decoded: [f.row])
        }
        #expect(try await store.latestSamples(.heartRate, source: "a").isEmpty)
        #expect(try await store.pendingReceipts(source: "a").count == 1)
        await store.close()
    }

    @Test func replacementReceiptDoesNotInheritOldSequenceApproval() async throws {
        let f = try await RecoveryFixture()
        defer { f.box.destroy() }
        let packet = f.packet([f.row])
        let anchor = try await f.store.historyAnchor(packet, device: f.device, for: f.token)
        let editor = try Database(f.box.db)
        try editor.exec("UPDATE receipt SET seq=seq+1")
        editor.close()
        await #expect(throws: StorageError.conflictingReceipt) {
            try await f.store.extendHistory(packet, anchor: anchor, decoded: [f.row])
        }
        #expect(try await f.store.latestSamples(.heartRate, source: "a").isEmpty)
        await f.store.close()
    }

    @Test func inconsistentSupplementCannotAuthorizeAnotherProjection() async throws {
        let f = try await RecoveryFixture()
        defer { f.box.destroy() }
        let packet = f.packet([f.row])
        let anchor = try await f.store.historyAnchor(packet, device: f.device, for: f.token)
        let extra = try await f.store.extendHistory(packet, anchor: anchor, decoded: [f.row])
        let editor = try Database(f.box.db)
        try editor.run("UPDATE receipt SET digest=? WHERE seq=?", [.blob(Data([1])), .integer(extra.sequence)])
        editor.close()
        let more = [f.row, SensorSample(.heartRate, at: f.row.timestamp.addingTimeInterval(1),
                                        value: 81, transport: "historical")]
        await #expect(throws: StorageError.conflictingReceipt) {
            try await f.store.extendHistory(f.packet(more), anchor: anchor, decoded: more)
        }
        #expect(try await f.store.latestSamples(.heartRate, source: "a").first?.value == 80)
        #expect(try await f.store.pendingReceipts(source: "a").count == 2)
        await f.store.close()
    }

    @Test func lateFailureRollsBackSamplesAndAnalysisDebt() async throws {
        let f = try await RecoveryFixture()
        defer { f.box.destroy() }
        let rows = [f.row, SensorSample(.rr, at: f.row.timestamp, value: 806, ordinal: -1, transport: "historical")]
        let packet = f.packet(rows)
        let anchor = try await f.store.historyAnchor(packet, device: f.device, for: f.token)
        await #expect(throws: StorageError.invalid("sample")) {
            try await f.store.extendHistory(packet, anchor: anchor, decoded: rows)
        }
        #expect(try await f.store.latestSamples(.heartRate, source: "a").isEmpty)
        #expect(try await f.store.pendingBounds(source: "a") == nil)
        #expect(try await f.store.latestCursor(source: "a") == f.cursor)
        await f.store.close()
    }
}
