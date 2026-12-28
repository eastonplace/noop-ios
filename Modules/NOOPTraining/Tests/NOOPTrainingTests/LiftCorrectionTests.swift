import Foundation
import Testing

@testable import NOOPTraining

private extension Fixture {
    @MainActor func editable(_ model: TrainingModel, legacy: [TrainingRecord] = []) {
        model.configure(
            load: { await self.read($0) }, save: { try await self.put($0, $1) },
            publish: { _ in }, complete: { try await self.complete($0) }, legacyWorkouts: { legacy },
            enrich: { row in
                var result = await self.enrich(row)
                result.strain = row.volumeKg / 100
                return result
            },
            correct: { try await self.replace($0, $1, $2, $3) })
    }

    func replace(_ record: TrainingRecord, _ payload: Data, _ timeline: Data, _ changes: [String: Data?]) throws {
        let key = TrainingPersistence.recordKey(record.id)
        guard let prior = delivered[record.id], try PropertyListDecoder().decode(TrainingRecord.self, from: payload) == prior,
            files[key] == payload, files[TrainingPersistence.indexKey] == timeline, !failCompletion,
            changes.count == 2, let replacement = changes[key] ?? nil,
            try PropertyListDecoder().decode(TrainingRecord.self, from: replacement) == record
        else { throw TrainingProblem.stale }
        for (path, value) in changes { files[path] = value }
        delivered[record.id] = record
    }

    @MainActor func savedLift(in model: TrainingModel) async throws -> LiftCorrection {
        editable(model)
        await model.restore()
        let move = Movement(name: "Row", muscle: "Back", equipment: "Cable")
        let routine = Routine(name: "Pull", items: [Prescription(move: move)])
        let plan = TrainingPlan(id: UUID(), date: noon, title: routine.name, remind: true, routineID: routine.id)
        _ = await model.editIndex { $0.plans = [plan] }
        await model.start(TrainingLaunch(sport: "Strength", gps: false, routine: routine, plan: plan), at: noon)
        let id = try #require(model.live?.id)
        let set = TrainingSet(movement: move, kg: 25.123, reps: 8, rpe: 9, warmup: false, at: plus(25), note: "Slow")
        model.changeSession { $0.add(set, at: plus(25)) }
        model.apply(.pause, id: id, at: plus(90))
        await model.finish(title: "Pull", note: "Morning", effort: 5)
        let saved = try await model.record(id)
        model.showDetail(saved)
        return LiftCorrection(saved, source: model.configurationID, units: Units(metric: true), locale: Locale(identifier: "de_DE"))
    }
}

@MainActor @Test func liftChangesReplaceHistoryProgressAndLoadTogetherWithoutRepublishing() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    var draft = try await disk.savedLift(in: model)
    let prior = draft.original
    let set = try #require(prior.sets.first)
    #expect(model.canCorrect(prior))
    #expect(model.previousPerformance(for: set.exerciseID)?.weightKg == 25.123)
    draft.effort = 8
    draft.note = "Adjusted"
    draft.title = " Pull day "
    draft.rows[0].warmup = true
    try draft.add(after: set.id)
    draft.rows[1].warmup = false
    draft.rows[1].input = LiftInput(weight: "50,5", repetitions: "4")
    draft.rows[1].rpe = 7
    #expect(draft.labels[set.id] == "Warmup")
    #expect(draft.labels[draft.rows[1].id] == "Set 1")
    try await model.correctLift(draft)
    let saved = try await model.record(prior.id)
    #expect(saved.title == "Pull day" && saved.effort == 8 && saved.note == "Adjusted")
    #expect(saved.start == prior.start && saved.end == prior.end && saved.workingPeriods == prior.workingPeriods)
    #expect(saved.sets[0].weightKg == set.weightKg && saved.sets[0].note == "Slow" && saved.sets[0].id == set.id)
    #expect(saved.sets[1].id != set.id && saved.sets[1].weightKg == 50.5 && saved.sets[1].rpe == 7)
    #expect(model.index.summaries.count == 1 && model.index.summaries.first?.strain == saved.volumeKg / 100)
    #expect(model.index.plans.first?.completedID == prior.id)
    #expect(model.previousPerformance(for: set.exerciseID)?.weightKg == 50.5)
    #expect(model.index.progress(set.exerciseID).first?.setCount == 1)
    #expect(await disk.completions == 1)
    #expect(await disk.delivered[prior.id] == saved)
    guard case .detail(let visible) = model.screen else { Issue.record("Missing refreshed detail"); return }
    #expect(visible == saved)
    let reopened = TrainingModel()
    disk.editable(reopened)
    await reopened.restore()
    #expect(try await reopened.record(prior.id) == saved)
    #expect(reopened.index == model.index)
}

@MainActor @Test func correctionRefusesFailedStaleOrImportedWrites() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    var draft = try await disk.savedLift(in: model)
    draft.effort = nil
    let original = draft.original
    let before = await disk.files
    await disk.completeFailure(true)
    await #expect(throws: TrainingProblem.self) { try await model.correctLift(draft) }
    #expect(await disk.files == before)
    #expect(!model.busy)
    await disk.completeFailure(false)
    try await model.correctLift(draft)
    #expect(await disk.scoreCount == 1)
    let corrected = try await model.record(original.id)
    #expect(corrected.effort == nil && corrected.strain == original.strain)
    await #expect(throws: TrainingProblem.self) { try await model.correctLift(draft) }
    disk.editable(model)
    await model.restore()
    await model.openDetail(original.id)
    var stale = LiftCorrection(corrected, source: draft.source, units: model.units)
    stale.title = "Wrong source"
    await #expect(throws: TrainingProblem.self) { try await model.correctLift(stale) }
    var raced = LiftCorrection(corrected, source: model.configurationID, units: model.units)
    raced.title = "Stale"
    var changed = model.index
    changed.restSeconds = 65
    try await disk.put(TrainingPersistence.indexKey, PropertyListEncoder().encode(changed))
    await #expect(throws: TrainingProblem.self) { try await model.correctLift(raced) }
    #expect(await disk.delivered[original.id] == corrected)
    let imported = Fixture()
    imported.editable(model, legacy: [original])
    await model.restore()
    await model.openDetail(original.id)
    #expect(!model.canCorrect(original))
    var blocked = LiftCorrection(original, source: model.configurationID, units: model.units)
    blocked.effort = 10
    await #expect(throws: TrainingProblem.self) { try await model.correctLift(blocked) }
}

@MainActor @Test func liftCorrectionValidatesInputAndSupportsUndoBeforeSave() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    var draft = try await disk.savedLift(in: model)
    draft.rows[0].removed = true
    #expect(throws: TrainingProblem.self) { try draft.applying() }
    draft.rows[0].removed = false
    #expect(!draft.changed)
    draft.rows[0].input.weight = ""
    #expect(throws: TrainingProblem.self) { try draft.applying() }
    draft.rows[0].input.weight = "0"
    #expect(try draft.applying().sets.first?.weightKg == 0)
    draft.rows[0].input.repetitions = "0"
    #expect(throws: TrainingProblem.self) { try draft.applying() }
}

@MainActor @Test func editingLiftResistsIncomingRoutesUntilTheSheetCloses() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    let original = try await disk.savedLift(in: model).original
    model.editingLift = true
    model.openSession()
    await model.openDetail(UUID())
    model.minimize()
    await model.removeWorkout(original.id)
    #expect(model.isPresented && model.editingLift && model.errorMessage == nil)
    guard case .detail(let visible) = model.screen else {
        Issue.record("An incoming route interrupted the correction")
        return
    }
    #expect(visible == original)
    model.editingLift = false
    model.minimize()
    #expect(!model.isPresented)
    model.editingLift = true
    model.reset()
    #expect(!model.editingLift)
}
