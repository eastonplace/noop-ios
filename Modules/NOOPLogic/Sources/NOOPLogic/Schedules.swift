import Foundation

public struct Reminder: Equatable, Hashable, Identifiable, Sendable {
    public enum Trigger: Equatable, Hashable, Sendable {
        case repeating(weekday: Int?, minute: Int)
        case once(Date)
    }
    public let id: String
    public let trigger: Trigger
    public let title, message, destination: String
    public let backup: Bool

    public init(id: String, trigger: Trigger, title: String, message: String, destination: String, backup: Bool = false) {
        self.id = id
        self.trigger = trigger
        self.title = title
        self.message = message
        self.destination = destination
        self.backup = backup
    }
}

public enum Schedule {
    /// Recurring calendar alarms keep their wall-clock time across daylight saving transitions.
    public static func backup(_ entries: [WakeSchedule]) -> [Reminder] {
        let enabled = entries.filter { $0.valid && $0.enabled }
        var byMinute: [Int: Set<Int>] = [:]
        for alarm in enabled {
            byMinute[alarm.minutes, default: []].formUnion(alarm.weekdays.isEmpty ? Set(1...7) : alarm.weekdays)
        }
        var result = [Reminder]()
        for minute in byMinute.keys.sorted() {
            let days = byMinute[minute, default: []]
            for weekday: Int? in days.count == 7 ? [nil] : days.sorted().map(Optional.some) {
                let id = "wake.\(weekday ?? 0).\(minute)"
                result.append(Reminder(id: id, trigger: .repeating(weekday: weekday, minute: minute),
                                       title: "Wake alarm", message: "It’s time to wake up.", destination: "noop://alarms", backup: true))
            }
        }
        return result
    }

    /// The weekday identifies the morning, even when the reminder falls on the previous date.
    /// These preferences never rewrite a wrist alarm or its phone backup.
    public static func wakeMinute(_ settings: Personalization, weekday: Int) -> Int {
        if let custom = settings.windDownByWeekday[weekday], (0..<1440).contains(custom) { return custom }
        return settings.alarms.lazy.filter {
            $0.enabled && $0.valid && ($0.weekdays.isEmpty || $0.weekdays.contains(weekday))
        }.map(\.minutes).min() ?? settings.alerts.wake
    }

    public static func sleepPlan(_ settings: Personalization, wakeDay: Date, clock: DayClock,
                                 need: Int?) -> (wake: Date, bedtime: Date)? {
        let weekday = clock.calendar.component(.weekday, from: wakeDay)
        let minute = wakeMinute(settings, weekday: weekday)
        guard let wake = clock.occurrence(minute, on: wakeDay),
              clock.calendar.isDate(wake, inSameDayAs: wakeDay) else { return nil }
        let duration = min(840, max(180, need ?? settings.sleepGoal))
        // Subtract actual elapsed minutes across a daylight-saving transition.
        return (wake, wake.addingTimeInterval(-Double(duration) * 60))
    }

    public static func routine(_ settings: Personalization, now: Date, clock: DayClock,
                               need: Int?, journalDone: Bool = false) -> [Reminder] {
        let prefs = settings.alerts
        var result = [Reminder]()
        let today = clock.start(of: now)
        for offset in 0...8 {
            let date = clock.shifted(today, by: offset)
            let day = clock.key(date)
            let weekday = clock.calendar.component(.weekday, from: date)
            if prefs.enabled.contains(.windDown),
               // Today's load only informs tomorrow's wake. Later nights,
               // and a late wake still pending today, use the configured goal.
               let plan = sleepPlan(settings, wakeDay: date, clock: clock, need: offset == 1 ? need : nil) {
                let requested = plan.bedtime.addingTimeInterval(-Double(prefs.windDownLead) * 60)
                var time = requested
                // For an evening reminder inside quiet hours, offer it before quiet time starts.
                if prefs.quiet.contains(clock.minute(time)) {
                    var anchor = clock.start(of: time)
                    if clock.minute(time) < prefs.quiet.start { anchor = clock.shifted(anchor, by: -1) }
                    if let start = clock.occurrence(prefs.quiet.start, on: anchor) { time = start.addingTimeInterval(-300) }
                }
                if time > now, requested.timeIntervalSince(time) <= 3 * 3600,
                   !prefs.quiet.contains(clock.minute(time)) {
                    result.append(Reminder(id: "wind.\(day)", trigger: .once(time), title: "Wind down",
                                           message: "Start getting ready for bed.", destination: "noop://sleep"))
                }
            }
            if settings.features.journal, prefs.enabled.contains(.journal), (!journalDone || offset > 0),
               prefs.journalDays.isEmpty || prefs.journalDays.contains(weekday),
               !prefs.quiet.contains(prefs.journalTime), let time = clock.occurrence(prefs.journalTime, on: date), time > now {
                result.append(Reminder(id: "journal.\(day)", trigger: .once(time), title: "Journal",
                                       message: "How was your day?", destination: "noop://journal/\(day)"))
            }
            if prefs.enabled.contains(.weekly), weekday == prefs.weeklyDay,
               !prefs.quiet.contains(prefs.weeklyTime), let time = clock.occurrence(prefs.weeklyTime, on: date), time > now {
                result.append(Reminder(id: "week.\(day)", trigger: .once(time), title: "Weekly review",
                                       message: "Look back at your week in Trends.", destination: "noop://trends"))
            }
        }
        return result
    }
}
