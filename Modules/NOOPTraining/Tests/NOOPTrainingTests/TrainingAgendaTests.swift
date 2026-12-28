import Foundation
import Testing
@testable import NOOPTraining

@Test func trainingAgendaLegacyTimingAndSilentTimesRoundTrip() throws {
    struct Legacy: Codable, Equatable {
        let id, routineID: UUID
        let date: Date
        let title, note: String
        let remind: Bool
        let completedID: UUID?
    }
    let encoder = PropertyListEncoder(), decoder = PropertyListDecoder()
    for remind in [true, false] {
        let original = Legacy(id: UUID(), routineID: UUID(), date: noon, title: "Legs", note: "Light",
                              remind: remind, completedID: UUID())
        let plan = try decoder.decode(TrainingPlan.self, from: encoder.encode(original))
        #expect(plan.validTarget)
        #expect(plan.hasTime == remind)
        #expect(plan.sport == nil)
        #expect(try decoder.decode(Legacy.self, from: encoder.encode(plan)) == original)
    }
    let silent = TrainingPlan(date: noon, title: "Running", remind: false, hasTime: true, sport: "Running")
    let restored = try decoder.decode(TrainingPlan.self, from: encoder.encode(silent))
    #expect(restored == silent)
    #expect(restored.hasTime && !restored.remind && restored.symbol == "figure.run")
}

@Test func trainingAgendaRejectsInvalidTargetsAndStaleEdits() {
    var index = TrainingIndex()
    let original = TrainingPlan(date: noon, title: "Running", remind: false, sport: "Running")
    let edited = TrainingPlan(id: original.id, date: plus(90), title: "Walking", remind: true, sport: "Walking")
    for bad in [
        TrainingPlan(date: noon, title: "Empty", remind: false),
        TrainingPlan(date: noon, title: "Unknown", remind: true, sport: "Not a sport"),
        TrainingPlan(date: noon, title: "Both", remind: false, routineID: UUID(), sport: "Cycling"),
        TrainingPlan(date: noon, title: "Missing", remind: false, routineID: UUID())
    ] {
        let added = index.savePlan(bad, replacing: nil)
        #expect(!added)
    }
    #expect(index.plans.isEmpty)
    let added = index.savePlan(original, replacing: nil)
    let duplicate = index.savePlan(original, replacing: nil)
    let moved = index.savePlan(edited, replacing: original)
    let stale = index.savePlan(original, replacing: original)
    #expect(added && !duplicate && moved && !stale)
    #expect(index.plans == [edited])
    index.plans[0].completedID = UUID()
    let reopened = index.savePlan(original, replacing: edited)
    #expect(!reopened)
    #expect(index.plans[0].completedID != nil)
}

@MainActor @Test func trainingAgendaTwoSessionsRestoreAndCompleteOnlyTheChosenWorkout() async throws {
    let model = TrainingModel(), disk = Fixture()
    disk.connect(model)
    await model.restore()
    let calendar = Calendar.current
    let day = calendar.startOfDay(for: .now)
    let morning = day.addingTimeInterval(8 * 3600)
    let run = TrainingPlan(date: morning, title: "Running", remind: false, hasTime: true, sport: "Running")
    let routine = try #require(model.index.routines.first)
    let lift = TrainingPlan(date: morning.addingTimeInterval(8 * 3600), title: routine.name,
                            remind: true, routineID: routine.id)
    let next = try #require(calendar.date(byAdding: .day, value: 1, to: day))
    let later = TrainingPlan(date: next, title: "Cycling", remind: false, sport: "Cycling")
    let saved = await model.editIndex { $0.plans = [later, lift, run] }
    try #require(saved)
    disk.connect(model)
    await model.restore()
    #expect(model.plans(on: day, calendar: calendar) == [run, lift])
    #expect(model.plans(on: next, calendar: calendar) == [later])
    model.openPlan(run.id)
    guard case .setup(let launch) = model.screen else { Issue.record("Missing planned run setup"); return }
    #expect(launch.planID == run.id && launch.sport == "Running" && !launch.gps && launch.routine == nil)
    await model.start(launch, at: morning)
    let id = try #require(model.live?.id)
    model.apply(.pause, id: id, at: morning.addingTimeInterval(60))
    await model.finish(title: "", note: "", effort: nil)
    disk.connect(model)
    await model.restore()
    #expect(model.index.plans.first(where: { $0.id == run.id })?.completedID == id)
    #expect(model.plans(on: day, calendar: calendar) == [lift])
    model.openPlan(lift.id)
    guard case .setup(let setup) = model.screen else { Issue.record("Missing planned Lift setup"); return }
    #expect(setup.planID == lift.id && setup.routine?.id == routine.id)
    model.reset()
}

@Test func trainingAgendaSilentRescheduleKeepsCustomTitleAndNote() throws {
    var index = TrainingIndex()
    let initial = TrainingPlan(date: noon, title: "Easy run", remind: true, note: "  Keep it easy\n", sport: "Running")
    let added = index.savePlan(initial, replacing: nil)
    try #require(added)
    let shifted = TrainingPlan(id: initial.id, date: plus(3_600), title: initial.title, remind: false,
                               note: initial.note, hasTime: true, sport: initial.sport)
    let edited = index.savePlan(shifted, replacing: initial)
    try #require(edited)
    let bytes = try PropertyListEncoder().encode(index)
    let restored = try PropertyListDecoder().decode(TrainingIndex.self, from: bytes)
    #expect(restored.plans == [shifted])
    #expect(restored.plans.first?.title == "Easy run")
    #expect(restored.plans.first?.note == initial.note)
    #expect(restored.plans.first?.sport == "Running")
    #expect(TrainingPlan(date: noon, title: "  ", remind: false, sport: "Running").title == "Running")
}

@MainActor @Test func namedSportSurvivesInterruptedDraftFinishAndHistoryWithoutCopyingThePlanNote() async throws {
    let model = TrainingModel(), disk = Fixture()
    disk.connect(model)
    await model.restore()
    let start = Date.now.addingTimeInterval(-120)
    let plan = TrainingPlan(date: start, title: "Easy run", remind: false, note: "Private planning note",
                            hasTime: true, sport: "Treadmill run")
    let saved = await model.editIndex { $0.plans = [plan] }
    try #require(saved)
    model.openPlan(plan.id)
    guard case .setup(let launch) = model.screen else { Issue.record("Missing setup"); return }
    #expect(launch.title == plan.title)
    await model.start(launch, at: start)
    let id = try #require(model.live?.id)
    #expect(model.live?.title == plan.title)
    #expect(model.session?.note == "")
    model.apply(.pause, id: id, at: start.addingTimeInterval(90))
    await model.flush()
    disk.connect(model)
    await model.restore()
    #expect(model.session?.title == plan.title && model.session?.planID == plan.id)
    let token = try #require(model.session?.controlToken(at: .now))
    let distance = try #require(TreadmillDistance("0.20", metric: true, locale: Locale(identifier: "en_US")))
    await model.finish(title: "", note: "", effort: nil, treadmill: distance, reviewToken: token)
    guard case .receipt(let record) = model.screen else { Issue.record("Missing receipt"); return }
    #expect(record.title == plan.title && record.sport == plan.sport && record.note.isEmpty)
    #expect(model.index.plans.first?.note == plan.note && model.index.plans.first?.completedID == id)
    let fit = try StravaRun.data(for: record)
    #expect(fit.range(of: Data(plan.title.utf8)) == nil && fit.range(of: Data(plan.note.utf8)) == nil)
    disk.connect(model)
    await model.restore()
    #expect(model.index.summaries.first?.title == plan.title)
    #expect(try await model.record(id).title == plan.title)
    #expect(model.scheduled.isEmpty)
    model.reset()
}

@MainActor @Test func editedPlanOrMismatchedSportCannotStartOrCompleteTheWrongSession() async throws {
    let model = TrainingModel(), disk = Fixture()
    disk.connect(model)
    await model.restore()
    let before = await disk.read(TrainingPersistence.activeKey)
    let initial = TrainingPlan(date: noon, title: "Easy run", remind: false, sport: "Running")
    let moved = TrainingPlan(id: initial.id, date: plus(300), title: "Easy run", remind: false, sport: "Running")
    let saved = await model.editIndex { $0.plans = [initial] }
    try #require(saved)
    model.openPlan(initial.id)
    guard case .setup(let launch) = model.screen else { Issue.record("Missing setup"); return }
    let edited = await model.editIndex { $0.plans = [moved] }
    try #require(edited)
    await model.start(launch, at: noon)
    #expect(!model.isActive && !model.isPresented && model.errorMessage != nil)
    model.openPlan(moved.id)
    guard case .setup(var wrong) = model.screen else { Issue.record("Missing setup"); return }
    wrong.sport = "Cycling"
    await model.start(wrong, at: noon)
    #expect(!model.isActive && model.scheduled == [moved])
    #expect(await disk.read(TrainingPersistence.activeKey) == before)
    var index = model.index
    let other = TrainingRecord(id: UUID(), title: "Ride", sport: "Cycling", start: noon, end: plus(60))
    index.add(other, planID: moved.id)
    #expect(index.plans == [moved] && index.summaries.first?.id == other.id)
    let completed = UUID()
    index.plans[0].completedID = completed
    let run = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: noon, end: plus(60))
    index.add(run, planID: moved.id)
    #expect(index.plans.first?.completedID == completed)
    model.reset()
}

@Test func trainDayRequestWaitsForEditorsButReturnsFromBrowsers() throws {
    let plan = TrainingPlan(date: noon, title: "Run", remind: false, sport: "Running")
    #expect(TrainDestination.requestedDay(nil, path: [], covered: false) == nil)
    #expect(TrainDestination.requestedDay(noon, path: [], covered: true) == nil)
    for editor in [TrainDestination.plan(noon), .editPlan(plan), .routine(UUID()), .newRoutine, .manual,
                   .importRoutines, .plates] {
        #expect(TrainDestination.requestedDay(noon, path: [.lift, editor], covered: false) == nil)
    }
    #expect(TrainDestination.requestedDay(noon, path: [.lift, .schedule(noon)], covered: false) == noon)
    #expect(TrainDestination.requestedDay(noon, path: [], covered: false) == noon)
}

@Test func futurePlanningNeverChangesHistoryAndTodayCanBeSelectedWithoutAnExplicitHost() throws {
    var local = Calendar(identifier: .gregorian)
    local.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    let today = try #require(local.date(from: DateComponents(year: 2026, month: 3, day: 8)))
    let tomorrow = try #require(local.date(byAdding: .day, value: 1, to: today))
    #expect(tomorrow.timeIntervalSince(today) == 23 * 3600)
    #expect(!TrainDestination.sharesHistory(tomorrow, host: nil, today: today, calendar: local))
    #expect(!TrainDestination.sharesHistory(tomorrow, host: today, today: today, calendar: local))
    #expect(TrainDestination.sharesHistory(today, host: nil, today: today, calendar: local))
    #expect(!TrainDestination.sharesHistory(today, host: tomorrow.addingTimeInterval(-1), today: today, calendar: local))
}

@MainActor @Test(arguments: [false, true])
func activeBookingSuppressesOnlyItsOwnReminderAcrossRestore(discard: Bool) async throws {
    let model = TrainingModel(), disk = Fixture()
    var reminders: [TrainingPlan]?
    @MainActor func reload() async {
        reminders = nil
        model.configure(
            load: { await disk.read($0) }, save: { try await disk.put($0, $1) },
            publish: { _ in }, complete: { try await disk.complete($0) },
            onSchedule: { reminders = $0 })
        await model.restore()
    }

    await reload()
    let calendar = Calendar.current
    let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: Date()))
    let first = try #require(calendar.date(bySettingHour: 11, minute: 0, second: 0, of: tomorrow))
    let run = TrainingPlan(date: first, title: "Run", remind: true, sport: "Running")
    let second = TrainingPlan(date: first.addingTimeInterval(3600), title: "Run", remind: true, sport: "Running")
    let both = [run, second]
    let saved = await model.editIndex { $0.plans = both }
    try #require(saved)
    #expect(reminders == both)
    model.openPlan(run.id)
    guard case .setup(let launch) = model.screen else { Issue.record("Missing setup"); return }
    let start = Date().addingTimeInterval(-120)
    await disk.fail(TrainingPersistence.activeKey)
    await model.start(launch, at: start)
    #expect(!model.isActive && reminders == both)
    await disk.fail(nil)
    model.dismissError()
    await model.start(launch, at: start)
    let id = try #require(model.session?.id)
    #expect(reminders == [second])
    #expect(model.plans(on: first, calendar: calendar) == [second])
    #expect(model.index.plans == both)
    model.apply(.pause, id: id, at: start.addingTimeInterval(90))
    await model.flush()
    await reload()
    #expect(model.session?.planID == run.id && model.session?.paused == true)
    #expect(reminders == [second])
    #expect(model.scheduled == [second])
    #expect(Array(model.pendingPlans) == [second])
    #expect(model.plans(on: first, calendar: calendar) == [second])

    if discard {
        await disk.fail(TrainingPersistence.activeKey)
        await model.discard()
        #expect(model.isActive && reminders == [second])
        await disk.fail(nil)
        model.dismissError()
        await model.discard()
    } else {
        await model.finish(title: "", note: "", effort: nil)
        #expect(model.index.plans.first?.completedID == id)
    }
    let expected = discard ? both : [second]
    #expect(!model.isActive && reminders == expected)
    await reload()
    #expect(!model.isActive && reminders == expected)
    #expect(model.plans(on: first, calendar: calendar) == expected)
    model.reset()
}
