import Foundation
import NOOPMetrics
import Testing
@testable import NOOPTraining

private func historyRecord(_ title: String, _ sport: String, _ secondsAgo: Double, meters: Double = 0) -> TrainingRecord {
    let start = noon.addingTimeInterval(-secondsAgo)
    return TrainingRecord(id: UUID(), title: title, sport: sport, start: start,
                          end: start.addingTimeInterval(600), meters: meters)
}

@Test func historyExactSportDoesNotUseWorkoutNamesOrPartialMatches() throws {
    let local = historyRecord("Easy day", "Running", 600, meters: 1609.344)
    let imported = historyRecord("Laps", "Running", 1500, meters: 1000)
    let other = historyRecord("Running group", "Cycling", 2400, meters: 9000)
    let trail = historyRecord("Hill", "Trail Running", 3600, meters: 250)
    let index = TrainingIndex(summaries: [local, imported, other, trail].map(TrainingSummary.init),
                              imported: [imported.id: 0, other.id: 0])
    func filtered(_ source: HistoryOverview.Source, _ query: String = "") -> HistoryOverview {
        HistoryOverview(index: index, range: .all, liftOnly: false, query: query, now: noon, calendar: .current,
                        sport: "Running", source: source)
    }
    let all = filtered(.all)
    #expect(all.workouts.map(\.id) == [local.id, imported.id])
    #expect(all.sports.count == 1 && all.sports["Running"]?.meters == 2609.344)
    #expect(all.availableSports == ["Cycling", "Running", "Trail Running"])
    #expect(filtered(.all, "  EASY ").workouts.map(\.id) == [local.id])
    #expect(filtered(.imported, "Easy").workouts.isEmpty)
    let metric = Units(metric: true), imperial = Units(metric: false)
    let miles = try #require(filtered(.local).sports["Running"])
    let km = try #require(filtered(.imported).sports["Running"])
    let one = 1.0.formatted(.number.precision(.fractionLength(2)))
    #expect(miles.count == 1 && miles.distance(imperial) == one + " mi")
    #expect(km.count == 1 && km.distance(metric) == one + " km")
    #expect(HistoryOverview.Sport().distance(metric) == nil)
}

@Test func historyRecoveryUsesOnlyMatchingSessionsInTheLastNinetyCalendarDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let cutoff = try #require(calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: noon)))
    let age = noon.timeIntervalSince(cutoff)
    let records = [historyRecord("Ride", "Cycling", 600), historyRecord("Edge", "Running", age),
                   historyRecord("Older", "Running", age + 1)]
    let data = HistoryOverview(index: TrainingIndex(summaries: records.map(TrainingSummary.init)), range: .all,
                               liftOnly: false, query: "", now: noon, calendar: calendar, sport: "Running")
    #expect(data.workouts.count == 2)
    #expect(data.recoveryCandidates.map(\.id) == [records[1].id])
}

@MainActor @Test func historyRecoveryKeepsRealRisesAndGapsWithoutBackfillingOrReadingAcrossSources() async throws {
    let run = historyRecord("Easy day", "Running", 1800)
    let silent = historyRecord("No sensor", "Walking", 3600)
    let first = run.start
    let active = (0..<600).map { MetricSample(at: first.addingTimeInterval(Double($0)), heartRate: 150) }
    let one = (659...661).map { MetricSample(at: first.addingTimeInterval(Double($0)), heartRate: 109) }
    let five = (899...901).map { MetricSample(at: first.addingTimeInterval(Double($0)), heartRate: 154) }
    let report = MetricsEngine.workout(samples: active + one + five, periods: [DateInterval(start: first, end: run.end)],
                                       profile: AthleteProfile(maximumHR: 190))
    let missing = MetricsEngine.workout(samples: [], periods: [], profile: AthleteProfile())
    let disk = Fixture(), model = TrainingModel()
    model.configure(load: { await disk.read($0) }, save: { try await disk.put($0, $1) },
                    publish: { _ in }, complete: { _ in }, legacyWorkouts: { [run, silent] },
                    analyze: { $0.id == run.id ? report : missing })
    await model.restore()
    let page = HistoryRecovery.Page(model.index.summaries[...], offset: 0,
                                    source: model.configurationID, maximumHR: model.maximumHR)
    let result = try await HistoryRecovery.load(page, model: model)
    #expect(result.entries.map(\.id) == [run.id])
    #expect(result.unavailable == 0)
    let pulse = try #require(result.entries.first?.pulse)
    #expect(pulse.after1Minute == 41 && pulse.after2Minutes == nil && pulse.after5Minutes == -4)
    model.reset()
    await #expect(throws: CancellationError.self) { try await HistoryRecovery.load(page, model: model) }
}

@Test func historyRecoveryPagesDoNotOverlapWhenTheFilteredSliceStartsMidArray() {
    let rows = (0..<24).map { TrainingSummary(historyRecord("Run", "Running", Double($0) * 3600)) }.dropFirst(3)
    let id = UUID()
    let first = HistoryRecovery.Page(rows, offset: 0, source: id, maximumHR: 190)
    let next = HistoryRecovery.Page(rows, offset: HistoryRecovery.Page.size, source: id, maximumHR: 190)
    #expect(first.workouts.count == HistoryRecovery.Page.size)
    #expect(first.workouts.map(\.id) + next.workouts.map(\.id) == rows.map(\.id))
}
