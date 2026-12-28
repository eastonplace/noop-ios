import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

private extension Context {
    var options: DailyOptions { .init(profile: model, clock: clock, modelStart: key(0)) }
    func day(_ n: Int) -> Date { clock.shifted(clock.start(of: instant), by: n) }
    func key(_ n: Int) -> String { clock.key(day(n)) }
    func pulse(_ n: Int, count: Int = 21, gap: Int = 30, start: Int = 0) async throws {
        let base = day(n).addingTimeInterval(Double(start))
        try await put((0..<count).map { i in
            SensorSample(.heartRate, at: base.addingTimeInterval(Double(i * gap)), value: 160, transport: "historical")
        })
    }
    func review(_ days: Int = 1) async throws -> HistoryReview {
        try await client.reviewHistory(endingOn: day(-1), days: days, options: options, now: instant)
    }
    func save(_ review: HistoryReview) async throws -> Int {
        try await client.saveHistory(review, options: options, now: instant)
    }
    func rows() async throws -> [DaySummary] {
        try await store.days(from: key(-10), through: key(0), source: client.id)
    }
}

struct HistoryReviewTests {
    @Test func confirmedGapsOnlyVisibleWithoutChangingLiveScoring() async throws {
        let c = try await Context()
        for n in [-7,-6,-5,-4,-1] { try await c.pulse(n) }
        try await c.pulse(-2, count: 20)
        for (offset, model) in [(-7, "2.0.4"), (-6, MetricsEngine.modelID), (-5, MetricsEngine.modelID)] {
            try await c.store.save(DaySummary(day: c.key(offset), model: model, recovery: 91),
                                   for: c.client.token, sealed: offset == -5)
        }
        // Ordinary scoring cannot preempt the review, even with pending raw receipts.
        let service = ScoringService()
        _ = try await service.refresh(c.client, options: c.options, reason: .sync, now: c.instant)
        let original = try await c.rows()
        #expect(original.count == 3)
        let preview = try await c.review(7)
        #expect(preview.entries.map(\.day) == (-7 ... -1).map(c.key))
        #expect(preview.entries.map(\.status) == [.alreadyScored, .alreadyScored, .alreadyScored,
                                                  .ready, .noPulse, .insufficientCoverage, .ready])
        #expect(preview.entries.map(\.coverageSeconds) == [0,0,0,600,0,570,600])
        #expect(preview.readyCount == 2)
        #expect(try await c.rows() == original)
        #expect(try await c.save(preview) == 2)
        let rows = try await c.rows()
        #expect(Array(rows.prefix(3)) == original)
        #expect(rows.count == 5)
        for row in rows.suffix(2) {
            #expect(row.isReviewedHistory)
            #expect(row.metrics["reviewCoverageSeconds"] == 600)
            #expect(row.model == MetricsEngine.modelID)
            #expect(row.history(clock: c.clock) == nil)
            #expect(row.history(clock: c.clock, includingReviewed: true)?.strain == row.read(.strain))
            #expect(row.payload == preview.entries.first { $0.day == row.day }?.summary?.payload)
            #expect(try await c.store.isSealed(row.day, source: c.client.id))
        }
        #expect(try await c.store.analysisBatch(for: c.client.token, until: c.instant, zone: "GMT").hasWork == false)
        #expect(try await c.store.reversibleImports(source: c.client.id).isEmpty)
        let trend = try await c.client.series(.strain, from: c.day(-7), until: c.day(0), clock: c.clock)
        #expect(trend.points.count == 2)
        try await c.pulse(0)
        let page = try await c.client.page(c.day(0), clock: c.clock)
        let input = try await c.client.makeInput(date: c.day(0), now: c.instant, options: c.options, page: page)
        #expect(input?.history.map(\.day) == [-7,-6,-5].map(c.day))
        #expect(try await c.review(7).readyCount == 0)
        await #expect(throws: StorageError.protectedRecord) { try await c.save(preview) }
        #expect(try await c.rows() == rows)
        try await c.finish()
    }

    @Test func skipCorrectionsDismissalsAndUnobservedIntervals() async throws {
        let c = try await Context()
        for n in [-6,-5] { try await c.pulse(n) }
        let night = StoredSleep(start: c.day(-6), end: c.day(-6).addingTimeInterval(7200), userEdited: true)
        try await c.store.save(night, for: c.client.token)
        try await c.store.deleteSleep(start: c.day(-5), for: c.client.token, dismissDay: c.key(-5))
        try await c.pulse(-4, count: 19, gap: 35)
        try await c.pulse(-3, count: 21, gap: 91)
        try await c.pulse(-2, count: 21, gap: 30, start: 86_400 - 630)
        try await c.pulse(-1, count: 1)
        let review = try await c.review(6)
        #expect(review.entries.map(\.status) == [.protectedSleep, .protectedSleep, .insufficientCoverage,
                                                 .insufficientCoverage, .ready, .insufficientCoverage])
        #expect(review.entries.map(\.coverageSeconds) == [0,0,630,0,600,0])
        let receipts = try await c.store.pendingReceipts(source: c.client.id)
        #expect(try await c.save(review) == 1)
        #expect(try await c.store.pendingReceipts(source: c.client.id) == receipts)
        #expect(try await c.store.sleep(from: c.day(-6), to: c.day(0), source: c.client.id) == [night])
        #expect(try await c.client.page(c.day(-5), clock: c.clock).sleepDismissed)
        try await c.finish()
    }

    @Test func exactSnapshotRequiredAndNoPartialPublication() async throws {
        let c = try await Context()
        try await c.pulse(-2)
        try await c.pulse(-1)
        let review = try await c.review(2)
        let changed = DailyOptions(profile: .init(), clock: c.clock, modelStart: c.key(0))
        await #expect(throws: StorageError.concurrentChange) {
            try await c.client.saveHistory(review, options: changed, now: c.instant)
        }
        try await c.pulse(-3, count: 1, start: 80_000) // overnight lookback
        await #expect(throws: StorageError.concurrentChange) { try await c.save(review) }
        let updated = try await c.review(2)
        try await c.store.save(StoredSleep(start: c.day(-1), end: c.day(-1).addingTimeInterval(3600),
                                           userEdited: true), for: c.client.token)
        await #expect(throws: StorageError.concurrentChange) { try await c.save(updated) }
        #expect(try await c.rows().isEmpty)
        try await c.finish()
    }

    @Test func sameModelRaceRollsBackAndOtherSourceCannotConfirm() async throws {
        let c = try await Context()
        try await c.pulse(-2)
        try await c.pulse(-1)
        let review = try await c.review(2)
        try await c.store.save(DaySummary(day: c.key(-1), model: MetricsEngine.modelID, recovery: 76), for: c.client.token)
        await #expect(throws: StorageError.protectedRecord) { try await c.save(review) }
        #expect(try await c.rows().map(\.recovery) == [76])
        let other = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4.0", peripheralID: UUID()), in: c.store)
        await #expect(throws: StorageError.staleSource) {
            try await other.saveHistory(review, options: c.options, now: c.instant)
        }
        #expect(try await other.reviewHistory(endingOn: c.day(-1), days: 2, options: c.options, now: c.instant).readyCount == 0)
        let current = try await SourceSession.activate(c.client.source, in: c.store)
        await #expect(throws: StorageError.staleSource) {
            try await current.saveHistory(review, options: c.options, now: c.instant)
        }
        try await c.finish()
    }

    @Test func localDayCoverageAcrossClockChanges() async throws {
        let c = try await Context()
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let clock = DayClock(zone)
        for (key, hours) in [("2026-03-08", 23), ("2026-11-01", 25)] {
            let day = try #require(clock.start(key))
            let end = day.addingTimeInterval(Double(hours * 3600))
            let options = DailyOptions(profile: c.model, clock: clock, modelStart: clock.key(end))
            // Include the final ten minutes and one pulse on the next day.
            try await c.put((0..<22).map { n in
                SensorSample(.heartRate, at: end.addingTimeInterval(Double((n - 21) * 30)),
                             value: 100, transport: "historical")
            })
            let review = try await c.client.reviewHistory(endingOn: end.addingTimeInterval(-1), days: 2,
                                                          options: options, now: end)
            #expect(review.entries.map(\.status) == [.noPulse, .ready])
            #expect(review.entries.last?.day == key)
            #expect(review.entries.last?.coverageSeconds == 600)
            #expect(try await c.client.saveHistory(review, options: options, now: end) == 1)
            #expect(try await c.client.page(day, clock: clock).report?.coverageSeconds == 600)
        }
        try await c.finish()
    }

    @Test func rejectedSignalsAndBackgroundFloorsCannotQualifyADay() async throws {
        let c = try await Context()
        try await c.put((0..<21).flatMap { n -> [SensorSample] in
            let at = c.day(-2).addingTimeInterval(Double(n * 30))
            return [SensorSample(.heartRate, at: at, value: 155, transport: "historical"),
                    SensorSample(.worn, at: at, value: 0, transport: "historical"),
                    SensorSample(.heartRate, at: c.day(-3).addingTimeInterval(Double(n * 30)), value: 170,
                                 transport: "historical", suspect: true)]
        })
        try await c.pulse(-1, count: 20)
        try await c.client.save(HealthTotals(active: 600, basal: nil, weight: nil, steps: 8_000),
                                in: "health", for: c.key(-1))
        let review = try await c.review(3)
        #expect(review.entries.map(\.status) == [.noPulse, .noPulse, .insufficientCoverage])
        #expect(try await c.save(review) == 0)
        #expect(try await c.rows().isEmpty)
        try await c.finish()
    }

    @Test func requireVerifiedWHOOPPulsesAndSource() async throws {
        let c = try await Context()
        #expect(await c.client.canReviewHistory)
        for (i, tag) in ["standard", "legacy", "whoop4_historical", "healthKit", "unknown", "simulator"].enumerated() {
            let day = c.day(i - 6)
            try await c.put((0..<21).map { n in
                SensorSample(.heartRate, at: day.addingTimeInterval(Double(n * 30)), value: 120, transport: tag)
            })
        }
        try await c.pulse(-1, start: 1200) // valid pulses cannot authorize a mixed window
        let review = try await c.review(6)
        #expect(review.entries.map(\.status) == [.ready, .noPulse, .noPulse, .noPulse, .noPulse, .noPulse])
        let unverified = try await SourceSession.activate(Source(id: "unpaired", model: "WHOOP 4.0"), in: c.store)
        #expect(await !unverified.canReviewHistory)
        #expect(await !c.client.canReviewHistory)
        await #expect(throws: StorageError.protectedRecord) {
            try await unverified.reviewHistory(endingOn: c.day(-1), options: c.options, now: c.instant)
        }
        try await c.finish()
    }

    @Test func limitedToCompletePreAdoptionDatesAndOriginalLibrary() async throws {
        let c = try await Context()
        for count in [0,8] {
            await #expect(throws: StorageError.invalid("history dates")) { try await c.review(count) }
        }
        for (end, now) in [(0,1),(-1,-1)] {
            await #expect(throws: StorageError.invalid("history dates")) {
                try await c.client.reviewHistory(endingOn: c.day(end), options: c.options, now: c.day(now))
            }
        }
        let empty = try await c.review()
        #expect(try await c.save(empty) == 0)
        let isolated = try HealthStore(url: c.root.appending(path: "NOOP3-Isolated/NOOP3/noop.sqlite"))
        let session = try await SourceSession.activate(c.client.source, in: isolated)
        #expect(await !session.canReviewHistory)
        await #expect(throws: StorageError.protectedRecord) {
            try await session.reviewHistory(endingOn: c.day(-1), options: c.options, now: c.instant)
        }
        await isolated.close()
        try await c.finish()
    }
}
