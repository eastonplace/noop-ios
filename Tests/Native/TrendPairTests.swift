import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

struct TrendPairTests {
    @Test func dailyPairKeepsGapsAcrossSpringForward() async throws {
        try await checkGaps(ending: "2026-03-09")
    }

    @Test func dailyPairKeepsGapsAcrossFallBack() async throws {
        try await checkGaps(ending: "2026-11-02")
    }

    private func checkGaps(ending end: String) async throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let last = try #require(clock.start(end))
        let first = clock.shifted(last, by: -89)
        let prior = clock.shifted(last, by: -1)
        try await withSession { session in
            for offset in [-90, -89, -1, 0, 1] {
                let key = clock.key(clock.shifted(last, by: offset))
                let row = DaySummary(day: key, model: "test", recovery: offset == -1 ? nil : 72,
                                     metrics: offset == -89 ? [:] : ["stress": offset == 0 ? 0 : 1.5])
                try await session.store.save(row, for: session.token)
            }
            let (recovery, stress) = try await TrendData.points(for: .recovery, comparing: .stress,
                end: last, length: 90, clock: clock, session: session)
            #expect(recovery.points == [SignalPoint(first, 72), SignalPoint(last, 72)])
            #expect(stress?.points == [SignalPoint(prior, 1.5), SignalPoint(last, 0)])
            let reversed = try await TrendData.points(for: .stress, comparing: .recovery,
                end: last, length: 90, clock: clock, session: session)
            #expect(reversed.0 == stress)
            #expect(reversed.1 == recovery)
        }
    }

    @Test func mixedPairPreservesJournalDayAndRawSamples() async throws {
        let clock = DayClock(.gmt)
        let day = try #require(clock.start("2026-12-20"))
        let time = day.addingTimeInterval(600)
        try await withSession { session in
            let entry = JournalEntry(day: "2026-12-21", answers: ["noop.3/journal/mood": .init(yes: true, value: 4)])
            try await session.store.save(entry, for: session.token)
            let row = DaySummary(day: clock.key(day), model: "test", sleepScore: 85)
            try await session.store.save(row, for: session.token)
            let beat = SensorSample(.heartRate, at: time, value: 68, transport: "historical")
            try await session.store.ingest(.init(id: UUID().uuidString, samples: [beat]), for: session.token)
            let (sleep, mood) = try await TrendData.points(for: .sleep, comparing: .mood,
                end: day, length: 90, clock: clock, session: session)
            #expect(sleep.points == [SignalPoint(day, 85)])
            #expect(mood?.points == [SignalPoint(day, 4)])
            let pulse = try await TrendData.points(for: .heartRate, comparing: .sleep,
                end: day, length: 90, clock: clock, session: session)
            #expect(pulse.0.points == [SignalPoint(time, 68)])
            #expect(pulse.1 == sleep)
        }
    }

    @Test func dailyPairRejectsAnExpiredSourceEvenAfterSwitchingBack() async throws {
        try await withSession { session in
            let other = Source(id: "other", model: "WHOOP 4", peripheralID: UUID())
            _ = try await SourceSession.activate(other, in: session.store)
            _ = try await SourceSession.activate(session.source, in: session.store)
            await #expect(throws: StorageError.staleSource) {
                try await TrendData.points(for: .recovery, comparing: .sleep, end: Date(timeIntervalSince1970: 0),
                                           length: 90, clock: DayClock(.gmt), session: session)
            }
        }
    }

    @Test func loadPairClipsCalibrationRowsAndMatchesSingleInBothOrders() async throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = try #require(clock.start("2026-03-11"))
        try await withSession { session in
            let rows = (-48...1).map { offset in
                DaySummary(day: clock.key(clock.shifted(end, by: offset)), model: "2.0.4",
                           recovery: 75, strain: 50, strainVersion: offset == -2 ? nil : 2)
            }
            try await session.store.publish(rows, receipts: [], for: session.token)
            let single = try await TrendData.points(for: .trainingLoad, end: end, length: 7, clock: clock, session: session)
            let pair = try await TrendData.points(for: .trainingLoad, comparing: .recovery,
                                                  end: end, length: 7, clock: clock, session: session)
            let reverse = try await TrendData.points(for: .recovery, comparing: .trainingLoad,
                                                     end: end, length: 7, clock: clock, session: session)
            #expect(pair.0 == single && reverse.1 == single)
            #expect(pair.1 == reverse.0 && reverse.0.points.count == 7)
            #expect(single.points.count == 6)
            #expect(single.points.first == SignalPoint(clock.shifted(end, by: -6), 10.5))
            #expect(!single.points.contains(where: { $0.at == clock.shifted(end, by: -2) }))
        }
    }

    @Test func cachedTrendsJoinOlderReadingsOnceAndRespectReset() async throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = try #require(clock.start("2026-03-17"))
        try await withSession { session in
            for offset in -62...0 where offset != -40 && offset != -6 {
                let key = clock.key(clock.shifted(end, by: offset))
                let row = DaySummary(day: key, model: "test", recovery: offset < -29 ? 51 : 84)
                try await session.store.save(row, for: session.token)
            }
            let page = try await session.page(end, clock: clock)
            let query = TrendsGraph.Query(key: .recovery, compare: nil, count: 30, day: end,
                                          revision: 1, token: session.token, store: ObjectIdentifier(session.store),
                                          zone: clock.calendar.timeZone)
            let primary = try #require(page.recentSeries(.recovery, endingOn: end, length: 30, clock: clock))
            let joined = try await TrendReview.load(query, primary: primary, page: page, session: session, reset: nil)
            let fresh = try await TrendReview.load(query, primary: primary, page: nil, session: session, reset: nil)
            let change = try #require(joined.changes.first)
            #expect(change.before == fresh.changes.first?.before && change.now == fresh.changes.first?.now)
            #expect(change.now.points.count == 29 && change.before.points.count == 29)
            #expect(change.difference == 33)
            let recent = try await TrendReview.load(query, primary: primary, page: page, session: session,
                                                     reset: clock.shifted(end, by: -24))
            #expect(recent.changes.isEmpty && recent.previousCount == 0)
        }
    }

    private func withSession(_ run: (SourceSession) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("TrendPair-\(UUID())")
        let store = try await StoreLocation.open(under: root)
        defer { try? FileManager.default.removeItem(at: root) }
        do {
            let source = Source(id: "one", model: "WHOOP 5", peripheralID: UUID())
            try await run(SourceSession.activate(source, in: store))
        } catch {
            await store.close()
            throw error
        }
        await store.close()
    }
}
