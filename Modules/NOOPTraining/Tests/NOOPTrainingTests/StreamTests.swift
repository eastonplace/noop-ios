import Foundation
import Observation
import Testing
import os

@testable import NOOPTraining

@MainActor @Test func burstPulsesUpdateReadoutsWithoutInvalidatingEntryFieldsOrRepeatedWrites() async throws {
    let store = Fixture()
    let model = TrainingModel()
    let writes = OSAllocatedUnfairLock(initialState: 0)
    let edits = OSAllocatedUnfairLock(initialState: 0)
    let updates = OSAllocatedUnfairLock(initialState: 0)
    var publications = 0
    model.configure(
        load: { await store.read($0) },
        save: { key, data in
            if key == TrainingPersistence.activeKey { writes.withLock { $0 += 1 } }
            try await store.put(key, data)
        }, publish: { _ in publications += 1 }, complete: { _ in })
    await model.restore()
    let start = Date(timeIntervalSince1970: Date.now.timeIntervalSince1970.rounded(.down) - 900)
    let move = try #require(Movement.lookup(25))
    let plan = Routine(name: "Press", items: [Prescription(move: move)])
    await model.start(TrainingLaunch(sport: "Strength", gps: false, routine: plan), at: start)
    let id = try #require(model.session?.id)
    publications = 0
    writes.withLock { $0 = 0 }
    withObservationTracking {
        _ = model.session?.currentItem
    } onChange: {
        edits.withLock { $0 += 1 }
    }
    withObservationTracking {
        _ = model.measuredSession?.heart.count
    } onChange: {
        updates.withLock { $0 += 1 }
    }
    let elapsed = ContinuousClock().measure {
        for n in 0..<7200 {
            model.ingest(bpm: 120 + (n % 40), at: start.addingTimeInterval(Double(n) / 8))
        }
    }
    #expect(publications == 900)
    #expect(updates.withLock { $0 } == 1)
    #expect(edits.withLock { $0 } == 0)
    #expect(model.session?.heart.count == 7200)
    #expect(model.session?.heart.peak == 159)
    #expect(model.session?.heart.meter?.readingCount == 900)
    #expect(model.session?.heart.graph.count == 90)
    model.background()
    await model.flush()
    await model.flush()
    let count = writes.withLock { $0 }
    #expect(count == 1)
    print("Training burst: 7200 readings in \(elapsed), \(publications) host updates, \(count) draft write")
    model.send(.pause, sessionID: id)
    #expect(edits.withLock { $0 } == 1)
    await model.flush()
    model.reset()
    store.connect(model)
    await model.restore()
    #expect(model.live?.paused == true)
    #expect(model.session?.heart.count == 7200 && model.session?.heart.graph.count == 90)
    model.reset()
}
