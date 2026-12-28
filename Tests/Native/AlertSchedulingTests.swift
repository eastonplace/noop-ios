#if targetEnvironment(simulator)
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
import UserNotifications
@testable import NOOP

@MainActor
struct AlertSchedulingTests {
    @Test func passiveCheckInsRemainSilentInTheForeground() {
        let content = UNMutableNotificationContent()
        content.interruptionLevel = .passive
        content.sound = .default
        #expect(NOOPDelegate.presentation(content) == [.list])
        content.interruptionLevel = .timeSensitive
        #expect(NOOPDelegate.presentation(content) == [.banner, .list, .sound])
        content.interruptionLevel = .active
        content.sound = nil
        #expect(NOOPDelegate.presentation(content) == [.banner, .list])
    }

    private func plan(_ id: UUID, body: String) -> Reminder {
        Reminder(id: "plan.\(id)", trigger: .once(Date().addingTimeInterval(86_400)), title: "Workout reminder",
                 message: body, destination: "noop://plan/\(id)")
    }

    @Test func cleanupWithoutPermissionPreservesWakeBackupsAndUnrelatedRequests() throws {
        let backup = try #require(Schedule.backup([WakeSchedule(minutes: 420)]).first)
        let wake = Alerts.request(backup, planScope: nil)
        let oldWake = UNNotificationRequest(identifier: "smart-alarm-wake-backup-1", content: wake.content, trigger: wake.trigger)
        let other = UNNotificationRequest(identifier: "another.app.request", content: wake.content, trigger: wake.trigger)
        let old = UNNotificationRequest(identifier: "noop.notifications.evening", content: wake.content, trigger: wake.trigger)
        let disabled = Alerts.request(plan(UUID(), body: "Private plan"), planScope: "old")
        let existing = [wake, oldWake, other, disabled, old]
        #expect(Alerts.cleanup(existing, desired: [:]) == [disabled.identifier, old.identifier])
        let changed = try #require(Schedule.backup([WakeSchedule(minutes: 480)]).first)
        let replacement = Alerts.request(changed, planScope: nil)
        #expect(Alerts.cleanup([wake, oldWake], desired: [replacement.identifier: replacement]).isEmpty)
    }

    @Test func failedRestorePreservesOnlyAuthorizedPlansForTheSameHistory() throws {
        var prefs = AlertPreferences(enabled: [.plan], showDetails: true)
        let owner = "library.strap.1"
        let scope = try #require(Alerts.planScope(owner: owner, preferences: prefs))
        let id = UUID()
        let original = Alerts.request(plan(id, body: "Hill repeats"), planScope: scope)
        let recovered = try #require(Alerts.preservedPlan(original, scope: scope))
        let next = Alerts.request(recovered, planScope: scope)
        #expect(Alerts.cleanup([original], desired: [next.identifier: next]).isEmpty)
        let switched = try #require(Alerts.planScope(owner: "library.strap.2", preferences: prefs))
        #expect(Alerts.preservedPlan(original, scope: switched) == nil)
        let unverified = Alerts.request(recovered, planScope: nil)
        #expect(Alerts.preservedPlan(unverified, scope: scope) == nil)
        prefs.showDetails = false
        let hidden = try #require(Alerts.planScope(owner: owner, preferences: prefs))
        #expect(Alerts.preservedPlan(original, scope: hidden) == nil)
        let replacement = Alerts.request(plan(id, body: "Your next workout is coming up."), planScope: hidden)
        #expect(Alerts.cleanup([original], desired: [replacement.identifier: replacement]) == [original.identifier])
        prefs.planLead += 10
        #expect(Alerts.planScope(owner: owner, preferences: prefs) != hidden)
        prefs.enabled.remove(.plan)
        #expect(Alerts.planScope(owner: owner, preferences: prefs) == nil)
    }

    @Test func notesAndPartialAnswersKeepTodaysJournalReminder() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let source = try await SourceSession.activate(Source(id: "alerts", model: "WHOOP 4.0"), in: store)
        let book = """
        {"questions":[
          {"canonical":"A","kind":{"bool":{}},"group":"other","sortIndex":0,"hidden":false,"custom":true},
          {"canonical":"B","kind":{"bool":{}},"group":"other","sortIndex":1,"hidden":false,"custom":true}
        ],"stacks":[],"waterEnabled":true,"serving":250,"bedtime":1380}
        """
        try await source.set(Data(book.utf8), in: "journal", for: "catalog.v3")
        let clock = DayClock(TimeZone(secondsFromGMT: 0)!)
        let today = try #require(clock.start("2026-12-27"))
        var settings = Personalization()
        settings.alerts.enabled = [.journal]
        var entry = JournalEntry(day: "2026-12-28", note: "Moment")
        func hasReminder(_ row: JournalEntry) async -> Bool {
            let done = await Alerts.journalComplete(row, session: source)
            return Schedule.routine(settings, now: today, clock: clock, need: nil, journalDone: done)
                .contains { $0.id == "journal.2026-12-27" }
        }
        #expect(await hasReminder(entry))
        entry.answers["A"] = JournalAnswer(yes: false)
        #expect(await hasReminder(entry))
        entry.answers["B"] = JournalAnswer(yes: false)
        #expect(await !hasReminder(entry))
        await store.close()
    }
}
#endif
