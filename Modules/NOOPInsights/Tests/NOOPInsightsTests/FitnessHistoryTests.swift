import Foundation
import NOOPLogic
import NOOPStorage
import NOOPPipeline
import Testing
@testable import NOOPInsights

@Test func separateAgeAndOxygenDaysKeepMissingMonthsEmpty() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let db = try HealthStore(url: root.appending(path: "fitness.sqlite"))
    let source = try await SourceSession.activate(.init(id: "one", model: "WHOOP 5"), in: db)
    let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    let end = try #require(clock.start("2026-11-22"))
    for offset in [-90, -30, -12, -4, -2, 0, 1] {
        let key = clock.key(clock.shifted(end, by: offset))
        var value = DaySummary(day: key, model: "2.0.4", strain: 50, strainVersion: 2)
        if offset == -4 { value.metrics["vo2max_est"] = 47.6 }
        else if offset == -2 { value.metrics["vo2max_est"] = 190 }
        else { value.metrics["fitness_age"] = offset == -30 ? 28.2 : 27.1 }
        value.payload = Data([1, 2])
        try await db.save(value, for: source.token)
    }
    let window = try await FitnessHistory.read(source, through: end, clock: clock)
    #expect(window.days.count == 90)
    #expect(window.days.filter { $0.id == "2026-11-01" }.count == 1)
    #expect(window.lastAge == 89 && window.lastOxygen == 85)
    #expect(window.oxygenBand == nil)
    #expect(window.oxygen[89] == nil)
    #expect(window.age[85] == nil)
    #expect(window.inputs(through: 89).count == 7)
    #expect(window.inputs(through: 89).last?.id == "2026-11-21")
    let delta = try #require(window.change(window.age, at: 89))
    #expect(abs(delta + 1.1) < 0.001)
    #expect(window.change(window.oxygen, at: 85) == nil)
    #expect(window.change(window.age, at: -1) == nil)
    #expect(window.change(window.age, at: Int.min) == nil)
    #expect(window.change(window.age, at: Int.max) == nil)
    let full = try await InsightReader.load(source, through: end, clock: clock, reset: nil)
    #expect(full.days.map(\.oxygenCapacity) == window.oxygen)
    #expect(full.days.map(\.estimatedAge) == window.age)
    let next = try await SourceSession.activate(.init(id: "two", model: "WHOOP 4"), in: db)
    let empty = try await FitnessHistory.read(next, through: end, clock: clock)
    #expect(empty.lastAge == nil && empty.lastOxygen == nil)
    await #expect(throws: StorageError.staleSource) {
        try await FitnessHistory.read(source, through: end, clock: clock)
    }
    await db.close()
}

@Test func fitnessRejectsInvalidProfileOutputsWrongReportDayAndInvalidInputs() throws {
    let clock = DayClock(.gmt)
    let end = try #require(clock.start("2026-03-08"))
    let key = clock.key(end)
    var summary = DaySummary(day: key, model: "noop3", timeZoneID: "GMT", strain: 72, strainVersion: 2)
    summary.restingHR = 29
    func make(_ source: DaySummary, _ day: Date, model: String = "noop3") throws -> InsightDay {
        let raw = """
        {"day":\(day.timeIntervalSinceReferenceDate),"modelID":"\(model)",
        "fitness":{"age":26,"estimatedVO2Max":54.1,"restingHRYears":-1,"activityYears":-2,"coveredDays":7}}
        """
        let report = try JSONDecoder().decode(InsightReport.self, from: Data(raw.utf8))
        return InsightDay(id: key, date: end, summary: source, report: report, night: nil, body: BodyLog())
    }
    let correct = try make(summary, end)
    #expect(correct.estimatedAge == 26 && correct.oxygenCapacity == 54.1)
    #expect(FitnessHistory.eligible(correct, .restingHR) == nil)
    #expect(FitnessHistory.eligible(correct, .strain) != nil)
    #expect(try make(summary, end, model: "wrong").estimatedAge == nil)
    #expect(try make(summary, clock.shifted(end, by: 1)).oxygenCapacity == nil)
    summary.metrics["reviewedHistory"] = 1
    summary.restingHR = 55
    let historical = try make(summary, end)
    #expect(FitnessHistory.eligible(historical, .restingHR) == nil)
    #expect(FitnessHistory.eligible(historical, .strain) == nil)
    summary.metrics = ["fitness_age": 81, "vo2max_est": -2]
    let invalid = InsightDay(id: key, date: end, summary: summary, report: nil, night: nil, body: BodyLog())
    #expect(invalid.estimatedAge == nil && invalid.oxygenCapacity == nil)
}

@Test func oxygenBandUsesOnlyAvailablePersonalEstimates() throws {
    let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    let end = try #require(clock.start("2026-03-20"))
    let days: [InsightDay] = (0...30).map { i in
        let date = clock.shifted(end, by: i - 30)
        var row = DaySummary(day: clock.key(date), model: "2.0.4")
        if i.isMultiple(of: 3) { row.metrics["vo2max_est"] = 45 + Double(i / 3) }
        return InsightDay(id: row.day, date: date, summary: row, report: nil, night: nil, body: BodyLog())
    }
    let history = FitnessHistory(days: days, clock: clock)
    let band = try #require(history.oxygenBand)
    #expect(band.count == 11)
    #expect(band.lower == 46 && band.upper == 54)
    #expect(history.change(history.oxygen, at: 30) == 10)
    #expect(history.change(history.oxygen, at: 29) == nil)
}
