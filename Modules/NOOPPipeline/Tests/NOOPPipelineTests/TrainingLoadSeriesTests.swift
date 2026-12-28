import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct TrainingLoadSeriesTests {
    @Test func pinnedLoadBelongsToOneSnapshotDayZoneAndSourceGeneration() async throws {
        let context = try await Context()
        let session = context.client, date = context.instant, clock = context.clock
        let rows = (-83...0).map { offset in
            DaySummary(day: clock.key(clock.shifted(date, by: offset)), model: "2.0.4", strain: 50, strainVersion: 2)
        }
        try await context.store.publish(rows, receipts: [], for: session.token)
        func snapshot(_ tiles: [Measure]) async throws -> DayPage {
            try await session.overview(for: date, clock: clock, asOf: date, tiles: tiles).page
        }
        let plain = try await snapshot([.recovery])
        #expect(plain.trainingLoad(for: session, through: date, clock: clock) == nil)
        let page = try await snapshot([.trainingLoad])
        let pinned = try #require(page.trainingLoad(for: session, through: date, clock: clock))
        #expect(pinned == (try await session.trainingLoadSeries(through: date, clock: clock)))
        #expect(pinned.days.first?.load?.measuredDays == 43)
        #expect(page.trainingLoad(for: session, through: clock.shifted(date, by: -1), clock: clock) == nil)
        // In January London and GMT share midnight. Matching instants alone
        // are insufficient because the civil calendars can differ.
        let london = DayClock(try #require(TimeZone(identifier: "Europe/London")))
        #expect(page.trainingLoad(for: session, through: date, clock: london) == nil)
        #expect(page.recentSeries(.trainingLoad, endingOn: date, length: 30, clock: london) == nil)
        var changed = try #require(rows.last)
        changed.strain = 100
        try await context.store.save(changed, for: session.token)
        let refreshed = try await snapshot([.trainingLoad])
        let latest = try #require(refreshed.trainingLoad(for: session, through: date, clock: clock))
        #expect(latest.current.strain == 21 && pinned.current.strain == 10.5)
        #expect(latest.current.load != pinned.current.load)
        let other = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4.0"), in: context.store)
        #expect(refreshed.trainingLoad(for: other, through: date, clock: clock) == nil)
        let back = try await SourceSession.activate(session.source, in: context.store)
        #expect(refreshed.trainingLoad(for: back, through: date, clock: clock) == nil)
        try await context.finish()
    }

    @Test func reopeningTheSameStoreInvalidatesPinnedLoadEvenWithAnIdenticalToken() async throws {
        let context = try await Context()
        let date = context.instant, clock = context.clock
        let page = try await context.client.overview(for: date, clock: clock, asOf: date, tiles: [.trainingLoad]).page
        #expect(page.trainingLoad(for: context.client, through: date, clock: clock)?.state == .noData)
        await context.store.close()
        let reopened = try await StoreLocation.open(under: context.root)
        let newSession = try #require(try await SourceSession.current(in: reopened))
        #expect(newSession.token == context.client.token)
        #expect(page.trainingLoad(for: newSession, through: date, clock: clock) == nil)
        await reopened.close()
        try await context.finish()
    }

    @Test func trendsCoachAndPinnedTodayShareLoadThroughCalendarAndBlockBoundaries() async throws {
        let context = try await Context()
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = try #require(clock.start("2026-11-05"))
        func day(_ offset: Int) -> Date { clock.shifted(end, by: offset) }
        let rows = (-406...1).map { i in
            DaySummary(day: clock.key(day(i)), model: i < -40 ? "2.0.4" : "import.whoop",
                       recovery: 70, strain: Double(60 + i % 21),
                       strainVersion: [-2, -44, -87].contains(i) ? nil : 2)
        }
        try await context.store.publish(rows, receipts: [], for: context.client.token)
        let snapshot = try await context.client.trainingLoadDays(from: day(-364), through: end, clock: clock)
        #expect(snapshot.days.count == 365)
        #expect(snapshot.days.first?.day == clock.key(day(-364)) && snapshot.days.last?.day == clock.key(end))
        let annual = try await context.client.series(.trainingLoad, from: day(-364), until: day(1), clock: clock)
        #expect(annual.points.count == 362)
        #expect(annual == SourceSession.series(.trainingLoad, days: snapshot.days, clock: clock))
        for i in [-364, -252, -251, -84, -83, -42, -41, -2, 0] {
            let single = try await context.client.trainingLoadSeries(through: day(i), clock: clock)
            let projected = annual.points.first { $0.at == day(i) }?.value
            #expect(projected == single.current.load?.acute)
        }
        #expect(snapshot.current?.acute == annual.last?.value)
        let plain = try await context.client.overview(for: end, clock: clock, asOf: end, tiles: [.hrv])
        #expect(plain.page.recentSeries(.trainingLoad, endingOn: end, length: 30, clock: clock) == nil)
        let pinned = try await context.client.overview(for: end, clock: clock, asOf: end, tiles: [.trainingLoad])
        #expect(pinned.page.days.count == plain.page.days.count)
        #expect(pinned.page.summary?.read(.trainingLoad) == snapshot.current?.acute)
        let recent = pinned.page.recentSeries(.trainingLoad, endingOn: end, length: 14, clock: clock)
        #expect(recent == pinned.series[.trainingLoad])
        #expect(recent?.points == annual.points.filter { $0.at >= day(-13) })
        let original = try await context.store.days(from: clock.key(end), through: clock.key(end), source: context.client.id)
        #expect(original.first?.read(.trainingLoad) == nil)
        try await context.finish()
    }

    @Test func oneSnapshotExcludesUnversionedAndReviewedScoresWithoutFillingGaps() {
        let clock = DayClock(.gmt)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = (-90...1).map { i in
            DaySummary(day: clock.key(clock.shifted(date, by: i)), model: MetricsEngine.modelID,
                       strain: i == 1 ? 100 : 50, strainVersion: i == -3 ? nil : 2,
                       metrics: i == -4 ? ["reviewedHistory": 1] : [:])
        }
        let result = TrainingLoadSeries(through: date, clock: clock, summaries: rows, saved: [:])
        #expect(result.current.strain == 10.5)
        #expect(result.measuredDays == 41)
        #expect(result.days[37].strain == nil && result.days[38].strain == nil)
        #expect(result.days[39].load != nil)
        #expect(result.days.first?.load?.measuredDays == DayPage.historyDays + 1)
    }

    @Test func oneReadMaintainsSavedIdentityAndDoesNotPublishFallback() async throws {
        let context = try await Context()
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = clock.start(of: context.instant)
        let model = MetricsEngine.modelID
        for i in -21...0 {
            let date = clock.shifted(end, by: i)
            var row = DaySummary(day: clock.key(date), model: model, timeZoneID: clock.calendar.timeZone.identifier,
                                 strain: 50, strainVersion: 2, metrics: ["target": 12])
            if i == -3 { row.metrics["reviewedHistory"] = 1 }
            if i >= -3 {
                let payloadDay = (i == -1 ? end : date).timeIntervalSinceReferenceDate
                let payloadModel = i == -2 ? "elsewhere" : model
                row.payload = Data("""
                    {"day":\(payloadDay),"modelID":"\(payloadModel)",
                     "trainingLoad":{"acute":14,"chronic":11,"measuredDays":22}}
                    """.utf8)
            }
            try await context.store.save(row, for: context.client.token, sealed: true)
        }
        func snapshot() async throws -> [DaySummary] {
            try await context.store.days(from: clock.key(clock.shifted(end, by: -21)), through: clock.key(end),
                                         source: context.client.id)
        }
        let before = try await snapshot()
        let result = try await context.client.trainingLoadSeries(through: end, clock: clock)
        #expect(result.current.isSaved && result.current.load?.acute == 14)
        #expect(result.current.load?.chronic == 11 && result.strainTarget == 12)
        #expect(!result.days[40].isSaved && result.days[40].load?.measuredDays == 20)
        #expect(!result.days[39].isSaved && result.days[39].load?.measuredDays == 19)
        #expect(result.days[38].isSaved && result.days[38].load?.acute == 14)
        #expect(try await snapshot() == before)
        let west = DayClock(try #require(TimeZone(identifier: "America/Los_Angeles")))
        let traveled = try await context.client.trainingLoadSeries(through: context.instant, clock: west)
        #expect(traveled.current.isSaved && traveled.current.load == result.current.load)
        let other = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4.0"), in: context.store)
        #expect(try await other.trainingLoadSeries(through: end, clock: clock).state == .noData)
        _ = try await SourceSession.activate(context.client.source, in: context.store)
        await #expect(throws: StorageError.staleSource) {
            try await context.client.trainingLoadSeries(through: end, clock: clock)
        }
        try await context.finish()
    }
}
