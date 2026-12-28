import Foundation
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOPPipeline

struct LiftTransactionTests {
    private let index = "training.timeline.v1"
    private let initial = Data([1])
    private let next = Data([2])
    private struct Edit {
        let original, updated: TrainingRecord
        let receipt: Data
        let changes: [String: Data?]
        var key: String { "training.workout.\(original.id.uuidString)" }
    }

    private func prepare(_ c: Context, imported: Bool = false) async throws -> Edit {
        var original = TrainingRecord(id: UUID(), title: "Legs", sport: "Strength", start: c.instant,
                                      end: c.instant.addingTimeInterval(300), averageBPM: 98, isLift: true)
        original.sets = [try #require(TrainingSet.imported(exercise: "Bench press", kg: 60, reps: 10,
                               rpe: 8, warmup: false, at: c.instant.addingTimeInterval(60), note: ""))]
        var updated = original
        updated.title = "Day A"
        updated.sets[0].reps = 8
        updated.strain = 6.8
        updated.note = "Close grip"
        let xml = PropertyListEncoder()
        xml.outputFormat = .xml
        let bytes = try xml.encode(original)
        let result = Edit(original: original, updated: updated, receipt: bytes,
                          changes: [index: next, "training.workout.\(original.id.uuidString)": try PropertyListEncoder().encode(updated)])
        if imported {
            try await c.store.save(StoredWorkout(id: original.id, start: original.start, end: original.end, sport: original.sport,
                                                origin: "import.hevy", duration: original.seconds, payload: bytes), for: c.client.token)
        } else {
            try await c.client.record(original)
            try await c.client.set(nil, in: "finished", for: original.id.uuidString)
        }
        try await c.client.set(bytes, in: "training", for: result.key)
        try await c.client.set(initial, in: "training", for: index)
        return result
    }

    @Test func correctionUpdatesBothReceiptsAndTimelineWithoutReplayingDelivery() async throws {
        let c = try await Context()
        let edit = try await prepare(c)
        let before = try await c.store.editRevision(source: c.client.id)
        let changed = try await c.client.correctLift(edit.updated, expectedReceipt: edit.receipt, expectedTimeline: initial,
                                                     changes: edit.changes)
        #expect(changed)
        #expect(try await c.store.editRevision(source: c.client.id) == before + 1)
        #expect(try await c.client.data(in: "training", for: index) == next)
        let workout = try await c.client.loadRecorded(edit.original.id)
        #expect(workout == edit.updated)
        let copy = try await c.client.data(in: "training", for: edit.key)
        #expect(copy == (edit.changes[edit.key] ?? nil))
        #expect(try await c.client.data(in: "finished", for: edit.original.id.uuidString) == nil)
        #expect(try await c.client.data(in: "health.export", for: edit.original.id.uuidString) == nil)
        let rows = try await c.store.workouts(from: edit.original.start, to: edit.original.end, source: c.client.id)
        #expect(rows.count == 1 && rows.first?.notes == edit.updated.note && rows.first?.origin == "lifting")
        await #expect(throws: StorageError.concurrentChange) {
            try await c.client.correctLift(edit.updated, expectedReceipt: edit.receipt, expectedTimeline: initial, changes: edit.changes)
        }
        try await c.finish()
    }

    @Test func mismatchedTimelineOrReceiptAndExternalDeletionCannotBeOverwritten() async throws {
        let c = try await Context()
        let edit = try await prepare(c)
        try await c.client.set(Data([7]), in: "training", for: index)
        await #expect(throws: StorageError.concurrentChange) {
            try await c.client.correctLift(edit.updated, expectedReceipt: edit.receipt, expectedTimeline: initial, changes: edit.changes)
        }
        #expect(try await c.client.loadRecorded(edit.original.id) == edit.original)
        #expect(try await c.client.data(in: "training", for: index) == Data([7]))
        try await c.client.set(initial, in: "training", for: index)
        try await c.client.set(nil, in: "training", for: edit.key)
        await #expect(throws: StorageError.concurrentChange) {
            try await c.client.correctLift(edit.updated, expectedReceipt: edit.receipt, expectedTimeline: initial, changes: edit.changes)
        }
        try await c.client.set(edit.receipt, in: "training", for: edit.key)
        try await c.store.deleteWorkout(id: edit.original.id, for: c.client.token)
        await #expect(throws: StorageError.concurrentChange) {
            try await c.client.correctLift(edit.updated, expectedReceipt: edit.receipt, expectedTimeline: initial, changes: edit.changes)
        }
        #expect(try await c.client.loadRecorded(edit.original.id) == nil)
        #expect(try await c.client.data(in: "training", for: index) == initial)
        try await c.finish()
    }

    @Test func importedRecordsChangedTimingAndStaleSourcesAreProtected() async throws {
        let c = try await Context()
        let edit = try await prepare(c, imported: true)
        await #expect(throws: StorageError.protectedRecord) {
            try await c.client.correctLift(edit.updated, expectedReceipt: edit.receipt, expectedTimeline: initial, changes: edit.changes)
        }
        #expect(try await c.client.loadRecorded(edit.original.id) == edit.original)
        let local = try await prepare(c)
        var shifted = local.updated
        shifted.end.addTimeInterval(30)
        var moved = local.changes
        moved[local.key] = try PropertyListEncoder().encode(shifted)
        await #expect(throws: StorageError.protectedRecord) {
            try await c.client.correctLift(shifted, expectedReceipt: local.receipt, expectedTimeline: initial, changes: moved)
        }
        _ = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4.0"), in: c.store)
        _ = try await SourceSession.activate(c.client.source, in: c.store)
        await #expect(throws: StorageError.staleSource) {
            try await c.client.correctLift(local.updated, expectedReceipt: local.receipt, expectedTimeline: initial, changes: local.changes)
        }
        try await c.finish()
    }
}
