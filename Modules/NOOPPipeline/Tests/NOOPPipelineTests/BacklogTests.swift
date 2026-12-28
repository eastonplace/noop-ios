import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct BacklogTests {
    @Test func offlineReturnSpanningCutoverAndSixDaysOfSamples() async throws {
        let context = try await Context()
        let day = context.clock.start(of: context.instant)
        let prior = context.clock.shifted(day, by: -6)
        let old = DaySummary(day: context.clock.key(prior), model: "2.0.4", recovery: 89, strain: 36, sleepScore: 75)
        try await context.store.save(old, for: context.client.token, sealed: true)
        var samples = [SensorSample]()
        for count in -6...0 {
            let stamp = context.clock.shifted(day, by: count).addingTimeInterval(300)
            samples.append(.init(.heartRate, at: stamp, value: Double(76 + count), transport: "historical"))
        }
        try await context.put(samples)
        let first = context.clock.key(context.clock.shifted(day, by: -5))
        let options = DailyOptions(profile: context.model, clock: context.clock, modelStart: first)
        let service = ScoringService()
        let now = day.addingTimeInterval(3600)
        #expect(try await service.refresh(context.client, options: options, reason: .foreground, now: now))
        let page = try await context.client.page(day, clock: context.clock)
        #expect(page.days.map(\.day) == (-6...0).map { context.clock.key(context.clock.shifted(day, by: $0)) })
        #expect(page.days.first?.recovery == 89)
        #expect(page.days.dropFirst().allSatisfy { $0.model == MetricsEngine.modelID })
        #expect(try await context.store.pendingReceipts(source: context.client.id).isEmpty)
        try await context.finish()
    }

    @Test func earlyTimestampIsNotAcknowledgedUntilObserved() async throws {
        let context = try await Context()
        let tomorrow = context.clock.shifted(context.instant, by: 1)
        try await context.put([.init(.heartRate, at: tomorrow, value: 81, transport: "historical")])
        let options = DailyOptions(profile: context.model, clock: context.clock, modelStart: context.clock.key(context.instant))
        let service = ScoringService()
        _ = try await service.refresh(context.client, options: options, reason: .manual, now: context.instant)
        #expect(try await context.store.pendingReceipts(source: context.client.id).count == 1)
        _ = try await service.refresh(context.client, options: options, reason: .manual, now: tomorrow.addingTimeInterval(1))
        #expect(try await context.store.pendingReceipts(source: context.client.id).isEmpty)
        #expect(try await context.client.page(tomorrow, clock: context.clock).summary != nil)
        try await context.finish()
    }

    @Test func resumeAfterPublishInterruptionWithMorePacketsAndChangedSource() async throws {
        let context = try await Context()
        let day = context.clock.start(of: context.instant)
        let first = context.clock.shifted(day, by: -4)
        let keys = (0...4).map { context.clock.key(context.clock.shifted(first, by: $0)) }
        let now = day.addingTimeInterval(3600)
        let values = (0...4).map { n in
            SensorSample(.heartRate, at: context.clock.shifted(first, by: n).addingTimeInterval(500), value: 81, transport: "historical")
        }
        try await context.put(values)
        let zone = context.clock.calendar.timeZone.identifier
        let part = try await context.store.analysisBatch(for: context.client.token, until: now, zone: zone)
        let base = DaySummary(day: keys[0], model: MetricsEngine.modelID, recovery: 85, strain: 18, sleepScore: 93)
        try await context.store.publish([base], receipts: [], for: context.client.token, expecting: part.revision,
                                        batch: part, remaining: Array(keys.dropFirst()))
        #expect(try await context.store.pendingReceipts(source: context.client.id).count == 1)
        await context.store.close()
        let store = try await StoreLocation.open(under: context.root)
        let client = try #require(try await SourceSession.current(in: store))
        let next = try await store.analysisBatch(for: client.token, until: now, zone: zone)
        #expect(next.resume == Array(keys.dropFirst()))
        let received = try await store.ingest(SensorBatch(id: "after-reopen", samples: [
            .init(.heartRate, at: day.addingTimeInterval(750), value: 72, transport: "historical")
        ]), for: client.token)
        let late = try await store.ingest(SensorBatch(id: "future", samples: [
            .init(.heartRate, at: day.addingTimeInterval(7200), value: 84, transport: "historical")
        ]), for: client.token)
        let settings = DailyOptions(profile: context.model, clock: context.clock, modelStart: keys[0])
        let scorer = ScoringService(pageSize: 2)
        #expect(try await scorer.refresh(client, options: settings, reason: .foreground, now: now))
        let result = try await client.page(day, clock: context.clock)
        #expect(result.days.map(\.day) == keys)
        #expect(result.days.first?.recovery == 85)
        let pending = try await store.pendingReceipts(source: client.id)
        #expect(pending.map(\.sequence) == [late.sequence])
        #expect(!pending.map(\.sequence).contains(received.sequence))
        _ = try await SourceSession.activate(.init(id: "another", model: "WHOOP"), in: store)
        await #expect(throws: StorageError.staleSource) {
            _ = try await scorer.refresh(client, options: settings, reason: .manual, now: now)
        }
        await store.close()
        try await context.finish()
    }

    @Test func pastSleepChangeIsDurableAndDeletionCannotBeResurrected() async throws {
        let context = try await Context()
        let day = context.clock.start(of: context.instant)
        let selected = context.clock.shifted(day, by: -6)
        let now = day.addingTimeInterval(3600)
        let settings = DailyOptions(profile: context.model, clock: context.clock, modelStart: context.clock.key(selected))
        let end = selected.addingTimeInterval(7 * 3600)
        let start = end.addingTimeInterval(-7 * 3600)
        let window = SleepWindow(start: start, end: end, corrected: true,
                           stages: [.init(start: start, end: end, stage: .asleep)], asleepMinutes: 420)
        let whole = try window.stored()
        try await context.client.saveSleep(whole, replacing: nil, clock: context.clock)
        let service = ScoringService()
        #expect(try await service.refresh(context.client, options: settings, reason: .foreground, now: now))
        let before = try await context.client.page(selected, clock: context.clock)
        #expect(before.mainNight?.asleepMinutes == 420)
        #expect(before.summary?.totalSleepMin == 420)
        var shorter = whole
        shorter.adjustedStart = start.addingTimeInterval(30 * 60)
        try await context.client.saveSleep(shorter, replacing: whole, clock: context.clock)
        #expect(try await service.refresh(context.client, options: settings, reason: .correction, now: now))
        #expect(try await context.client.page(selected, clock: context.clock).summary?.totalSleepMin == 390)
        try await context.store.deleteSleep(start: start, for: context.client.token, dismissDay: before.key, wake: end)
        let removed = try await context.client.page(selected, clock: context.clock)
        #expect(removed.mainNight == nil)
        #expect(removed.sleepDismissed)
        #expect(try await service.refresh(context.client, options: settings, reason: .correction, now: now))
        let after = try await context.client.page(selected, clock: context.clock)
        #expect(after.summary?.totalSleepMin == nil)
        #expect(after.report?.sleep == nil)
        try await context.client.saveSleep(whole, replacing: nil, clock: context.clock)
        #expect(try await !context.client.page(selected, clock: context.clock).sleepDismissed)
        try await context.finish()
    }

    @Test func revisionRaceAndCancelledReaderLeaveWorkResumable() async throws {
        let context = try await Context()
        let day = context.clock.start(of: context.instant)
        let now = day.addingTimeInterval(5000)
        try await context.put([.init(.heartRate, at: day.addingTimeInterval(42), value: 72, transport: "historical")])
        let first = try await context.store.analysisBatch(for: context.client.token, until: now, zone: "GMT")
        let changed = StoredSleep(start: day, end: day.addingTimeInterval(3600), userEdited: true, origin: "nap")
        try await context.store.save(changed, for: context.client.token)
        await #expect(throws: StorageError.concurrentChange) {
            try await context.store.publish([], receipts: [], for: context.client.token, expecting: first.revision, batch: first)
        }
        #expect(try await context.store.pendingReceipts(source: context.client.id).count == 1)
        let settings = DailyOptions(profile: context.model, clock: context.clock, modelStart: context.clock.key(day))
        let service = ScoringService()
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await service.refresh(context.client, options: settings, reason: .foreground, now: now)
        }
        await #expect(throws: CancellationError.self) { _ = try await cancelled.value }
        #expect(try await context.store.pendingReceipts(source: context.client.id).count == 1)
        async let one = service.refresh(context.client, options: settings, reason: .foreground, now: now)
        async let two = service.refresh(context.client, options: settings, reason: .correction, now: now)
        async let three = service.refresh(context.client, options: settings, reason: .background, now: now)
        let results = try await [one, two, three]
        #expect(results[1])
        #expect(try await context.store.pendingReceipts(source: context.client.id).isEmpty)
        try await context.finish()
    }
}
