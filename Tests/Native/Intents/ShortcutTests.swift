import AppIntents
import Foundation
import NOOPJournal
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

struct ShortcutTests {
    @Test func authenticatedActions() {
        let actions: [any AppIntent.Type] = [
            ReadNOOPDayIntent.self, OpenNOOPIntent.self, MarkMomentIntent.self,
            BuzzStrapIntent.self, SyncStrapIntent.self, ExportWorkoutRouteIntent.self, ExportWHOOPFileIntent.self,
            AskLocalCoachIntent.self, LocalCoachPlanIntent.self, LocalCoachMorningIntent.self,
            LocalCoachEveningIntent.self, LocalCoachWeeklyIntent.self,
            LocalCoachActivityIntent.self, LocalCoachSleepIntent.self
        ]
        for action in actions {
            #expect(action.authenticationPolicy == .requiresLocalDeviceAuthentication)
        }
        #expect(ExportWHOOPFileIntent.openAppWhenRun)
        #expect(Set(ShortcutColumns.allCases) == Set(ShortcutColumns.caseDisplayRepresentations.keys))
        #expect(Set(ShortcutMetric.allCases) == Set(ShortcutMetric.caseDisplayRepresentations.keys))
        #expect(Set(ShortcutDestination.allCases) == Set(ShortcutDestination.caseDisplayRepresentations.keys))
    }

    @Test func singleDayDoesNotFallBackOrDiscloseHiddenValues() throws {
        let day = "2026-11-01"
        var row = DaySummary(day: day, model: "private", recovery: 90, strain: 50)
        row.hrv = .infinity
        row.totalSleepMin = 460
        #expect(throws: ShortcutProblem.missing) { try ShortcutMetric.summary.text(nil, key: day) }
        #expect(throws: ShortcutProblem.missing) { try ShortcutMetric.summary.text(row, key: "2026-11-02") }
        #expect(throws: ShortcutProblem.missing) { try ShortcutMetric.hrv.text(row, key: day) }
        let recovery = try ShortcutMetric.recovery.text(row, key: day)
        #expect(recovery.split(separator: "\n").count == 2)
        #expect(recovery.contains("90%"))
        #expect(!recovery.contains("private"))
        let report = try ShortcutMetric.summary.text(row, key: day)
        #expect(report.split(separator: "\n").count == 4)
        #expect(report.contains(10.5.formatted(.number.precision(.fractionLength(1)))))
        let alternate = try ShortcutMetric.strain.text(row, key: day, units: .init(strain100: true))
        #expect(alternate.hasSuffix("50/100"))
        row.recovery = 101
        #expect(throws: ShortcutProblem.missing) { try ShortcutMetric.recovery.text(row, key: day) }
        row.steps = 0
        #expect(try ShortcutMetric.steps.text(row, key: day).hasSuffix(" 0"))
    }

    @Test func dayWithTwoOneThirtyMoments() throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let date = try #require(clock.start("2026-11-01")).addingTimeInterval(5400)
        let original = JournalEntry(day: clock.key(date), note: "Earlier note\n", answers: ["run": .init(yes: true)])
        let first = ShortcutText.marking(original, at: date, clock: clock)
        let repeated = ShortcutText.marking(first, at: date, clock: clock)
        #expect(first == repeated)
        let second = ShortcutText.marking(first, at: date.addingTimeInterval(3600), clock: clock)
        #expect(second.note == "Earlier note\nMoment · 01:30:00 UTC-04:00\nMoment · 01:30:00 UTC-05:00")
        #expect(original.answers == second.answers)
    }

    @Test func questionBoundaries() throws {
        #expect(try ShortcutText.validated("  morning\nbrief\n") == "morning\nbrief")
        for invalid in ["\n", "x\0", String(repeating: "x", count: 1201)] {
            #expect(throws: ShortcutProblem.question) { try ShortcutText.validated(invalid) }
        }
    }

    @MainActor @Test func momentsAppearOnBehaviorDayAcrossClockChanges() async throws {
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        try await withStore { active in
            // +/- 86,400 seconds across these local dates would select the wrong wake day.
            for (day, wake, hour) in [("2026-03-07", "2026-03-08", 23), ("2026-11-01", "2026-11-02", 0)] {
                let midnight = try #require(clock.start(day))
                let instant = try #require(clock.calendar.date(bySettingHour: hour, minute: 30, second: 0, of: midnight))
                let row = try await ShortcutText.rawEntry(for: instant, session: active, clock: clock)
                #expect(row.day == wake)
                let edit = ShortcutText.marking(row, at: instant, clock: clock)
                try await active.update(edit, replacing: row)
                let view = try await JournalQuestions.entry(for: instant, session: active, clock: clock)
                #expect(view == edit)
                #expect(try await active.journal(on: day).note == nil)
            }
        }
    }

    @MainActor @Test func oneTimeDraftBoundToSourceGenerationAndExpiration() async throws {
        try await withStore { active in
            let store = active.store
            let now = ContinuousClock.Instant.now
            CoachShortcutDraft.stage("test", in: active, now: now)
            #expect(CoachShortcutDraft.consume(in: active, now: now) == "test")
            #expect(CoachShortcutDraft.consume(in: active, now: now) == nil)
            CoachShortcutDraft.stage("expired", in: active, now: now)
            #expect(CoachShortcutDraft.consume(in: active, now: now.advanced(by: .seconds(120))) == nil)
            CoachShortcutDraft.stage("private", in: active)
            _ = try await SourceSession.activate(Source(id: "beta", model: "WHOOP 4", peripheralID: UUID()), in: store)
            let back = try await SourceSession.activate(active.source, in: store)
            #expect(CoachShortcutDraft.consume(in: back) == nil)
            #expect(CoachShortcutDraft.consume(in: active) == nil)
        }
    }

    @MainActor private func withStore(_ run: @MainActor (SourceSession) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("NOOPShortcuts-\(UUID())")
        let store = try await StoreLocation.open(under: root)
        do {
            let active = try await SourceSession.activate(Source(id: "alpha", model: "WHOOP 5", peripheralID: UUID()), in: store)
            try await run(active)
        } catch {
            await store.close()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
        await store.close()
        try FileManager.default.removeItem(at: root)
    }
}
