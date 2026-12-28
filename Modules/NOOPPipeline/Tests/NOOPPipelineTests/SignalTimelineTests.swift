import Foundation
import NOOPLogic
import NOOPStorage
import Testing
@testable import NOOPPipeline

private func timelineFixture(_ test: (Context, Date) async throws -> Void) async throws {
    let f = try await Context()
    do { try await test(f, f.clock.start(of: f.instant)) }
    catch {
        try? await f.finish()
        throw error
    }
    try await f.finish()
}

struct SignalTimelineTests {
    @Test func sourceSelectionTransportPriorityGapsAndWindowEdges() async throws {
        try await timelineFixture { f, day in
            func t(_ seconds: Double) -> Date { day.addingTimeInterval(seconds) }
            try await f.put([
                .init(.heartRate, at: t(-1), value: 101, transport: "historical"),
                .init(.optical, at: t(0), value: 61, transport: "historical"),
                .init(.heartRate, at: t(1), value: 68, transport: "historical"),
                .init(.heartRate, at: t(1), value: 93, transport: "realtime"),
                .init(.heartRate, at: t(2), value: 105, transport: "historical", suspect: true),
                .init(.heartRate, at: t(3), value: 148, transport: "healthKit"),
                .init(.heartRate, at: t(4), value: 50, transport: "whoop4_realtime"),
                .init(.heartRate, at: t(5), value: 90, transport: "historical"),
                .init(.worn, at: t(5), value: 0, transport: "event"),
                .init(.heartRate, at: t(9), value: 78, transport: "historical"),
                .init(.heartRate, at: t(300), value: 190, transport: "historical")
            ])
            let page = try await f.client.signalTimeline(on: day, clock: f.clock, zoom: .five,
                                                        focus: day, now: t(1000))
            let hr = try #require(page.tracks.first)
            #expect(hr.id == .pulse)
            #expect(page.count == 300 && page.latest == 9)
            #expect(hr.total.count == 3 && hr.total.low == 61 && hr.total.high == 78)
            #expect(hr.samples[1]?.mean == 68 && hr.samples[5] == nil)
            #expect(hr.segments.count == 2)
            #expect(page.index(at: t(3)) == 3 && hr.samples[3] == nil)
            #expect(page.index(at: t(99999)) == 299 && page.index(at: t(-10)) == 0)
            #expect(page.canGoForward && !page.canGoBack)
        }
    }

    @Test func secondLevelBeatOrdinalsAndSupportedOnly() async throws {
        try await timelineFixture { f, day in
            try await f.put([
                .init(.rr, at: day, value: 600, transport: "standard"),
                .init(.rr, at: day, value: 710, transport: "historical"),
                .init(.rr, at: day, value: 690, ordinal: 1, transport: "historical"),
                .init(.rr, at: day.addingTimeInterval(3), value: 820, transport: "standard"),
                .init(.rr, at: day.addingTimeInterval(5), value: 400, transport: "healthKit"),
                .init(.respirationRaw, at: day, value: 170, transport: "historical"),
                .init(.oxygenRaw, at: day, value: 100, transport: "historical"),
                .init(.skinTemperatureRaw, at: day, value: 985, transport: "historical"),
                .init(.skinTemperature, at: day, value: 32.25, transport: "historical"),
                .init(.spo2, at: day, value: 247, transport: "historical")
            ])
            let page = try await f.client.signalTimeline(on: day, clock: f.clock, zoom: .quarter,
                                                        focus: day, now: day.addingTimeInterval(1700))
            #expect(page.tracks.map(\.id) == [.rr, .skin])
            let beats = try #require(page.tracks.first)
            #expect(beats.total.count == 3)
            #expect(beats.samples[0]?.values == [710,690])
            #expect(beats.samples[0]?.mean == 700)
            let coarse = try await f.client.signalTimeline(on: day, clock: f.clock, zoom: .day,
                                                          now: day.addingTimeInterval(1800))
            #expect(coarse.tracks.first?.samples[0]?.count == 3)
            #expect(coarse.tracks.first?.samples[0]?.values.isEmpty == true)
        }
    }

    @Test func derivedMotionCrossesBlocksWithoutCrossingGaps() async throws {
        try await timelineFixture { f, day in
            let boundary = day.addingTimeInterval(4 * 3600)
            try await f.put([
                .init(.gravity, at: boundary.addingTimeInterval(-1), value: 0, secondary: 0, tertiary: 1, transport: "historical"),
                .init(.gravity, at: boundary, value: 0.4, secondary: 0, tertiary: 1, transport: "historical"),
                .init(.gravity, at: boundary.addingTimeInterval(3), value: 0, secondary: 0, tertiary: 1, transport: "historical")
            ])
            let page = try await f.client.signalTimeline(on: day, clock: f.clock, zoom: .day,
                                                        now: boundary.addingTimeInterval(50))
            let track = try #require(page.tracks.first)
            #expect(track.id == .motion && track.total.count == 1)
            #expect(track.samples[240]?.mean == 0.4)
        }
    }

    @Test func civilDaysAndPartialHourStayWithinBounds() async throws {
        try await timelineFixture { f, _ in
            let zone = try #require(TimeZone(identifier: "America/New_York"))
            let clock = DayClock(zone)
            for (key, hours) in [("2026-03-08",23), ("2026-11-01",25)] {
                let day = try #require(clock.start(key))
                let page = try await f.client.signalTimeline(on: day, clock: clock, zoom: .day,
                                                            now: day.addingTimeInterval(100000))
                #expect(page.count == 60 * hours)
                #expect(page.start == day && page.end == clock.shifted(day, by: 1))
                #expect(page.tracks.isEmpty)
                let now = day.addingTimeInterval(7201.5)
                let hour = try await f.client.signalTimeline(on: day, clock: clock, zoom: .hour, now: now)
                #expect(hour.canGoBack && !hour.canGoForward && hour.end == now)
                #expect(hour.count <= 720 && hour.duration <= 3600)
                if hours == 25 {
                    #expect(clock.minute(page.date(at: 90)) == clock.minute(page.date(at: 150)))
                    #expect(page.index(at: page.date(at: 150)) == 150)
                }
            }
        }
    }

    @Test func sourceChangeAndCancellationFailBeforePublication() async throws {
        try await timelineFixture { f, day in
            let task = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return try await f.client.signalTimeline(on: day, clock: f.clock, zoom: .day, now: f.instant)
            }
            await #expect(throws: CancellationError.self) { try await task.value }
            _ = try await SourceSession.activate(.init(id: "replacement", model: "WHOOP 4"), in: f.store)
            _ = try await SourceSession.activate(f.client.source, in: f.store)
            await #expect(throws: StorageError.staleSource) {
                try await f.client.signalTimeline(on: day, clock: f.clock, zoom: .day, now: f.instant)
            }
        }
    }
}
