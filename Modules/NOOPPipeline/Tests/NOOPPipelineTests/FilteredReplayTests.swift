import Foundation
import Testing
@testable import NOOPBluetooth
import NOOPStorage
@testable import NOOPPipeline

// Synthetic WHOOP 4 and 5 metadata and HR records. The packet builder is the
// module's ordinary framing utility. No connection, real data or live ACK.
private struct FilteredBlock {
    let device: UUID
    let start = 1_800_000_000
    let frames: [Data]
    let family: StrapFamily

    init(_ device: UUID, offsets: [Int] = [0], cursor: UInt8 = 41, family: StrapFamily = .whoop5) {
        self.device = device
        self.family = family
        func frame(_ body: [UInt8]) -> Data { Data(Wire.encode(family, body)) }
        var bytes = [frame([49, 0, 1] + [UInt8](repeating: 0, count: 18))]
        for offset in offsets {
            let timestamp = UInt32(start + offset)
            var record = [UInt8](repeating: 0, count: family == .whoop4 ? 19 : 16)
            record[0] = 47
            record[1] = family == .whoop4 ? 5 : 18
            for index in 0..<4 { record[7 + index] = UInt8(truncatingIfNeeded: timestamp >> (index * 8)) }
            record[family == .whoop4 ? 17 : 14] = UInt8(70 + offset)
            bytes.append(frame(record))
        }
        var end = [UInt8](repeating: 0, count: 21)
        end[0] = 49; end[2] = 2; end[13] = cursor
        bytes.append(frame(end))
        frames = bytes
    }

    func decode(through second: Int) throws -> StrapBatch {
        try StrapReplay.decode(frames, family: family, deviceID: device,
                               observedAt: Date(timeIntervalSince1970: Double(start + second - 300)))
    }
}

struct FilteredReplayTests {
    @Test func emptyBlockAcceptsNewlyValidTimeAfterRestart() async throws {
        let context = try await Context()
        let fixture = FilteredBlock(context.device)
        let early = try fixture.decode(through: -1)
        let later = try fixture.decode(through: 1)
        #expect(early.samples.isEmpty && later.samples.count == 1)
        let saved = try await context.client.commit(early)
        await context.store.close()
        let reopened = try await StoreLocation.open(under: context.root)
        let owner = try #require(try await SourceSession.current(in: reopened))
        let accepted = try await owner.commit(later)
        #expect(accepted.sequence > saved.sequence)
        #expect(!accepted.replayed)
        #expect(try await reopened.latestSamples(.heartRate, source: owner.id).map(\.value) == [70])
        await reopened.close()
        try await context.finish()
    }
}

private extension StrapBatch {
    func projecting(_ rows: [StrapSample]) -> Self {
        Self(deviceID: deviceID, family: family, samples: rows, frames: frames, historical: historical,
             endToken: endToken, endTimestamp: endTimestamp)
    }
}

extension FilteredReplayTests {
    @Test func overlappingRangesAddOnlyMissingRowsAndKeepNewerCursor() async throws {
        let c = try await Context()
        let block = try FilteredBlock(c.device, offsets: [2, 0, 1, 4, 3]).decode(through: 5)
        func window(_ values: ClosedRange<Int>) -> StrapBatch {
            block.projecting(block.samples.filter { values.contains($0.bpm ?? 0) })
        }
        let original = try await c.client.commit(window(71...72))
        let wire = try await c.store.rawBatch(id: original.id, source: c.client.id)
        let newer = try FilteredBlock(c.device, offsets: [9], cursor: 44).decode(through: 10)
        let advanced = try await c.client.commit(newer)
        let added = try await c.client.commit(window(70...73))
        #expect(added.sequence > advanced.sequence && added.cursor == nil && !added.replayed)
        // A scanner which started before expansion cannot clear the new analysis debt.
        try await c.store.markAnalyzed([original, advanced], for: c.client.token)
        let pending = try await c.store.pendingReceipts(source: c.client.id)
        #expect(pending.map(\.sequence) == [added.sequence])
        let more = try await c.client.commit(block)
        #expect(more.sequence > added.sequence && !more.replayed)
        #expect(more.timeBounds?.lowerBound == block.samples[3].date)
        for narrow in [window(73...73), window(71...72), window(70...73), block, block.projecting([])] {
            #expect(try await c.client.commit(narrow).replayed)
        }
        #expect(try await c.store.latestSamples(.heartRate, source: c.client.id, limit: 10).map(\.value)
                == [70, 71, 72, 73, 74, 79])
        try await c.store.markAnalyzed([added, more], for: c.client.token)
        #expect(try await c.store.pruneLiveReceipts(before: .distantFuture, for: c.client.token) == 0)
        #expect(try await c.client.commit(block).replayed)
        #expect(try await c.store.pendingReceipts(source: c.client.id).isEmpty)
        #expect(try await c.store.rawBatch(id: original.id, source: c.client.id) == wire)
        #expect(try await c.store.latestCursor(source: c.client.id) == newer.endToken)
        try await c.finish()
    }

    @Test func fourReplaysAcrossTheTimeCutoffWithoutDuplicatingExistingReadings() async throws {
        let c = try await Context()
        let owner = try await SourceSession.activate(.init(id: "four", model: "WHOOP 4", peripheralID: UUID()), in: c.store)
        let device = try #require(owner.source.peripheralID)
        let fixture = FilteredBlock(device, offsets: [0, 1, 2], family: .whoop4)
        for second in 0...2 {
            let block = try fixture.decode(through: second)
            let receipt = try await owner.commit(block)
            #expect(!receipt.replayed)
            #expect(receipt.timeBounds?.lowerBound == block.samples.last?.date)
            #expect(try await owner.commit(block).replayed)
        }
        let stored = try await c.store.latestSamples(.heartRate, source: owner.id, limit: 10)
        #expect(stored.map(\.value) == [70, 71, 72])
        try await c.finish()
    }

    @Test func concurrentRecoveryHasOneDurableWinner() async throws {
        let c = try await Context()
        let fixture = FilteredBlock(c.device, offsets: [0, 1, 2])
        let full = try fixture.decode(through: 3)
        _ = try await c.client.commit(try fixture.decode(through: -1))
        let session = c.client
        let results = try await withThrowingTaskGroup(of: CommitReceipt.self) { group in
            for _ in 0..<8 { group.addTask { try await session.commit(full) } }
            var receipts: [CommitReceipt] = []
            for try await value in group { receipts.append(value) }
            return receipts
        }
        #expect(results.count == 8)
        #expect(results.filter { !$0.replayed }.count == 1)
        #expect(Set(results.map(\.sequence)).count == 1)
        #expect(try await c.store.pendingReceipts(source: session.id).count == 2)
        try await c.finish()
    }

    @Test func rejectsChangedValuesHolesAndPriorProjectionCorruption() async throws {
        let c = try await Context()
        let block = try FilteredBlock(c.device, offsets: [0, 1, 2]).decode(through: 3)
        var altered = block.samples
        altered[1].bpm = 199
        let forged = block.projecting(altered)
        _ = try await c.client.commit(block.projecting([]))
        for invalid in [forged, block.projecting([block.samples[0], block.samples[2]]),
                        block.projecting(block.samples.reversed())] {
            await #expect(throws: StorageError.conflictingReceipt) { try await c.client.commit(invalid) }
        }
        #expect(try await c.store.latestSamples(.heartRate, source: c.client.id).isEmpty)

        // Simulate an inconsistent earlier decoder under a separate wire identity.
        let other = try FilteredBlock(c.device, offsets: [0, 1, 2], cursor: 43).decode(through: 3)
        _ = try await c.client.commit(other.projecting(altered))
        await #expect(throws: StorageError.conflictingReceipt) { try await c.client.commit(other) }
        await #expect(throws: StorageError.conflictingReceipt) { try await c.client.commit(other.projecting([])) }
        #expect(try await c.store.pendingReceipts(source: c.client.id).count == 2)
        try await c.finish()
    }
}
