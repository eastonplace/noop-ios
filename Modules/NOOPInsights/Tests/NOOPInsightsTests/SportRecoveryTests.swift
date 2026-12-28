import Foundation
import Testing
import NOOPLogic
import NOOPStorage
import NOOPPipeline
@testable import NOOPInsights

private let clock = DayClock(TimeZone(identifier: "America/New_York")!)
private let first = clock.start("2026-10-23")!

private func day(_ offset: Int) -> Date { clock.shifted(first, by: offset) }

private func history(_ last: Int, reset: Int? = nil, gaps: Set<Int> = []) -> InsightSnapshot {
    let days = (0...last).map { i in
        let key = clock.key(day(i))
        let score = DaySummary(day: key, model: "synthetic", recovery: gaps.contains(i) ? nil : Double(80 - i),
                               strain: Double(i * 4))
        return InsightDay(id: key, date: day(i), summary: score, report: nil, night: nil, body: .init())
    }
    return InsightSnapshot(days: days, clock: clock, baselineStart: reset.map(day))
}

private func workout(_ offset: Int, _ sport: String = "Run", origin: String = "noop",
                     overnight: Bool = false) -> StoredWorkout {
    let start = day(offset).addingTimeInterval(3600)
    let end = overnight ? day(offset + 1).addingTimeInterval(60) : start.addingTimeInterval(1800)
    return StoredWorkout(id: UUID(), start: start, end: end, sport: sport, origin: origin)
}

struct SportRecoveryTests {
    @Test func sameDayDuplicatesAndMixedSportsCountOnce() throws {
        let result = SportRecovery(data: history(12, gaps: [11]), workouts: [
            workout(7), workout(7, " RUN ", origin: "import.fit"), workout(8), workout(8, "Yoga"),
            workout(9), workout(10), workout(11, overnight: true), workout(12, "Cycle"), workout(13, "Cycle")
        ])
        #expect(result.groups.count == 2)
        let run = try #require(result.groups.first)
        #expect(run.id == "sport:run" && run.days == 4)
        #expect(run.pairs.map(\.id) == [day(7), day(9)])
        #expect(run.pairs.map(\.nextDay) == [day(8), day(10)])
        #expect(run.pairs.map(\.recovery) == [72, 70])
        #expect(run.pairs.first?.sources == "Import + NOOP")
        #expect(run.mean == nil)
        let mixed = try #require(result.groups.last)
        #expect(mixed.name == "Mixed sports" && mixed.days == 1 && mixed.pairs.count == 1)
        #expect(day(10).timeIntervalSince(day(9)) == 25 * 3600)
        #expect(result.reference.isEmpty)
    }

    @Test func excludesSevenDaysAfterAnySportAndRespectsReset() throws {
        let rows = [workout(0), workout(9), workout(20, "Yoga")]
        let result = SportRecovery(data: history(20), workouts: rows)
        #expect(result.reference == [72, 63, 62, 61])
        #expect(result.referenceMean == 64.5)
        let reset = SportRecovery(data: history(20, reset: 9), workouts: rows)
        #expect(reset.reference == [63, 62, 61] && reset.referenceMean == nil)
        #expect(reset.start == day(9) && reset.groups.first?.days == 1)
        let empty = SportRecovery(data: history(20, reset: 21), workouts: rows)
        #expect(empty.groups.isEmpty && empty.start == nil && empty.reference.isEmpty)
    }

    @Test func intensityUsesWholeDayStrainAndNeedsFourMorningsInEachGroup() throws {
        let rows = (0..<8).map { workout($0) }
        let all = SportRecovery(data: history(8), workouts: rows)
        let run = try #require(all.groups.first)
        #expect(run.mean == 75.5)
        let split = try #require(run.intensity(clock: clock))
        #expect(split.belowCount == 4 && split.upperCount == 4)
        #expect(split.belowMean == 77.5 && split.upperMean == 73.5)
        let fewer = SportRecovery(data: history(8, gaps: [4]), workouts: rows)
        #expect(fewer.groups.first?.intensity(clock: clock) == nil)
        #expect(fewer.groups.first?.mean != nil)
    }

    @Test func workoutQueryIsScopedToTheCurrentHistoryAndSkipsAttachments() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "SportTests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HealthStore(url: dir.appending(path: "fixture.sqlite"))
        let a = try await SourceSession.activate(.init(id: "A", model: "WHOOP 4"), in: store)
        var row = workout(2)
        row.payload = Data([0xde, 0xad])
        try await store.save(row, for: a.token)
        let recorded = try await SportRecovery.load(session: a, data: history(5))
        #expect(recorded.groups.first?.pairs.first?.recovery == 77)
        let b = try await SourceSession.activate(.init(id: "B", model: "WHOOP 5"), in: store)
        let isolated = try await SportRecovery.load(session: b, data: history(5))
        #expect(isolated.groups.isEmpty)
        await #expect(throws: (any Error).self) { _ = try await SportRecovery.load(session: a, data: history(5)) }
        await store.close()
    }
}
