import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOPInsights

struct OvernightPatternTests {
    let clock = DayClock(TimeZone(identifier: "America/New_York")!)
    var date: Date { clock.start("2026-11-02")! }
    func key(_ age: Int) -> String { clock.key(clock.shifted(date, by: -age)) }

    func night(_ age: Int, model: String = "2.0.4") -> DaySummary {
        var item = DaySummary(day: key(age), model: model, recovery: 80)
        item.totalSleepMin = 430
        item.restingHR = age < 2 ? 64 : 56
        item.hrv = age < 2 ? 40 : 60
        item.respiration = 14
        item.skinTemperatureDeviation = 0
        return item
    }

    func review(_ rows: [DaySummary], now: Date? = nil, reset: Date? = nil) -> OvernightPattern {
        OvernightPattern(rows: rows, date: date, clock: clock, reset: reset, now: now ?? date.addingTimeInterval(36_000))
    }

    @Test func heldOutDatesAndCalendarGaps() {
        var rows = (0...31).map { night($0) }
        rows[2].restingHR = 110
        rows[6].hrv = 248
        let pattern = review(rows.reversed())
        #expect(pattern.wakeKeys == "2026-11-01"..."2026-11-02")
        #expect(pattern.showOnToday)
        #expect(pattern.shifted == 2 && pattern.comparable == 4)
        #expect(pattern.signals.map(\.count) == [28,28,28,28])
        #expect(pattern.signals.map(\.center) == [56,60,14,0])
        #expect(rows[0].recovery == 80)
        #expect(!review(rows, now: clock.shifted(date, by: 1)).showOnToday)
        #expect(review(rows, now: clock.shifted(date, by: -1)).comparable == 0)
        #expect(!review(rows, reset: clock.shifted(date, by: -15)).corroborated)
        #expect(review(rows, reset: clock.shifted(date, by: -16)).corroborated)
    }

    @Test func missingAndStaleNightsCannotMasqueradeAsCurrent() {
        let rows = (0...30).map { night($0) }
        #expect(review([]).comparable == 0)
        #expect(review(rows.filter { $0.day != key(1) }).comparable == 0)
        #expect(review(rows.filter { $0.day != key(0) }).comparable == 0)
        let stale = review(Array(rows.prefix(2)) + Array(rows.suffix(16)))
        #expect(stale.signals.allSatisfy { $0.stale })
        #expect(!stale.corroborated && stale.comparable == 0)
        let repeated = Array(repeating: rows[10], count: 20)
        #expect(review(Array(rows.prefix(2)) + repeated).comparable == 0)
    }

    @Test func latestAndMeanMustBothCross() {
        var rows = (0...30).map { night($0) }
        rows[0].restingHR = 56
        rows[1].restingHR = 90
        #expect(!review(rows).corroborated)
        rows[0].restingHR = 64
        rows[1].restingHR = 54
        #expect(!review(rows).corroborated)
        rows[0].respiration = 18
        rows[1].respiration = 18
        #expect(review(rows).corroborated)
        rows[0].hrv = 60
        rows[0].skinTemperatureDeviation = 1
        rows[1].skinTemperatureDeviation = 1
        let comparison = review(rows)
        #expect(comparison.shifted == 2 && !comparison.corroborated)
    }

    @Test func imperfectSignalsDoNotBorrowTrustFromOtherFields() {
        var rows = (0...30).map { night($0) }
        for i in 3...17 { rows[i].hrv = nil }
        rows[0].skinTemperatureDeviation = 34
        rows[1].respiration = .nan
        let pattern = review(rows)
        #expect(pattern.comparable == 1 && pattern.shifted == 1)
        #expect(!pattern.corroborated)
        rows[0].totalSleepMin = 60
        #expect(review(rows).comparable == 0)
        rows[0].totalSleepMin = nil
        rows[0].metrics["wake"] = date.timeIntervalSince1970
        #expect(review(rows).comparable == 0)
        rows[0] = night(0, model: "import-csv")
        #expect(review(rows).comparable == 0)
        rows[0] = night(0, model: "noop3.0-candidate.3")
        rows[0].metrics["wake"] = date.addingTimeInterval(40_000).timeIntervalSince1970
        #expect(review(rows).comparable == 0)
    }

    @Test func journalUsesOnlyExplicitPositiveWakeDayAnswers() {
        let yes = JournalAnswer(yes: true)
        let pattern = review((0...30).map { night($0) })
        let entries = [
            JournalEntry(day: key(1), answers: ["Did you feel stressed?": yes, "Did you avoid alcohol?": yes]),
            JournalEntry(day: key(0), note: "sauna", answers: ["Did you feel stressed?": yes,
                "Did you drink any alcohol?": .init(yes: false), "noop.3/journal/tags": yes]),
            JournalEntry(day: key(2), answers: ["Did you feel sick or ill?": yes]),
            JournalEntry(day: key(-1), answers: ["Did you use a sauna?": yes])
        ]
        #expect(pattern.context(entries) == ["Stress"])
        #expect(pattern.context([]).isEmpty)
    }

    @Test func sourceScopeAndDismissedNights() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HealthStore(url: dir.appending(path: "patterns.sqlite"))
        let first = try await SourceSession.activate(.init(id: "A", model: "WHOOP 4"), in: store)
        for i in 0...30 { try await store.save(night(i), for: first.token) }
        let answer = JournalEntry(day: key(1), answers: ["Did you drink any alcohol?": .init(yes: true)])
        try await first.update(answer, replacing: JournalEntry(day: key(1)))
        let snapshot = try await InsightReader.load(first, through: date, clock: clock, reset: nil, now: date)
        let saved = try #require(snapshot.overnight)
        #expect(saved.corroborated)
        #expect(try await saved.journal(first) == ["Alcohol"])
        try await first.set(Data([1]), in: "sleep.dismissed", for: key(5))
        try await first.set(Data([1]), in: "sleep.dismissed", for: key(0))
        let hidden = try await InsightReader.load(first, through: date, clock: clock, reset: nil, now: date)
        #expect(hidden.overnight?.signals.first?.count == 27)
        #expect(hidden.overnight?.comparable == 0)
        #expect(hidden.current.summary?.recovery == 80)
        let other = try await SourceSession.activate(.init(id: "B", model: "WHOOP 5"), in: store)
        let blank = try await InsightReader.load(other, through: date, clock: clock, reset: nil, now: date)
        #expect(blank.overnight?.comparable == 0)
        await #expect(throws: StorageError.staleSource) { try await saved.journal(first) }
        await #expect(throws: StorageError.staleSource) { try await saved.journal(other) }
        #expect(!OvernightPattern.supports(.init(id: "apple-health", model: "WHOOP")))
        #expect(!OvernightPattern.supports(.init(id: "C", model: "WHOOP", kind: "import")))
    }
}
