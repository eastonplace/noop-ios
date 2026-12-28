import Foundation
import Testing
@_spi(Coach) @testable import NOOPTraining

private func review(_ title: String) -> ReviewedRoutine {
    ReviewedRoutine(title: title, movements: ReviewedRoutine.catalog(named: ["Push-up", "Dumbbell hammer curl"]).values.map(ReviewedRoutine.Exercise.init))
}

@MainActor @Test func reviewedPlanCommitsOnceAndRejectsConflicts() async throws {
    let model = TrainingModel(), disk = Fixture()
    disk.connect(model)
    await model.restore()
    let today = Calendar.current.startOfDay(for: .now)
    let next = try #require(Calendar.current.date(byAdding: .day, value: 1, to: today))
    let previous = try #require(Calendar.current.date(byAdding: .day, value: -1, to: today))
    let days = [review("Push 1"), review("Pull 2")]
    let source = model.reviewID
    func save(_ drafts: [ReviewedRoutine], _ dates: [Date]?) async -> Bool {
        await model.saveReviewed(drafts, dates: dates, sets: 2, reps: "6", restSeconds: 120,
                                 mode: "Strength", source: source)
    }
    let initial = model.index
    for dates in [[previous, today], [today, today], [next, today], [today], [today, next.addingTimeInterval(5)]] {
        #expect(!(await save(days, dates)))
    }
    #expect(!(await save([days[0], review(" PUSH 1 ")], nil)))
    #expect(!(await save([days[0], days[0]], nil)))
    let task = Task { @MainActor in await save(days, [today, next]) }
    task.cancel()
    #expect(!(await task.value))
    await disk.fail(TrainingPersistence.indexKey)
    #expect(!(await save(days, [today, next])))
    #expect(model.index == initial)
    await disk.fail(nil)
    #expect(await save(days, [today, next]))
    let saved = model.index
    #expect(model.scheduled.map(\.date) == [today, next])
    #expect(model.scheduled.map(\.routineID) == days.map { Optional($0.id) })
    #expect(model.scheduled.allSatisfy { !$0.remind })
    #expect(saved.routines.last?.mode == "Strength")
    #expect(saved.routines.last?.items.first?.sets == 2)
    #expect(!(await save([review("New")], [next])))
    #expect(!(await save(days, nil)))
    #expect(model.index == saved)
    disk.connect(model)
    await model.restore()
    #expect(model.index == saved)
    #expect(!(await save([review("Stale")], nil)))
    #expect(model.index == saved)
}
