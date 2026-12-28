import Testing
@testable import NOOPTraining

@MainActor @Test func quickLiftSelectionOpensReviewWithoutStartingOrSaving() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    let before = await disk.files
    let request = QuickLiftRequest(id: model.configurationID)
    let move = Movement(name: "Row", muscle: "Back", equipment: "Cable")
    request.review(move, in: model)
    guard case .setup(let launch) = model.screen else {
        Issue.record("Expected setup before lifting")
        return
    }
    #expect(model.isPresented && !model.isActive && model.live == nil)
    #expect(launch.sport == "Strength" && !launch.gps && launch.plan == nil)
    let routine = try #require(launch.routine)
    #expect(routine.name == "Quick Lift")
    #expect(routine.items.map(\.move) == [move])
    #expect(routine.items.first?.restSeconds == model.index.restSeconds)
    model.minimize()
    #expect(await disk.files == before)
}

@MainActor @Test func staleQuickLiftCannotReplaceAnotherSourceOrWorkout() async throws {
    let model = TrainingModel()
    Fixture().connect(model)
    await model.restore()
    let old = QuickLiftRequest(id: model.configurationID)
    let move = Movement(name: "Row", muscle: "Back", equipment: "Cable")
    Fixture().connect(model)
    await model.restore()
    #expect(model.isReady)
    old.review(move, in: model)
    #expect(!model.isPresented)
    let current = QuickLiftRequest(id: model.configurationID)
    model.openSession()
    current.review(move, in: model)
    guard case .setup(let launch) = model.screen else {
        Issue.record("Expected original workout setup")
        return
    }
    #expect(launch.routine == nil)
    await model.start(launch, at: noon)
    let id = try #require(model.live?.id)
    model.minimize()
    current.review(move, in: model)
    #expect(!model.isPresented && model.live?.id == id)
}
