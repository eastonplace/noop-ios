import Foundation
import NOOPLogic
import Testing
@testable import NOOPTraining

private func localCalendar(_ zone: String) throws -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(identifier: zone))
    return calendar
}

@MainActor @Test func anytimeTravelRestoreAndRescheduleAcrossDST() async throws {
    let origin = try localCalendar("Asia/Tokyo")
    let destination = try localCalendar("America/New_York")
    let disk = Fixture(), model = TrainingModel()
    disk.connect(model)
    await model.restore()
    for (month, day, hours) in [(3, 8, 23), (11, 1, 25)] {
        let fields = DateComponents(year: 2026, month: month, day: day)
        let departure = try #require(origin.date(from: fields))
        let arrival = try #require(destination.date(from: fields))
        let next = try #require(destination.date(byAdding: .day, value: 1, to: arrival))
        #expect(next.timeIntervalSince(arrival) == Double(hours * 3600))
        let floating = TrainingPlan(date: departure, title: "Walk", remind: false,
                                    sport: "Walking", calendar: origin)
        let absolute = TrainingPlan(date: departure, title: "Run", remind: false,
                                    hasTime: true, sport: "Running", calendar: origin)
        let legacy = TrainingPlan(date: departure, title: "Imported", remind: false,
                                  sport: "Running", calendar: nil)
        let timed = TrainingPlan(date: arrival.addingTimeInterval(-60), title: "Ride",
                                 remind: true, sport: "Cycling", calendar: origin)
        let saved = await model.editIndex { $0.plans = [floating, timed, legacy, absolute] }
        try #require(saved)
        disk.connect(model)
        await model.restore()
        #expect(model.scheduled(in: destination) == [legacy, absolute, timed, floating])
        #expect(model.plans(on: arrival, calendar: destination) == [floating])
        #expect(model.plans(on: next.addingTimeInterval(-1), calendar: destination) == [floating])
        #expect(model.plans(on: next, calendar: destination).isEmpty)
        #expect(model.plans(on: departure, calendar: destination) == [legacy, absolute, timed])
        #expect(floating.scheduledDate(in: destination) == arrival)
        #expect(timed.scheduledDate(in: destination) == timed.date)
        #expect(absolute.scheduledDate(in: destination) == departure)
        #expect(legacy.keepsOriginalInstant(on: departure, calendar: destination))
        #expect(!legacy.keepsOriginalInstant(on: arrival, calendar: destination))
        let moved = TrainingPlan(id: floating.id, date: next, title: "Walk", remind: false,
                                 sport: "Walking", calendar: destination)
        let changed = await model.editIndex { _ = $0.savePlan(moved, replacing: floating) }
        try #require(changed)
        disk.connect(model)
        await model.restore()
        #expect(model.plans(on: arrival, calendar: destination).isEmpty)
        #expect(model.plans(on: next, calendar: destination) == [moved])
        let backHome = try #require(origin.date(byAdding: .day, value: 1, to: departure))
        #expect(moved.scheduledDate(in: origin) == backHome)
        #expect(model.plans(on: backHome, calendar: origin).contains(moved))
    }
    model.reset()
}

@Test func legacyAnytimePayloadHasNoImplicitHomeZone() throws {
    struct OldPlan: Encodable {
        let id = UUID(), title = "Ride", note = "", sport = "Cycling", remind = false
        let date: Date
    }
    let destination = try localCalendar("America/Los_Angeles")
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    let data = try PropertyListEncoder().encode(OldPlan(date: instant))
    let restored = try PropertyListDecoder().decode(TrainingPlan.self, from: data)
    #expect(!restored.hasTime)
    #expect(restored.scheduledDate(in: destination) == instant)
}

@Test func savedDayYieldsToExternalRoutesAndDoesNotDismissEditors() {
    let saved = Date(timeIntervalSince1970: 1_800_000_000)
    let link = saved.addingTimeInterval(-86_400)
    let editor = TrainDestination.plan(link)
    #expect(TrainDestination.requestedDay(nil, saved: saved, path: [editor], covered: false) == saved)
    #expect(TrainDestination.requestedDay(nil, saved: saved, path: [], covered: true) == nil)
    #expect(TrainDestination.requestedDay(link, saved: saved, path: [editor], covered: false) == nil)
    #expect(TrainDestination.requestedDay(link, saved: saved, path: [], covered: true) == nil)
    #expect(TrainDestination.requestedDay(link, saved: saved, path: [.schedule(saved)], covered: false) == link)
    #expect(TrainDestination.requestedDay(nil, saved: nil, path: [], covered: false) == nil)
}

@MainActor @Test func scheduleRetainsSelectedDayAndSetupIdentifiesMatchingBooking() async throws {
    let calendar = try localCalendar("America/New_York")
    let selected = try #require(calendar.date(from: DateComponents(year: 2030, month: 3, day: 10)))
    let path: [TrainDestination] = [.lift, .schedule(selected)]
    guard case .schedule(let day) = path.last else { Issue.record("Lost schedule date"); return }
    let model = TrainingModel(), disk = Fixture()
    disk.connect(model)
    await model.restore()
    let morning = TrainingPlan(date: day, title: "Run", remind: false, note: "Easy", sport: "Running", calendar: calendar)
    let date = try #require(calendar.date(bySettingHour: 20, minute: 30, second: 0, of: day))
    let evening = TrainingPlan(date: date, title: "Run", remind: false, note: "Tempo", hasTime: true, sport: "Running")
    for item in [morning, evening] {
        let saved = try await model.commitPlan(item, replacing: nil)
        #expect(saved == item)
    }
    #expect(model.plans(on: selected, calendar: calendar) == [morning, evening])
    model.openPlan(evening.id)
    guard case .setup(let launch) = model.screen else { Issue.record("Missing setup"); return }
    let plan = try #require(launch.plan)
    #expect(plan.note == "Tempo" && plan.id == evening.id)
    let base = Locale(identifier: "en_US")
    #expect(morning.timeLabel(calendar: calendar, locale: base) == "Anytime")
    #expect(plan.timeLabel(calendar: calendar, locale: ClockDisplay.twelveHour.locale(base)).contains("8:30"))
    #expect(plan.timeLabel(calendar: calendar, locale: ClockDisplay.twentyFourHour.locale(base)) == "20:30")
    let utc = try localCalendar("UTC")
    #expect(plan.timeLabel(calendar: utc, locale: ClockDisplay.twentyFourHour.locale(base)) == "00:30")
    #expect(plan.timeLabel(calendar: utc, locale: ClockDisplay.system.locale(base)) == plan.timeLabel(calendar: utc, locale: base))
}

@MainActor @Test func expiredReminderAndStaleTargetFailBeforeAnyWrite() async throws {
    let model = TrainingModel(), disk = Fixture()
    disk.connect(model)
    await model.restore()
    let original = TrainingPlan(date: noon, title: "Run", remind: true, sport: "Running")
    let saved = try await model.commitPlan(original, replacing: nil, now: plus(-0.01))
    #expect(saved == original)
    let before = await disk.files
    for now in [noon, plus(0.01)] {
        await #expect(throws: PlanSaveIssue.expired) {
            try await model.commitPlan(original, replacing: original, now: now)
        }
    }
    await #expect(throws: PlanSaveIssue.changed) {
        try await model.commitPlan(nil, replacing: original, now: plus(-1))
    }
    var stale = original
    stale.note = "Outdated"
    await #expect(throws: PlanSaveIssue.changed) {
        try await model.commitPlan(original, replacing: stale, now: plus(-1))
    }
    #expect(await disk.files == before)
    #expect(model.index.plans == [original])
    let silent = TrainingPlan(id: original.id, date: noon, title: "Run", remind: false, hasTime: true, sport: "Running")
    let updated = try await model.commitPlan(silent, replacing: original, now: plus(1))
    #expect(updated == silent && model.index.plans == [silent])
}
