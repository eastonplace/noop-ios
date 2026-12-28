import Foundation
import Testing
@testable import NOOPTraining

private func exercise(_ title: String, group: Int? = nil) -> Prescription {
    Prescription(move: Movement(name: title, muscle: "Legs", equipment: "Barbell"), superset: group)
}

private func session(_ items: [Prescription]) -> TrainingSession {
    TrainingSession(sport: "Strength", now: noon, maximum: 190, routine: Routine(name: "Lower", items: items))
}

private func work(_ item: Prescription) -> TrainingSet {
    TrainingSet(movement: item.move, kg: 95, reps: 8, rpe: nil, warmup: false, at: plus(10))
}

private extension LiftDrafts {
    mutating func update(_ run: TrainingSession) {
        refresh(run, previous: nil, units: Units(metric: true), locale: Locale(identifier: "en_US"))
    }
}

@Test func liftCorrectionsRefreshOnlyUntouchedDefaults() {
    let squat = exercise("Squat")
    var run = session([squat])
    var set = work(squat)
    #expect(run.add(set, at: plus(10)) == true)
    var fields = LiftDrafts()
    fields.update(run)
    #expect(fields.current.weight == "95" && fields.current.repetitions == "8")
    fields.current.repetitions = "8"
    set.weightKg = 85
    set.reps = 6
    run.edit(set.id, replacing: set, focus: false)
    fields.update(run)
    #expect(fields.current.weight == "85" && fields.current.repetitions == "8")
    fields.current.weight = ""
    set.weightKg = 70
    run.edit(set.id, replacing: set, focus: false)
    fields.update(run)
    #expect(fields.current.weight.isEmpty)
}

@Test func liftDraftsFollowExerciseAndCorrectingAPriorSetKeepsFocus() {
    let a = exercise("Squat", group: 1), b = exercise("Lunge", group: 1)
    var run = session([a, b])
    var fields = LiftDrafts()
    fields.update(run)
    fields.current.weight = "9."
    fields.current.repetitions = "6"
    fields.current.rpe = 8
    fields.current.warmup = true
    fields.current.note = "Pause"
    run.selected = b.id
    fields.update(run)
    #expect(fields.current.weight.isEmpty && fields.current.note.isEmpty && !fields.current.warmup)
    var set = work(b)
    #expect(run.add(set, at: plus(10)) == true)
    fields.logged()
    fields.update(run)
    #expect(fields.current.weight == "9." && fields.current.repetitions == "6")
    #expect(fields.current.note == "Pause" && fields.current.warmup && fields.current.rpe == 8)
    set.weightKg = 65
    run.edit(set.id, replacing: set, focus: false)
    fields.update(run)
    #expect(run.selected == a.id && fields.current.weight == "9.")
    run.selected = b.id
    fields.update(run)
    #expect(fields.current.weight == "65")
    run.edit(set.id, replacing: nil)
    fields.update(run)
    #expect(fields.current.weight.isEmpty && run.restUntil == nil)
}

@Test func secondLiftTapIsIgnoredAcrossAutomaticAdvanceButDropsetsRemainPossible() {
    let a = exercise("Squat", group: 1), b = exercise("Press", group: 1)
    var run = session([a, b])
    var fields = LiftDrafts()
    fields.update(run)
    let now = ContinuousClock.now
    #expect(fields.canSubmit(a.id, at: now))
    #expect(run.add(work(a), at: plus(10)) == true)
    fields.logged(at: now)
    fields.update(run)
    #expect(!fields.canSubmit(b.id, at: now + .milliseconds(250)))
    #expect(!fields.canSubmit(a.id, at: now + .seconds(1)))
    #expect(fields.canSubmit(b.id, at: now + .milliseconds(450)))
    fields.logged(at: now + .seconds(1))
    fields.update(run)
    #expect(!fields.canSubmit(b.id, at: now + .milliseconds(1250)))
    #expect(fields.canSubmit(b.id, at: now + .seconds(2)))
}

@Test func switchTargetTracksTheNextSupersetMemberEvenWithEarlierUnfinishedExercise() {
    let earlier = exercise("Unfinished")
    let a = exercise("A", group: 2), b = exercise("B", group: 2), c = exercise("C", group: 2)
    var run = session([earlier, a, b, c])
    run.selected = a.id
    for (item, next) in [(a, b), (b, c), (c, a)] {
        #expect(run.switchTarget(after: item)?.id == next.id)
        #expect(run.add(work(item), at: plus(10)) == true)
        #expect(run.selected == next.id)
    }
}

@Test func successfulLogClearsSetMetadataAndFollowsTheLastWorkingSetInLocalUnits() {
    let squat = exercise("Squat")
    var run = session([squat])
    var fields = LiftDrafts()
    let locale = Locale(identifier: "de_DE")
    let units = Units(metric: false)
    fields.refresh(run, previous: nil, units: units, locale: locale)
    fields.current.weight = "92,5"
    fields.current.repetitions = "7"
    fields.current.rpe = 8
    fields.current.note = "First set"
    var set = work(squat)
    set.weightKg = units.kilograms(92.5)
    set.reps = 7
    #expect(run.add(set, at: plus(10)) == true)
    fields.logged()
    fields.refresh(run, previous: nil, units: units, locale: locale)
    #expect(fields.current.rpe == nil && fields.current.note.isEmpty)
    #expect(fields.current.weight == "92,5" && fields.current.repetitions == "7")
    set.reps = 6
    run.edit(set.id, replacing: set, focus: false)
    fields.refresh(run, previous: nil, units: units, locale: locale)
    #expect(fields.current.repetitions == "6")
    set.isWarmup = true
    run.edit(set.id, replacing: set, focus: false)
    fields.refresh(run, previous: nil, units: units, locale: locale)
    #expect(fields.current.weight.isEmpty && fields.current.repetitions == "8")
}
