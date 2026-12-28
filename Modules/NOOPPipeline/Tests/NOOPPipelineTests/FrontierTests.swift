import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

private struct Schedule {
    let context: Context
    var clock: DayClock { context.clock }
    var source: SourceSession { context.client }
    var token: SourceToken { source.token }
    var store: HealthStore { context.store }
    var options: DailyOptions { .init(profile: context.model, clock: clock, modelStart: key(0)) }

    func day(_ offset: Int) -> Date { clock.shifted(clock.start(of: context.instant), by: offset) }
    func key(_ offset: Int) -> String { clock.key(day(offset)) }
    func noon(_ offset: Int) -> Date { day(offset).addingTimeInterval(43_200) }

    func saveSleep(_ offset: Int, minutes: Int = 480) async throws {
        let start = day(offset), end = start.addingTimeInterval(Double(minutes * 60))
        let night = SleepWindow(start: start, end: end, corrected: true,
                                stages: [.init(start: start, end: end, stage: .asleep)],
                                asleepMinutes: Double(minutes))
        let existing = try await store.sleep(from: start, to: end, source: token.id).first { $0.start == start }
        try await store.save(night.stored(), for: token, replacing: existing)
    }

    func row(_ offset: Int) async throws -> DaySummary? {
        try await store.days(from: key(offset), through: key(offset), source: source.id).first
    }
    func batch(_ offset: Int) async throws -> AnalysisBatch {
        try await store.analysisBatch(for: token, until: noon(offset), zone: clock.calendar.timeZone.identifier)
    }
}

struct FrontierTests {
    @Test func lateMorningPacketChangesLaterNightInsideSamePage() async throws {
        let s = Schedule(context: try await Context())
        for i in 1...3 { try await s.saveSleep(i) }
        let service = ScoringService()
        let now = s.noon(3)
        #expect(try await service.refresh(s.source, options: s.options, reason: .sync, now: now))
        #expect(try await s.row(1)?.metrics["sleepNeed"] == 480)
        // The direct +18h pulse window ends before midnight. Day 1 changes only through history.
        let readings = (0..<1200).map {
            SensorSample(.heartRate, at: s.day(0).addingTimeInterval(3600 + Double($0)),
                         value: 175, transport: "historical")
        }
        try await s.context.put(readings)
        #expect(try await service.refresh(s.source, options: s.options, reason: .sync, now: now))
        let need = try #require(try await s.row(1)?.metrics["sleepNeed"])
        #expect(need > 480)
        let debt = try #require(try await s.row(2)?.metrics["sleepDebt"])
        #expect(abs(debt - (need - 480)) < 0.01)
        #expect(try await s.row(3)?.metrics["sleepDebt"] == debt)
        #expect(try await !s.batch(3).hasWork)
        #expect(try await !service.refresh(s.source, options: s.options, reason: .sync, now: now))
        try await s.context.finish()
    }

    @Test func pageBudgetAndDebtCascadeSurviveInterveningEdit() async throws {
        let s = Schedule(context: try await Context())
        for i in [0,14,28,42,56] { try await s.saveSleep(i) }
        let service = ScoringService(pageSize: 1)
        let now = s.noon(56)
        _ = try await service.refresh(s.source, options: s.options, reason: .sync, now: now)
        #expect(try await s.row(56)?.metrics["sleepDebt"] == 0)
        try await s.saveSleep(0, minutes: 360)
        #expect(try await service.refresh(s.source, options: s.options, reason: .backgroundSync, now: now))
        #expect(try await s.row(0)?.totalSleepMin == 360)
        #expect(try await s.row(14)?.metrics["sleepDebt"] == 0)
        let remaining = try #require(try await s.batch(56).resume)
        #expect(remaining.contains(s.key(42)))
        #expect(!remaining.contains(s.key(56)))
        // Replanning must retain dependencies even though day 0 is now identical.
        try await s.saveSleep(55, minutes: 480)
        let fresh = try await s.batch(56)
        #expect(fresh.resume == nil)
        #expect(fresh.editedDays.contains(s.key(14)))
        #expect(try await service.refresh(s.source, options: s.options, reason: .foreground, now: now))
        for i in [14,28,42,56] {
            #expect(try await s.row(i)?.metrics["sleepDebt"] == 120)
        }
        #expect(try await !s.batch(56).hasWork)
        try await s.context.finish()
    }

    @Test func importBeforeAdoptionAndUndoRefreshOnlyEligibleDays() async throws {
        let s = Schedule(context: try await Context())
        let now = s.noon(10)
        let service = ScoringService()
        try await s.saveSleep(5)
        _ = try await service.refresh(s.source, options: s.options, reason: .sync, now: now)
        for (i, model) in [(1, "2.0.4"), (2, "noop3.0-candidate.2"), (3, MetricsEngine.modelID)] {
            try await s.store.save(DaySummary(day: s.key(i), model: model, recovery: 88),
                                   for: s.token, sealed: i == 3)
        }
        var items = ImportedHistory()
        items.summaries = [DaySummary(day: s.key(-1), model: "import.whoop", recovery: 79,
                                      metrics: ["sleepDebt": 80])]
        _ = try await s.store.importHistory(items, origin: "archive", fingerprint: "import01", for: s.token)
        let first = try await s.batch(10)
        let plan = try await ScoringFrontier(s.source, batch: first, options: s.options, now: now, forced: false)
        #expect(plan.remaining == [s.key(5)])
        // A just-committed history edit must bypass warm foreground spacing.
        #expect(try await service.refresh(s.source, options: s.options, reason: .foreground, now: now))
        #expect(try await s.row(-1)?.recovery == 79)
        #expect(try await s.row(5)?.metrics["sleepNeed"] == 500)
        let imported = try #require(try await s.store.reversibleImports(source: s.source.id).first)
        #expect(try await s.store.undoImport(imported, for: s.token) == 1)
        #expect(try await service.refresh(s.source, options: s.options, reason: .foreground, now: now))
        #expect(try await s.row(-1) == nil)
        #expect(try await s.row(5)?.metrics["sleepNeed"] == 480)
        for i in 1...3 { #expect(try await s.row(i)?.recovery == 88) }
        #expect(try await !s.batch(10).hasWork)
        try await s.context.finish()
    }

    @Test func unchangedEarlyPacketDoesNotScheduleDependentHistory() async throws {
        let s = Schedule(context: try await Context())
        let service = ScoringService(pageSize: 1)
        let now = s.noon(7)
        try await s.context.put([.init(.heartRate, at: s.day(0).addingTimeInterval(120), value: 79, transport: "historical")])
        try await s.saveSleep(7)
        _ = try await service.refresh(s.source, options: s.options, reason: .sync, now: now)
        let later = try await s.row(7)
        #expect(later != nil)
        // A status packet reaches the receipt ledger but contributes no new history.
        try await s.context.put([.init(.battery, at: s.day(0).addingTimeInterval(240), value: 81, transport: "historical")])
        #expect(try await s.batch(7).hasWork)
        _ = try await service.refresh(s.source, options: s.options, reason: .backgroundSync, now: now)
        #expect(try await !s.batch(7).hasWork)
        #expect(try await s.row(7) == later)
        try await s.context.finish()
    }

    @Test func calendarBoundaryAcrossFallBackSkipsEmptyAndFrozenDates() async throws {
        let s = Schedule(context: try await Context())
        let clock = DayClock(TimeZone(identifier: "America/New_York")!)
        let start = try #require(clock.start("2026-10-10"))
        func key(_ day: Int) -> String { clock.key(clock.shifted(start, by: day)) }
        let end = clock.shifted(start, by: 44)
        for i in [21,42,43] {
            try await s.store.save(DaySummary(day: key(i), model: MetricsEngine.modelID), for: s.token)
        }
        var archive = ImportedHistory()
        archive.summaries = [.init(day: key(0), model: "import.csv", strain: 78, strainVersion: 2)]
        _ = try await s.store.importHistory(archive, origin: "archive", fingerprint: "import02", for: s.token)
        let options = DailyOptions(profile: s.context.model, clock: clock, modelStart: key(1))
        let batch = try await s.store.analysisBatch(for: s.token, until: end, zone: clock.calendar.timeZone.identifier)
        let plan = try await ScoringFrontier(s.source, batch: batch, options: options, now: end, forced: false)
        #expect(clock.shifted(start, by: 42).timeIntervalSince(start) == 42 * 86_400 + 3600)
        #expect(plan.remaining == [key(21),key(42)])
        try await s.context.finish()
    }
}
