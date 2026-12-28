import Foundation
import Testing
@testable import NOOPTraining

struct WeekPlanTests {
    var calendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    @Test func weeklyDraftRespectsLocalDaysTimeBudgetsAndConflicts() throws {
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2)))
        let routines = Routine.starter
        var draft = TrainingWeekPlan(weeks: 2, start: start)
        draft.days[0].routineID = routines[1].id
        draft.days[0].cardio = 20
        let plans = try #require(draft.build(calendar: calendar, routines: routines))
        #expect(plans.count == 14)
        #expect(plans[0].routineID == routines[1].id)
        #expect(plans[0].minutes == 45 && plans[1].minutes == 20)
        #expect(plans[6].sport == "Running" && plans[6].minutes == 60)
        #expect(plans[7].date.timeIntervalSince(start) == 7 * 86400 - 3600)
        #expect(plans.allSatisfy { !$0.remind && !$0.hasTime })
        var index = TrainingIndex(routines: routines)
        let saved = index.scheduleBlock(plans, calendar: calendar)
        #expect(saved)
        let duplicate = index.scheduleBlock(plans, calendar: calendar)
        #expect(!duplicate)
        let stored = try PropertyListDecoder().decode(TrainingIndex.self, from: PropertyListEncoder().encode(index))
        #expect(stored.plans == plans)
        draft.focus = .cardio
        #expect(draft.build(calendar: calendar, routines: [])?.count == 8)
        draft.focus = .lift
        #expect(draft.build(calendar: calendar, routines: routines)?.count == 6)
        #expect(draft.build(calendar: calendar, routines: []) == nil)
        draft.weeks = 0
        #expect(!draft.canSave)
    }

    @Test func anUnplannedLiftCountsOnceAndNeverUsesAnotherDayOrASport() throws {
        let day = Calendar.current.startOfDay(for: .now)
        let routines = Routine.starter
        var index = TrainingIndex(routines: routines)
        let tomorrow = try #require(Calendar.current.date(byAdding: .day, value: 1, to: day))
        index.plans = [
            TrainingPlan(date: tomorrow, title: "Next", remind: false, routineID: routines[0].id),
            TrainingPlan(date: day, title: "Run", remind: false, sport: "Running"),
            TrainingPlan(date: day, title: "Legs", remind: false, routineID: routines[2].id),
            TrainingPlan(date: day, title: "Upper", remind: false, routineID: routines[1].id)
        ]
        var record = TrainingRecord(id: UUID(), title: "Full", sport: "Strength", start: day,
                                    end: day.addingTimeInterval(2700), isLift: true)
        record.routineID = routines[0].id
        index.add(record, planID: nil)
        index.add(record, planID: nil)
        #expect(index.plans.map(\.completedID) == [nil, nil, record.id, nil])
        let game = TrainingRecord(id: UUID(), title: "Game", sport: "Pickleball", start: day, end: day.addingTimeInterval(1200))
        index.add(game, planID: nil)
        #expect(index.plans.map(\.completedID) == [nil, nil, record.id, nil])
        let treadmill = TrainingRecord(id: UUID(), title: "Indoor", sport: "Treadmill run", start: day, end: day.addingTimeInterval(900))
        index.add(treadmill, planID: nil)
        #expect(index.plans[1].completedID == treadmill.id)
    }

    @Test func startingTodayIncludesAlreadyFinishedLift() throws {
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 2)))
        var index = TrainingIndex(routines: Routine.starter)
        let record = TrainingRecord(id: UUID(), title: "Gym", sport: "Weightlifting", start: start, end: start.addingTimeInterval(1800))
        index.add(record, planID: nil)
        let plans = try #require(TrainingWeekPlan(start: start).build(calendar: calendar, routines: index.routines))
        let ok = index.scheduleBlock(plans, calendar: calendar)
        #expect(ok && index.plans.first?.completedID == record.id)
        #expect(index.plans.compactMap(\.completedID).count == 1)
    }
}
