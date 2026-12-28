import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

private struct ReviewFixture: Sendable {
    let context: Context
    var session: SourceSession { context.client }
    var clock: DayClock { context.clock }
    var day: Date { clock.start(of: context.instant) }
    func minute(_ offset: Int) -> Date { day.addingTimeInterval(Double(offset * 60)) }

    func preview(_ owner: SourceSession? = nil, until: Int = 1440) async throws -> [SleepSuggestion] {
        try await (owner ?? session).sleepSuggestions(on: day, clock: clock, optedIn: true, now: minute(until))
    }

    func signals(naps: Bool = false, transport: String = "historical", suspect: Bool = false) -> [SensorSample] {
        let span = naps ? 660..<1020 : -120..<500
        var result = [SensorSample]()
        for i in span {
            let quiet = naps ? (780..<815).contains(i) || (910..<945).contains(i) : (-60..<420).contains(i)
            for second in stride(from: 0, to: 60, by: naps ? 10 : 30) {
                let date = minute(i).addingTimeInterval(Double(second))
                result.append(.init(.heartRate, at: date, value: quiet ? 55 : 82,
                                    transport: transport, suspect: suspect))
                if naps {
                    result.append(.init(.motion, at: date, value: quiet ? 0.01 : 0.2, transport: transport))
                }
            }
        }
        return result
    }
}

private func fixture(_ block: (ReviewFixture) async throws -> Void) async throws {
    let context = try await Context()
    do {
        try await block(ReviewFixture(context: context))
    } catch {
        try? await context.finish()
        throw error
    }
    try await context.finish()
}

struct SleepReviewInputTests {
    @Test func optOutDoesNotEvenCheckAClosedStore() async throws {
        let context = try await Context()
        try await context.finish()
        let items = try await context.client.sleepSuggestions(on: context.instant, clock: context.clock,
                                                             optedIn: false, now: context.instant)
        #expect(items.isEmpty)
    }

    @Test func requiresWHOOPTransportAndExcludesSuspectAndUnverifiedHistory() async throws {
        try await fixture { f in
            for tag in ["healthKit", "other_historical", "legacy", "whoop4_historical"] {
                try await f.context.put(f.signals(transport: tag))
            }
            try await f.context.put(f.signals(transport: "standard", suspect: true))
            #expect(try await f.preview().isEmpty)
            try await f.context.put(f.signals(transport: "whoop5_historical"))
            try await f.context.put([.init(.motion, at: f.minute(130), value: 0.9, transport: "healthKit")])
            let item = try #require(try await f.preview().first)
            #expect(item.kind == .overnight)
            #expect(item.start == f.minute(-60))
            #expect(item.end == f.minute(420))
            #expect(try await f.preview(until: 424).isEmpty)
            #expect(try await f.context.store.sleep(from: f.minute(-120), to: f.minute(500), source: f.session.id).isEmpty)
            #expect(try await f.context.store.days(from: f.clock.key(f.day), through: f.clock.key(f.day),
                                                   source: f.session.id).isEmpty)
        }
    }

    @Test func unpairedAndUnverifiedOwnersStayEmpty() async throws {
        try await fixture { f in
            let source = Source(id: "history", model: "WHOOP 5", peripheralID: UUID(), kind: "historyBLE")
            let owner = try await SourceSession.activate(source, in: f.context.store)
            try await owner.store.ingest(.init(id: "history", samples: f.signals()), for: owner.token)
            #expect(try await f.preview(owner).isEmpty)
            let unpaired = try await SourceSession.activate(Source(id: "bare", model: "WHOOP 5"), in: owner.store)
            try await owner.store.ingest(.init(id: "live", samples: f.signals()), for: unpaired.token)
            #expect(try await f.preview(unpaired).isEmpty)
        }
    }

    @Test func existingNightWholeDayDismissalAndStraddlingWorkoutSuppressReview() async throws {
        try await fixture { f in
            try await f.context.put(f.signals(transport: "realtime"))
            let day = f.clock.key(f.day)
            try await f.session.set(Data([1]), in: "sleep.dismissed", for: day)
            #expect(try await f.preview().isEmpty)
            try await f.session.set(nil, in: "sleep.dismissed", for: day)
            #expect(try await f.preview().count == 1)
            let workout = StoredWorkout(id: UUID(), start: f.minute(-65), end: f.minute(2),
                                        sport: "Run", origin: "manual")
            try await f.context.store.save(workout, for: f.session.token)
            #expect(try await f.preview().isEmpty)
            try await f.context.store.deleteWorkout(id: workout.id, for: f.session.token)
            let saved = StoredSleep(start: f.minute(-57), end: f.minute(435), origin: "noop3")
            try await f.context.store.save(saved, for: f.session.token)
            #expect(try await f.preview().isEmpty)
        }
    }

    @Test func napDismissalHonorsEditsAndSurvivesSourceRoundTrip() async throws {
        try await fixture { f in
            let signals = f.signals(naps: true)
            try await f.context.put(signals)
            let found = try await f.preview()
            try #require(found.count == 2)
            let a = found[0], b = found[1]
            #expect(a.kind == .nap && b.kind == .nap)
            try await f.session.dismissSleepSuggestion(a, clock: f.clock)
            try await f.session.dismissSleepSuggestion(a, clock: f.clock)
            #expect(try await f.preview() == [b])
            #expect(try await f.session.data(in: "sleep.dismissed", for: f.clock.key(f.day)) == nil)
            let next = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4", peripheralID: UUID()),
                                                        in: f.context.store)
            try await next.store.ingest(.init(id: "same", samples: signals), for: next.token)
            #expect(try await f.preview(next).count == 2)
            let back = try await SourceSession.activate(f.session.source, in: f.context.store)
            await #expect(throws: StorageError.staleSource) { try await f.session.dismissSleepSuggestion(b, clock: f.clock) }
            await #expect(throws: StorageError.staleSource) { try await f.preview() }
            #expect(try await f.preview(back) == [b])
            var saved = StoredSleep(start: f.minute(890), end: f.minute(960), userEdited: true, origin: "nap")
            saved.adjustedStart = f.minute(915)
            try await back.store.save(saved, for: back.token)
            #expect(try await f.preview(back).isEmpty)
        }
    }

    @Test func concurrentDismissalsSurviveLateSensorCorrections() async throws {
        try await fixture { f in
            try await f.context.put(f.signals(naps: true))
            let items = try await f.preview()
            try #require(items.count == 2)
            async let first: Void = f.session.dismissSleepSuggestion(items[0], clock: f.clock)
            async let second: Void = f.session.dismissSleepSuggestion(items[1], clock: f.clock)
            _ = try await (first, second)
            #expect(try await f.preview().isEmpty)
            var late = [SensorSample]()
            for t in stride(from: 0, to: 120, by: 10) {
                let date = f.minute(780).addingTimeInterval(Double(t))
                late.append(.init(.heartRate, at: date, value: 82, transport: "historical"))
                late.append(.init(.motion, at: date, value: 0.2, transport: "historical"))
            }
            try await f.context.put(late)
            #expect(try await f.preview().isEmpty)
            try await f.session.set(nil, in: "sleep.dismissed", for: "preview-\(f.clock.key(f.day))")
            let changed = try await f.preview()
            #expect(changed.count == 2)
            #expect(changed.first?.start == f.minute(782))
        }
    }

    @Test func offWristEventBreaksTheOvernightRunUntilWearResumes() async throws {
        try await fixture { f in
            try await f.context.put(f.signals(transport: "standard"))
            try await f.context.put([
                .init(.worn, at: f.minute(118).addingTimeInterval(8), value: 0, transport: "event"),
                .init(.worn, at: f.minute(126), value: 1, transport: "event")
            ])
            #expect(try await f.preview().isEmpty)
        }
    }
}
