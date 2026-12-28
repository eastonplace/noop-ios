import Foundation
import NOOPLogic
import NOOPMetrics
@_spi(Scoring) import NOOPStorage
import Testing
@testable import NOOPPipeline

private struct NapDay {
    let context: Context
    var session: SourceSession { context.client }
    var clock: DayClock { context.clock }
    var day: Date { clock.start(of: context.instant) }
    var key: String { clock.key(day) }
    func minute(_ n: Int) -> Date { day.addingTimeInterval(Double(60 * n)) }
    var night: StoredSleep { StoredSleep(start: minute(-60), end: minute(420), userEdited: true, origin: "manual") }
    func prompts(until: Int = 1080) async throws -> [SleepSuggestion] {
        try await session.napPrompts(on: day, clock: clock, now: minute(until))
    }
    func put(_ tag: String = "whoop5_historical") async throws {
        var samples = [SensorSample]()
        for i in 660..<960 {
            let quiet = (780..<880).contains(i)
            for second in stride(from: 0, to: 60, by: 10) {
                let date = minute(i).addingTimeInterval(Double(second))
                samples.append(.init(.heartRate, at: date, value: quiet ? 55 : 82, transport: tag))
                samples.append(.init(.motion, at: date, value: quiet ? 0.01 : 0.2, transport: tag))
            }
        }
        try await context.put(samples)
    }
}

private func napDay(_ run: (NapDay) async throws -> Void) async throws {
    let context = try await Context()
    do { try await run(NapDay(context: context)) }
    catch { try? await context.finish(); throw error }
    try await context.finish()
}

struct NapPromptTests {
    @Test func promptsRequireAnOptInAndMainNightAndNeverWriteScores() async throws {
        try await napDay { d in
            try await d.put()
            #expect(try await !d.session.napPromptsEnabled())
            try await d.session.setNapPrompts(true)
            #expect(try await d.prompts().isEmpty)
            try await d.context.store.save(d.night, for: d.session.token)
            let revision = try await d.context.store.editRevision(source: d.session.id)
            #expect(try await d.prompts(until: 884).isEmpty)
            let possible = try #require(try await d.prompts().first)
            #expect(possible.start == d.minute(780) && possible.end == d.minute(880) && possible.kind == .nap)
            #expect(try await d.context.store.sleep(from: d.day, to: d.minute(1440), source: d.session.id) == [d.night])
            #expect(try await d.context.store.days(from: d.key, through: d.key, source: d.session.id).isEmpty)
            #expect(try await d.context.store.editRevision(source: d.session.id) == revision)
            try await d.session.setNapPrompts(false)
            #expect(try await d.prompts().isEmpty)
            try await d.session.setNapPrompts(true)
            try await d.session.dismissSleepSuggestion(possible, clock: d.clock)
            #expect(try await d.prompts().isEmpty)
            let next = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4", peripheralID: UUID()),
                                                        in: d.context.store)
            #expect(try await !next.napPromptsEnabled())
            await #expect(throws: StorageError.staleSource) { try await d.prompts() }
        }
    }

    @Test func wearAndSourceAndManualEditsAreRespected() async throws {
        try await napDay { d in
            try await d.context.store.save(d.night, for: d.session.token)
            try await d.session.setNapPrompts(true)
            try await d.put("healthKit")
            #expect(try await d.prompts().isEmpty)
            try await d.put()
            try await d.context.put([.init(.worn, at: d.minute(450), value: 0, transport: "event")])
            #expect(try await d.prompts().isEmpty)
            try await d.context.put([.init(.worn, at: d.minute(590), value: 1, transport: "event")])
            #expect(try await d.prompts().count == 1)
            let run = StoredWorkout(id: UUID(), start: d.minute(820), end: d.minute(865), sport: "Run", origin: "manual")
            try await d.context.store.save(run, for: d.session.token)
            #expect(try await d.prompts().isEmpty)
            try await d.context.store.deleteWorkout(id: run.id, for: d.session.token)
            var nap = StoredSleep(start: d.minute(860), end: d.minute(910), userEdited: true, origin: "nap")
            nap.adjustedStart = d.minute(885)
            try await d.context.store.save(nap, for: d.session.token)
            #expect(try await d.prompts().isEmpty)
            try await d.context.store.deleteSleep(start: nap.start, for: d.session.token, wake: nap.end)
            #expect(try await d.prompts().isEmpty)
            #expect(try await d.context.store.hasSleepDeletion(from: d.day, to: d.minute(1440), for: d.session.token))
            #expect(try await !d.context.store.hasSleepDeletion(from: d.minute(1440), to: d.minute(2880), for: d.session.token))
            let other = try await SourceSession.activate(Source(id: "second", model: "WHOOP 5", peripheralID: UUID()),
                                                         in: d.context.store)
            #expect(try await !d.context.store.hasSleepDeletion(from: d.day, to: d.minute(1440), for: other.token))
        }
    }

    @Test func reviewedHistoryIsNeverReopened() async throws {
        try await napDay { d in
            try await d.context.store.save(d.night, for: d.session.token)
            try await d.session.setNapPrompts(true)
            try await d.put()
            var sealed = DaySummary(day: d.key, model: MetricsEngine.modelID, recovery: 83)
            sealed.metrics["reviewedHistory"] = 1
            try await d.context.store.save(sealed, for: d.session.token, sealed: true)
            let before = try await d.context.store.days(from: d.key, through: d.key, source: d.session.id)
            #expect(before.first?.sourceID == d.session.id && before.first?.recovery == 83)
            #expect(try await d.prompts().isEmpty)
            #expect(try await d.context.store.days(from: d.key, through: d.key, source: d.session.id) == before)
        }
    }
}
