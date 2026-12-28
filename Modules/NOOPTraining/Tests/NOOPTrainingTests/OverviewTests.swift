import Foundation
import Testing

@testable import NOOPTraining

@Test func scopedTrainingAggregatesUseCalendarDaysAndOnlyKnownScores() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10, hour: 18)))
    func workout(_ offset: Int, name: String, strain: Double?, kcal: Double?, lift: Bool = false) throws
        -> TrainingSummary
    {
        let date = try #require(calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: now)))
        var record = TrainingRecord(
            id: UUID(), title: name, sport: name, start: date, end: date.addingTimeInterval(600), isLift: lift)
        record.zoneTimes = [0, 0, 60, 40, 0, 0]
        record.strain = strain
        record.energyKcal = kcal
        return TrainingSummary(record)
    }
    let index = TrainingIndex(
        summaries: try [
            workout(1, name: "Run", strain: 12, kcal: 90),
            workout(0, name: "Lift", strain: nil, kcal: nil, lift: true),
            workout(0, name: "Run", strain: 10, kcal: 40),
            workout(0, name: "Run", strain: 4, kcal: 35),
            workout(-6, name: "Swim", strain: 10, kcal: 50),
            workout(-7, name: "Run", strain: 12, kcal: 30),
            workout(-91, name: "Run", strain: 0, kcal: 20),
        ])
    func report(_ range: HistoryRange, lift: Bool = false, query: String = "") -> HistoryOverview {
        HistoryOverview(index: index, range: range, liftOnly: lift, query: query, now: now, calendar: calendar)
    }
    let week = report(.week)
    #expect(week.workouts.count == 4)
    #expect(week.sports["Run"]?.count == 2)
    #expect(week.meanStrain == 8)
    #expect(week.zones[2] == 240)
    #expect(week.seconds == 2400)
    #expect(report(.all, lift: true).meanStrain == nil)
    let runs = report(.all, query: "run")
    #expect(runs.days.count == 91)
    #expect(runs.energy.count == 2)
    #expect(runs.energy[calendar.startOfDay(for: now)] == 75)
    #expect(runs.workouts.count == 4)
}
