import Foundation
import Testing
@testable import NOOPTraining

struct WeekBalanceTests {
    @Test func pastPlansAloneDoNotCountAsRecordedWorkouts() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 1)))
        let now = try #require(calendar.date(byAdding: .day, value: 2, to: start))
        let skipped = TrainingPlan(date: start, title: "Run", remind: false, sport: "Running", calendar: calendar)
        let later = TrainingPlan(date: now, title: "Lift", remind: false, calendar: calendar)
        let week = WeekBalance(start: start, records: [], plans: [skipped, later],
                               active: nil, calendar: calendar, now: now)
        #expect(week.unloggedDays == 2)
        #expect(week.days[start]?.pending == true)
        #expect(week.workouts == 0)
        #expect(week.completed == 0 && week.scheduled == 2)
        let hidden = WeekBalance(start: start, records: [], plans: [], active: nil, calendar: calendar, now: now)
        #expect(hidden.unloggedDays == week.unloggedDays)
    }

    @Test func durationAndDistanceUseCivilWeekAndOnlyMatchedPlansAdvance() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 8)))
        let next = try #require(calendar.date(byAdding: .day, value: 7, to: start))
        #expect(next.timeIntervalSince(start) == 7 * 86400 - 3600)
        func record(_ sport: String, _ minutes: Int, _ meters: Double, at date: Date) -> TrainingSummary {
            TrainingSummary(TrainingRecord(id: UUID(), title: sport, sport: sport, start: date,
                end: date.addingTimeInterval(Double(minutes * 60)), meters: meters))
        }
        let lift = record("Weightlifting", 45, 0, at: start)
        let records = [lift, record("Treadmill run", 20, 3700, at: start),
                       record("Cycling", 55, 20000, at: start.addingTimeInterval(86400)),
                       record("Yoga", 15, 0, at: next.addingTimeInterval(-3600)),
                       record("Run", 40, 6000, at: next)]
        var matched = TrainingPlan(date: start, title: "Legs", remind: false, routineID: UUID(),
                                   completedID: lift.id, calendar: calendar)
        matched.minutes = 50
        let pending = TrainingPlan(date: start, title: "Run", remind: false, sport: "Running", calendar: calendar)
        let outside = TrainingPlan(date: next, title: "Run", remind: false, sport: "Running", calendar: calendar)
        let week = WeekBalance(start: start, records: records[...], plans: [matched, pending, outside],
                              active: nil, calendar: calendar, now: next)
        #expect(week.workouts == 4)
        #expect(week.days[start]?.logged == [.lift, .cardio])
        #expect(week.days[start]?.pending == true)
        #expect(week.seconds == [.lift: 2700, .cardio: 4500, .other: 900])
        #expect(week.minutesPlanned[.lift] == 50)
        #expect(week.completed == 1 && week.scheduled == 2)
        #expect(week.runMeters == 3700 && week.meters == 23700)
        #expect(week.unloggedDays == 4)
        let active = WeekBalance(start: start, records: records[...], plans: [pending],
                                 active: pending.id, calendar: calendar, now: start)
        #expect(active.days[start]?.pending == false && active.completed == 0)
        #expect(active.unloggedDays == 0)
        let hidden = WeekBalance(start: start, records: records[...], plans: [], active: nil, calendar: calendar)
        #expect(hidden.scheduled == 0 && hidden.minutesPlanned.isEmpty && hidden.seconds == week.seconds)
    }
}
