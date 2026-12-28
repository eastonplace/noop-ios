import Foundation
import Testing
@testable import NOOPLogic

struct WindDownTests {
    private let clock = DayClock(TimeZone(identifier: "America/New_York")!)

    private func reminder(_ settings: Personalization, morning: Date, need: Int? = nil) -> Date? {
        let previous = clock.shifted(morning, by: -1)
        let list = Schedule.routine(settings, now: previous, clock: clock, need: need)
        let id = "wind." + clock.key(morning)
        guard let entry = list.first(where: { $0.id == id }), case .once(let time) = entry.trigger else { return nil }
        return time
    }

    @Test func migratedOverridesAreVisibleWithoutEnablingNotificationsOrMovingAlarms() throws {
        let name = "NOOP.wind.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(try JSONEncoder().encode(["2": 480, "3": 0, "0": 360, "7": 1440]),
                     forKey: "windDown.perDayWakeMinutes")
        var settings = Personalization.previous(in: defaults)
        #expect(settings.windDownByWeekday == [2: 480, 3: 0])
        settings.alarms = [WakeSchedule(minutes: 400), WakeSchedule(minutes: 390, weekdays: [2]),
                           WakeSchedule(enabled: false, minutes: 360)]
        let alarms = Schedule.backup(settings.alarms)
        let monday = try #require(clock.start("2026-12-28"))
        let plan = try #require(Schedule.sleepPlan(settings, wakeDay: monday, clock: clock, need: 480))
        #expect(clock.minute(plan.wake) == 480)
        #expect(clock.minute(plan.bedtime) == 0)
        #expect(reminder(settings, morning: monday) == nil)
        settings.windDownByWeekday[2] = nil
        #expect(Schedule.wakeMinute(settings, weekday: 2) == 390)
        #expect(Schedule.wakeMinute(settings, weekday: 3) == 0)
        settings.windDownByWeekday.removeAll()
        #expect(Schedule.wakeMinute(settings, weekday: 3) == 400)
        #expect(Schedule.backup(settings.alarms) == alarms)
    }

    @Test func laterAlarmDoesNotDisplaceTomorrowsUsualWake() throws {
        var settings = Personalization()
        settings.alerts = AlertPreferences(enabled: [.windDown], quiet: QuietHours(enabled: false), wake: 435)
        settings.sleepGoal = 480
        settings.alarms = [WakeSchedule(minutes: 300, weekdays: [3])]
        settings.windDownByWeekday = [1: 600]
        let monday = try #require(clock.start("2026-12-28"))
        let plan = try #require(Schedule.sleepPlan(settings, wakeDay: monday, clock: clock, need: nil))
        #expect(clock.minute(plan.wake) == 435)
        #expect(clock.key(plan.bedtime) == "2026-12-27")
        #expect(clock.minute(plan.bedtime) == 23 * 60 + 15)
        #expect(reminder(settings, morning: monday) == plan.bedtime.addingTimeInterval(-1800))
        settings.alerts.quiet = QuietHours(start: 21 * 60, end: 7 * 60)
        let adjusted = try #require(reminder(settings, morning: monday))
        #expect(clock.key(adjusted) == "2026-12-27")
        #expect(clock.minute(adjusted) == 20 * 60 + 55)
    }

    @Test func missingOrRepeatedWakeMinuteUsesFirstAvailableLocalTime() throws {
        var settings = Personalization()
        let spring = try #require(clock.start("2026-03-08"))
        settings.windDownByWeekday[1] = 150
        let skipped = try #require(Schedule.sleepPlan(settings, wakeDay: spring, clock: clock, need: 480))
        #expect(clock.minute(skipped.wake) == 180)
        let fall = try #require(clock.start("2026-11-01"))
        settings.windDownByWeekday[1] = 90
        let repeated = try #require(Schedule.sleepPlan(settings, wakeDay: fall, clock: clock, need: 480))
        #expect(repeated.wake.timeIntervalSince(fall) == 90 * 60)
    }

    @Test func nextMorningKeepsElapsedSleepTimeAcrossBothClockChanges() throws {
        var settings = Personalization()
        settings.alerts = AlertPreferences(enabled: [.windDown], quiet: QuietHours(enabled: false))
        settings.windDownByWeekday[1] = 420
        for (key, bedtime) in [("2026-03-08", 22), ("2026-11-01", 0)] {
            let morning = try #require(clock.start(key))
            let plan = try #require(Schedule.sleepPlan(settings, wakeDay: morning, clock: clock, need: 480))
            #expect(clock.minute(plan.wake) == 420)
            #expect(clock.minute(plan.bedtime) == bedtime * 60)
            #expect(plan.wake.timeIntervalSince(plan.bedtime) == 8 * 3600)
            #expect(reminder(settings, morning: morning, need: 480) == plan.bedtime.addingTimeInterval(-1800))
        }
    }
}

extension WindDownTests {
    @Test func onlyNextWakeUsesTodaysEstimateAcrossClockChanges() throws {
        var settings = Personalization()
        settings.alerts = AlertPreferences(enabled: [.windDown], quiet: QuietHours(enabled: false), wake: 420)
        settings.sleepGoal = 480
        for key in ["2026-03-08", "2026-11-01"] {
            let tomorrow = try #require(clock.start(key))
            let now = clock.shifted(tomorrow, by: -1)
            let reminders = Schedule.routine(settings, now: now, clock: clock, need: 535)
            for offset in 1...8 {
                let date = clock.shifted(now, by: offset)
                let item = try #require(reminders.first { $0.id == "wind." + clock.key(date) })
                guard case .once(let at) = item.trigger else { Issue.record("Expected a dated reminder"); return }
                let wake = try #require(clock.occurrence(420, on: date))
                let minutes = (offset == 1 ? 535 : settings.sleepGoal) + settings.alerts.windDownLead
                #expect(wake.timeIntervalSince(at) == Double(minutes * 60))
            }
        }
    }
}
