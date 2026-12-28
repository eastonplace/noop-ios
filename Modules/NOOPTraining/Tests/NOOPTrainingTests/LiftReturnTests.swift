import Foundation
import Testing
@testable import NOOPTraining

@MainActor @Test func unloggedEditsSurviveOnlyInTheSameLiveLift() async throws {
    let disk = Fixture()
    let model = TrainingModel()
    disk.connect(model)
    await model.restore()
    let item = Prescription(move: try #require(Movement.lookup(25)))
    let launch = TrainingLaunch(sport: "Strength", gps: false, routine: Routine(name: "Test", items: [item]))
    await model.start(launch, at: Date.now.addingTimeInterval(-30))
    let first = try #require(model.session)
    model.liftDrafts.refresh(first, previous: nil, units: model.units, locale: .current)
    model.liftDrafts.current.weight = "115"
    model.liftDrafts.current.repetitions = "9"
    model.liftDrafts.current.rpe = 7
    model.liftDrafts.current.note = "Not logged"
    model.minimize()
    await model.flush()
    model.openSession()
    let resumed = try #require(model.session)
    model.liftDrafts.refresh(resumed, previous: nil, units: model.units, locale: .current)
    #expect(resumed.sets.isEmpty)
    #expect(resumed.id == first.id)
    #expect(model.liftDrafts.current.weight == "115")
    #expect(model.liftDrafts.current.repetitions == "9")
    #expect(model.liftDrafts.current.rpe == 7)
    #expect(model.liftDrafts.current.note == "Not logged")
    model.reset()
    disk.connect(model)
    await model.restore()
    #expect(model.session?.id == first.id)
    #expect(model.liftDrafts.current.weight.isEmpty)
    #expect(model.liftDrafts.current.note.isEmpty)
    model.liftDrafts.current.note = "Before discard"
    model.apply(.pause, id: first.id, at: Date())
    await model.discard()
    #expect(model.session == nil)
    #expect(model.liftDrafts.current.note.isEmpty)
    model.reset()
}

@Test func changingUnitsInvalidatesTypedLoadsWithoutDiscardingRepsOrNotes() {
    let a = Prescription(move: Movement(name: "A", muscle: "", equipment: "Dumbbell"))
    let b = Prescription(move: Movement(name: "B", muscle: "", equipment: "Dumbbell"))
    var session = TrainingSession(sport: "Strength", now: .now, maximum: 190,
                                  routine: Routine(name: "Lift", items: [a, b]))
    var drafts = LiftDrafts()
    for item in [a, b] {
        session.selected = item.id
        drafts.refresh(session, previous: nil, units: Units(metric: false), locale: .current)
        drafts.current.weight = "115"
        drafts.current.repetitions = "6"
        drafts.current.note = item.move.name
    }
    drafts.invalidateLoads()
    for item in [b, a] {
        session.selected = item.id
        drafts.refresh(session, previous: nil, units: Units(metric: true), locale: .current)
        #expect(drafts.current.weight.isEmpty)
        #expect(drafts.current.note == item.move.name)
        #expect(drafts.current.repetitions == "6")
    }
}

@Test func pickerFindsCustomEquipmentAndSecondaryMusclesWithoutDuplicateIDs() async throws {
    let original = try #require(Movement.catalog.first)
    let custom = Movement(id: original.id, name: "Arc press", muscle: "Custom shoulders",
                          equipment: "Half rack", secondary: ["Triceps"])
    var filter = ExerciseFilter(text: "  ARC\ttriceps rack", custom: [custom])
    #expect(filter.equipmentNames.contains(custom.equipment))
    #expect(filter.muscles.contains(custom.muscle))
    #expect(await filter.find() == [custom])
    filter.equipment = "Dumbbell"
    #expect(await filter.find().isEmpty)
    filter.equipment = ""
    filter.text = ""
    let all = await filter.find()
    #expect(all.first == custom)
    #expect(all.count == Movement.catalog.count)
    #expect(await filter.find(limit: 24).count == 24)
    let bundled = try #require(Movement.catalog.first { $0.name == "Barbell full squat" })
    filter.text = bundled.muscle
    filter.equipment = bundled.equipment
    #expect(await filter.find().contains(bundled))
}
