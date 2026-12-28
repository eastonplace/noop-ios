#if os(macOS)
import Foundation
import NOOPStorage
import Testing
@testable import NOOPTraining

@MainActor @Test(arguments: [false, true])
func interruptedRouteCleanupRecoversOneWorkoutOrDiscardsAllPoints(save: Bool) async throws {
    let context = try await Context()
    let source = context.client
    let model = TrainingModel()
    func open(interrupt: Bool) async {
        model.configure(
            load: { try await source.data(in: "training", for: $0) },
            save: { try await source.set($1, in: "training", for: $0) },
            saveDraft: { draft, blocks, removed in
                if interrupt, removed != nil { throw StorageError.closed }
                try await source.store.commitTrainingDraft(draft, blocks: blocks, removingRoute: removed, for: source.token)
            },
            publish: { _ in }, complete: { try await source.record($0) })
        await model.restore()
    }
    await open(interrupt: true)
    let start = Date().addingTimeInterval(-600)
    await model.start(TrainingLaunch(gps: true), at: start)
    let id = try #require(model.session?.id)
    for i in 0..<520 {
        let date = start.addingTimeInterval(Double(i))
        model.ingest(point: TrainingPoint(date: date, latitude: 0, longitude: Double(i) * 0.00002,
                                          altitude: nil, accuracy: 4, verticalAccuracy: -1), now: date)
    }
    model.apply(.pause, id: id, at: start.addingTimeInterval(530))
    await model.flush()
    #expect(model.session?.track.blocks == 2)
    if save { await model.finish(title: "Run", note: "", effort: nil) }
    else { await model.discard() }
    #expect(model.errorMessage != nil && model.session?.id == id)
    model.reset()
    await open(interrupt: false)
    if !save {
        #expect(model.session?.id == id && model.session?.paused == true)
        await model.discard()
    }
    #expect(model.session == nil && model.isReady)
    let keys = try await source.store.blobIDs(namespace: "training", source: source.id)
    #expect(!keys.contains { $0.hasPrefix("training.route.") })
    let records = try await source.store.workouts(from: start, to: Date(), source: source.id)
    #expect(records.map(\.id) == (save ? [id] : []))
    let stored = try await source.loadRecorded(id)
    if save { #expect(stored?.route.count == 520) }
    else { #expect(stored == nil) }
    try await context.finish()
}
#endif
