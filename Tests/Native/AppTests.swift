import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import NOOPPipeline
import Testing
@testable import NOOP

struct AppTests {
    @MainActor @Test func preferencesPersistInTheirOwnSuite() throws {
        let name = "Test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let state = Preferences(defaults)
        state.value.units.strain100 = true
        state.value.title = "Demo"
        state.value.alerts.enabled.insert(.target)
        state.value.alarms = [WakeSchedule(minutes: 425, weekdays: [2,4])]
        let loaded = Preferences(defaults)
        #expect(loaded.value == state.value)
        #expect(!loaded.value.live.heart)
    }

    @MainActor @Test func modelStartIsProspectiveAndBoundToSourceAndLibrary() throws {
        let name = "Adoption-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let clock = DayClock(.gmt)
        let first = try #require(clock.start("2026-12-27"))
        let later = clock.shifted(first, by: 3)
        let old = "noop3.scoringStart.primary"
        defaults.set("2026-01-01", forKey: old)
        defaults.set("2026-12-31", forKey: "noop3.scoringStart.future")
        let state = Preferences(defaults)
        #expect(state.options(day: first, clock: clock, source: "primary", resting: nil).modelStart == "2026-12-27")
        #expect(defaults.string(forKey: old) == "2026-01-01")
        #expect(state.options(day: first, clock: clock, source: "future", resting: nil).modelStart == "2026-12-31")
        let reopened = Preferences(defaults)
        #expect(reopened.options(day: later, clock: clock, source: "primary", resting: nil).modelStart == "2026-12-27")
        #expect(reopened.options(day: later, clock: clock, source: "another", resting: nil).modelStart == "2026-12-30")
        reopened.selectLibrary("restore")
        #expect(reopened.options(day: later, clock: clock, source: "primary", resting: nil).modelStart == "2026-12-30")
        reopened.selectLibrary("original")
        #expect(reopened.options(day: later, clock: clock, source: "primary", resting: nil).modelStart == "2026-12-27")
    }

    @Test func originalMainSleepIntervalIsPreservedAfterWindowAdjustments() throws {
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let start = time.addingTimeInterval(-7200)
        let middle = start.addingTimeInterval(3600)
        let entire = SleepWindow(start: start, end: time,
                                stages: [.init(start: start, end: middle, stage: .deep),
                                         .init(start: middle, end: time, stage: .light)])
        var stored = try entire.stored()
        stored.userEdited = true
        stored.adjustedStart = middle.addingTimeInterval(-300)
        let partial = try #require(stored.window())
        #expect(stored.start == start)
        #expect(partial.stages.first?.start == stored.adjustedStart)
        #expect(partial.asleepMinutes == 65)
    }

    @MainActor @Test func earlyWakeCannotRepeatOnRebindOrConsumeTheExactAlarm() throws {
        let name = "Test-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let preferences = Preferences(defaults)
        let device = UUID()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let first = now.addingTimeInterval(900)
        let later = now.addingTimeInterval(1500)
        let receipts = EarlyWakeReceipts(preferences, device: device)
        #expect(receipts.reserve(first, now: now))
        #expect(receipts.reserve(later, now: now))
        let reopened = Preferences(defaults)
        let same = EarlyWakeReceipts(reopened, device: device)
        #expect(!same.reserve(first, now: now.addingTimeInterval(30)))
        #expect(!same.reserve(later, now: now.addingTimeInterval(50)))
        #expect(!same.reserve(now, now: now))
        #expect(!same.reserve(now.addingTimeInterval(1801), now: now))
        #expect(EarlyWakeReceipts(reopened, device: UUID()).reserve(first, now: now))
        #expect(!defaults.dictionaryRepresentation().keys.contains { $0.hasPrefix("noop3.wake.fired.") })
        reopened.selectLibrary("another")
        #expect(EarlyWakeReceipts(reopened, device: device).reserve(first, now: now))
        reopened.selectLibrary("original")
        #expect(!EarlyWakeReceipts(reopened, device: device).reserve(first, now: now))
    }

    @Test func alarmDoesNotLoseItsFallbackOnAnAmbiguousWrite() {
        var tracker = AlarmTracker()
        let now = Date()
        let when = now.addingTimeInterval(1800)
        #expect(tracker.plan(when, connected: true, now: now) == .arm(when))
        let empty = tracker.receive(nil)
        #expect(!empty)
        #expect(tracker.confirmed == nil)
        #expect(tracker.plan(when, connected: true, now: now.addingTimeInterval(17)) == .arm(when))
        let exact = tracker.receive(when)
        #expect(exact)
        #expect(tracker.confirmed == when)
        tracker.resetConnection()
        #expect(tracker.confirmed == nil)
    }
}
