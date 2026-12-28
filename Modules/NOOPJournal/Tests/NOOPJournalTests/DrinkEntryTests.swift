import Foundation
import NOOPLogic
import NOOPStorage
import Testing

@testable import NOOPJournal

@Test func imperialAndLocalizedInputArePrecise() throws {
    let ounces = DrinkAmount(kind: .water, units: .init(metric: false), locale: Locale(identifier: "en_US"))
    let metric = DrinkAmount(kind: .water, units: .init(metric: true), locale: Locale(identifier: "de_DE"))
    #expect(ounces.unit == "fl oz")
    #expect(ounces.parse("8") == 236.5882365)
    #expect(ounces.parse(ounces.display(250), preserving: 250) == 250)
    #expect(ounces.parse(ounces.display(250)) != 250)
    #expect(ounces.presets == [1, 8, 16].map { Double($0) * 29.5735295625 })
    #expect(metric.presets == [30, 237, 500])
    #expect(metric.parse("250,5") == 250.5)
    #expect(metric.display(250.5) == "250,5")
    for bad in ["", "-15", "0", "0.0", "0.001", "1e4", "nan", "inf", "1,000.5", "4..4", "9 2"] {
        #expect(ounces.parse(bad) == nil)
    }
    let dose = DrinkAmount(kind: .coffee, units: .init(metric: false), locale: Locale(identifier: "en_US"))
    #expect(dose.parse("85.75") == 85.75 && dose.unit == "mg")
}

@Test func draftCorrectionsAndUndoAffectOnlyTheirOriginalDrink() throws {
    let clock = DayClock(.gmt)
    let first = try #require(clock.start("2026-01-12"))
    let now = first.addingTimeInterval(3600)
    var entry = JournalEntry(day: "2026-01-13")
    entry.note = "Original"
    entry.mood = 4
    var editor = DrinkEditor(DrinkLog())
    var row = Drink(at: now, amount: 325)
    let accepted1 = editor.save(row, kind: .water, replacing: false, date: first, clock: clock, now: now)
    #expect(accepted1)
    let accepted2 = editor.save(row, kind: .water, replacing: false, date: first, clock: clock, now: now)
    #expect(!accepted2)
    #expect(editor.log.rows.count == 1)
    let change = try #require(DrinkUndo(applying: editor.log, kind: .water, to: &entry))
    entry.note = "A newer note"
    entry.answers["Tea"] = JournalAnswer(yes: true, note: "Keep")
    row.amount = 300
    row.at = now.addingTimeInterval(-90)
    let accepted3 = editor.save(row, kind: .water, replacing: true, date: first, clock: clock, now: now)
    #expect(accepted3)
    #expect(editor.log.rows == [row])
    let second = try #require(DrinkUndo(applying: editor.log, kind: .water, to: &entry))
    change.revert(in: &entry)
    #expect(entry.drinkLog(.water).total == 300)
    second.revert(in: &entry)
    #expect(entry.drinkLog(.water).total == 325)
    change.revert(in: &entry)
    #expect(entry.answers[Intake.water.key] == nil)
    #expect(entry.note == "A newer note" && entry.mood == 4 && entry.answers["Tea"]?.note == "Keep")
    editor.remove(row.id)
    #expect(editor.log.rows.isEmpty)
    editor.undo()
    #expect(editor.log.rows == [row])
}

@Test func quickTimeHonorsDayBoundariesAndElapsedTimeAtDST() throws {
    let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    let day = try #require(clock.start("2026-03-08"))
    let now = try #require(clock.occurrence(210, on: day))
    #expect(DrinkEditor.recentTime(hoursAgo: 1, date: day, clock: clock, now: now) == day.addingTimeInterval(5400))
    #expect(DrinkEditor.recentTime(hoursAgo: 3, date: day, clock: clock, now: now) == nil)
    var editor = DrinkEditor(DrinkLog())
    let drink = Drink(at: now, amount: nil)
    let accepted4 = editor.save(drink, kind: .water, replacing: false, date: day, clock: clock, now: now)
    #expect(!accepted4)
    let accepted5 = editor.save(drink, kind: .coffee, replacing: false, date: day, clock: clock, now: day)
    #expect(!accepted5)
    let accepted6 = editor.save(drink, kind: .coffee, replacing: false, date: clock.shifted(day, by: -1), clock: clock, now: now)
    #expect(!accepted6)
    let accepted7 = editor.save(drink, kind: .coffee, replacing: false, date: day, clock: clock, now: now)
    #expect(accepted7)
    #expect(editor.log.total == nil && editor.log.answer.yes)
}

@Test func mismatchMustBeResolvedAndCanBeUndone() {
    let clock = DayClock(.gmt), now = Date()
    let row = Drink(at: now, amount: 250)
    let legacy = DrinkLog(rows: [row], historical: 750)
    var editor = DrinkEditor(legacy)
    editor.remove(row.id)
    let accepted8 = editor.save(Drink(at: now, amount: 500), kind: .water, replacing: false, date: now, clock: clock, now: now)
    #expect(!accepted8)
    #expect(editor.log == legacy)
    editor.reconcile(usingTotal: false, at: now)
    #expect(editor.log.total == 250)
    editor.undo()
    #expect(editor.log == legacy)
    editor.reconcile(usingTotal: true, at: now)
    #expect(editor.log.total == 750 && !editor.log.needsReview && editor.log.rows.count == 1)
}

@Test func concurrentLegacyReconciliationsCannotDuplicateTheStoredTotal() throws {
    let date = Date()
    let original = DrinkLog(rows: [Drink(at: date, amount: 200)], historical: 500)
    var a = DrinkEditor(original)
    var b = DrinkEditor(original)
    a.reconcile(usingTotal: true, at: date)
    b.reconcile(usingTotal: true, at: date)
    #expect(throws: StorageError.concurrentChange) { try DrinkLog.merged(original, a.log, b.log) }
    #expect(try DrinkLog.merged(original, a.log, a.log).total == 500)
}
