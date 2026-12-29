import Foundation
import Testing
@testable import NOOPTraining

struct TrainingMonthTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }

    private func start(_ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2024, month: month, day: day, hour: hour))!
    }

    private func workout(_ date: Date, _ meters: Double = 2_000, _ duration: Double = 840,
                         sport: String = "Running", weight: Double? = nil, warmup: Bool = false) throws -> TrainingRecord {
        var row = TrainingRecord(id: UUID(), title: "Test", sport: sport, start: date,
                                 end: date.addingTimeInterval(duration), meters: meters, isLift: weight != nil)
        if let weight {
            row.sets = [try #require(TrainingSet.imported(exercise: "Bench press", kg: weight, reps: 8,
                                                         rpe: nil, warmup: warmup, at: date, note: ""))]
        }
        return row
    }

    @Test func monthCountsDoubleOnceAndKeepsStartDayAcrossMidnight() throws {
        var index = TrainingIndex()
        let entries = try [workout(start(1, 31, 23), 15000, 7200), workout(start(2, 1, 0)), workout(start(2, 1), 0, 1200,
                                    sport: "Strength", weight: 50), workout(start(2, 29, 23), 4000, 4200, sport: "Trail run"),
                           workout(start(3, 1, 0))]
        for row in entries { index.add(row, planID: nil) }
        let february = TrainingMonth(index, month: start(2, 17), calendar: calendar)
        #expect(february.days.count == 29)
        #expect(february.activeDays == 2)
        #expect(february.sessions.count == 3)
        #expect(february.days.first?.count == 2)
        #expect(february.days.last?.seconds == 4200)
        #expect(february.seconds == 6240)
        #expect(february.runs.count == 2)
        #expect(february.runMeters == 6000)
        #expect(february.volumeKg == 400)
        #expect(february.sports.first?.name == "Running")
        #expect(february.workouts(on: start(2, 1), calendar: calendar).count == 2)
        #expect(TrainingMonth.duration(february.seconds) == "1h 44m")
        #expect(TrainingMonth.duration(7199) == "2h")
        #expect(TrainingMonth.duration(10) == "<1m")
    }

    @Test func daylightSavingAndEmptyMonthsKeepEveryLocalDate() throws {
        var index = TrainingIndex()
        index.add(try workout(start(3, 11, 0)), planID: nil)
        let march = TrainingMonth(index, month: start(3, 23), calendar: calendar)
        #expect(march.days.count == 31)
        #expect(march.days[10].id == start(3, 11, 0))
        #expect(march.days[10].count == 1)
        #expect(march.days[10].id.timeIntervalSince(march.days[9].id) == 23 * 3600)
        let empty = TrainingMonth(index, month: start(4, 7), calendar: calendar)
        #expect(empty.sports.isEmpty && empty.runs.isEmpty && empty.activeDays == 0)
        #expect(empty.seconds == 0 && empty.volumeKg == 0)
    }

    @Test func bestsCompareCompletedDistanceExcludeWarmupsAndKeepFirstTie() async throws {
        var index = TrainingIndex()
        let longest = try workout(start(4, 1), 10_000, 5400)
        let fastest = try workout(start(4, 2), 3800, 1200)
        let first = try workout(start(4, 2), 0, sport: "Strength", weight: 65)
        let short = try workout(start(4, 5), 1100, 310)
        let rows = try [longest, fastest, first, short, workout(start(4, 6), 35000, 130, sport: "Cycling"),
                        workout(start(4, 3), 0, sport: "Strength", weight: 65),
                        workout(start(4, 8), 0, sport: "Strength", weight: 80, warmup: true),
                        workout(start(4, 16), 11000, 0)]
        for row in rows { index.add(row, planID: nil) }
        let bests = try await TrainingBests.load(index, units: Units(metric: false))
        #expect(bests.longest?.id == longest.id)
        #expect(bests.fastest?.id == fastest.id)
        #expect(bests.weights.map(\.workout) == [first.id])
        let km = try await TrainingBests.load(index, units: Units(metric: true))
        #expect(km.fastest?.id == short.id)
    }
}
