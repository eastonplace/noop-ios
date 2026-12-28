import Foundation
import NOOPLogic
import Testing
@testable import NOOP

/// Only synthetic policy and isolated preferences. No Hub, Bluetooth client or Health store.
struct StrapTapTests {
    @Test @MainActor func scopesOptInToOnePeripheralAndLibrary() throws {
        let name = "NOOP.tap.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let device = UUID()
        let preferences = Preferences(defaults)
        let original = StrapTapSetting(preferences, device: device)
        let instant = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(original.take(instant, now: instant) == nil)
        original.select(.sync, now: instant)
        #expect(StrapTapSetting(preferences, device: UUID()).choice == nil)
        preferences.selectLibrary(UUID().uuidString)
        let restored = StrapTapSetting(preferences, device: device)
        #expect(restored.choice == nil)
        restored.select(.breathe, now: instant)
        let isolated = Preferences(defaults, isolated: true)
        #expect(StrapTapSetting(isolated, device: device).choice == nil)
        #expect(original.choice?.action == .sync)
        original.select(.off)
        #expect(original.choice == nil)
        #expect(restored.choice?.action == .breathe)
    }

    @Test @MainActor func rejectsDelayedDuplicateAndPreOptInGesturesAcrossReconnect() throws {
        let name = "NOOP.tap.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let device = UUID()
        let setting = StrapTapSetting(Preferences(defaults), device: device)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        setting.select(.moment, now: now.addingTimeInterval(-3))
        #expect(setting.take(now.addingTimeInterval(-3), now: now) == nil)
        #expect(setting.take(now.addingTimeInterval(1), now: now) == nil)
        #expect(setting.take(now, now: now)?.action == .moment)
        let reopened = StrapTapSetting(Preferences(defaults), device: device)
        #expect(reopened.take(now, now: now.addingTimeInterval(2)) == nil)
        let repeated = now.addingTimeInterval(2)
        #expect(reopened.take(repeated, now: repeated) == nil)
        let later = now.addingTimeInterval(6)
        #expect(reopened.take(later, now: later.addingTimeInterval(5)) == nil)
        #expect(reopened.take(later, now: later)?.action == .moment)
        reopened.select(.off)
        #expect(setting.choice == nil)
    }

    @Test @MainActor func switchingToBuzzDoesNotReplayATapOrShortenItsCooldown() throws {
        let name = "NOOP.tap.test.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let device = UUID()
        let setting = StrapTapSetting(Preferences(defaults), device: device)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        setting.select(.sync, now: now.addingTimeInterval(-1))
        let reserved = try #require(setting.take(now, now: now))
        setting.select(.buzz, now: now.addingTimeInterval(1))
        let reopened = StrapTapSetting(Preferences(defaults), device: device)
        #expect(reopened.choice != reserved)
        #expect(reopened.take(reserved.after, now: reserved.after) == nil)
        let next = now.addingTimeInterval(4)
        #expect(reopened.take(next, now: next)?.action == .buzz)
        #expect(setting.take(next, now: next) == nil)
        setting.select(.off)
        #expect(reopened.choice == nil)
    }

    @Test @MainActor func requiresContactAndLivePulseAwayFromWakeCues() throws {
        let clock = DayClock(try #require(TimeZone(secondsFromGMT: 0)))
        let now = try #require(clock.start("2026-12-27")).addingTimeInterval(7 * 3600)
        func accepts(_ alarms: [WakeSchedule] = [], worn: Bool? = true, age: Double = 2,
                     confirmed: Date? = nil, ring: Date? = nil) -> Bool {
            StrapTapSetting.available(event: now, now: now, activeSince: now.addingTimeInterval(-60),
                                      pulse: now.addingTimeInterval(-age), worn: worn, alarms: alarms,
                                      awaitingClear: false, confirmed: confirmed, lastRing: ring, clock: clock)
        }
        #expect(accepts())
        #expect(!accepts(worn: false))
        #expect(!accepts(worn: nil))
        #expect(!accepts(age: 11))
        #expect(!accepts(age: -1))
        #expect(!accepts(confirmed: now.addingTimeInterval(30)))
        #expect(!accepts(ring: now.addingTimeInterval(-90)))
        #expect(!accepts([WakeSchedule(minutes: 418)]))
        #expect(!accepts([WakeSchedule(minutes: 422)]))
        #expect(accepts([WakeSchedule(enabled: false, minutes: 420)]))
        #expect(accepts([WakeSchedule(minutes: 430)]))
        #expect(!accepts([WakeSchedule(minutes: 430), WakeSchedule(minutes: 445, mode: .sleepGoal)]))
    }

    @Test @MainActor func bufferedTapMustHaveBeenEligibleWhenItHappened() throws {
        let clock = DayClock(try #require(TimeZone(secondsFromGMT: 0)))
        let event = try #require(clock.start("2026-12-27")).addingTimeInterval(7 * 3600 + 5 * 60)
        let now = event.addingTimeInterval(4)
        func accepts(active: Double? = -1, pulse: Double = -2, clearing: Bool = false,
                     alarms: [WakeSchedule] = [], ring: Date? = nil, confirmed: Date? = nil) -> Bool {
            StrapTapSetting.available(event: event, now: now, activeSince: active.map { event.addingTimeInterval($0) },
                                      pulse: event.addingTimeInterval(pulse), worn: true, alarms: alarms,
                                      awaitingClear: clearing, confirmed: confirmed, lastRing: ring, clock: clock)
        }
        #expect(accepts())
        #expect(!accepts(active: nil))
        #expect(!accepts(active: 0))
        #expect(!accepts(active: 1))
        #expect(!accepts(pulse: 1))
        #expect(!accepts(clearing: true))
        #expect(!accepts(alarms: [WakeSchedule(minutes: 420)]))
        #expect(!accepts(ring: event.addingTimeInterval(-300)))
        #expect(!accepts(confirmed: event.addingTimeInterval(-300)))
        #expect(accepts(ring: event.addingTimeInterval(-301)))
        #expect(!accepts(confirmed: now.addingTimeInterval(300)))
    }
}
