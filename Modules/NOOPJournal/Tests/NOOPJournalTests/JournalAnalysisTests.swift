import Foundation
import NOOPLogic
import NOOPStorage
import Testing

@testable import NOOPJournal

@Test func legacyCustomCatalogAndDrinksAreScopedAndExact() throws {
    let suite = UUID().uuidString
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let name = "Did you take magnesium?"
    defaults.set(["Meds"], forKey: "journal.customQuestions")
    defaults.set([name], forKey: "journal.hiddenQuestions")
    let old = try JournalBook.legacy(defaults)
    #expect(old.questions.contains { $0.id == name && $0.hidden })
    #expect(old.questions.contains { $0.id == "Meds" && !$0.hidden })
    let delta =
        #"[{"canonical":"Did you take magnesium?","displayName":"Mg","kind":{"numeric":{"unitLabel":"mg"}},"group":"supplements","sortIndex":0,"hidden":false,"custom":false}]"#
    defaults.set(Data(delta.utf8), forKey: "journal.catalog.v2")
    defaults.set(360, forKey: "noop.hydrationCustomSizeML")
    let new = try JournalBook.legacy(defaults)
    #expect(new.questions.count == 10)
    #expect(new.questions.contains { $0.id == name && $0.title == "Mg" && $0.numeric && $0.unit == "mg" })
    #expect(new.serving == 360)
    let glass = #"[{"id":"9BE1BA3E-46A3-407D-B317-BA49278D3F4E","amountMl":300,"loggedAt":400}]"#
    defaults.set(Data(glass.utf8), forKey: "noop.hydrationEntries.2001-01-01")
    let coffee =
        #"[{"id":"A76A3F73-B701-45D6-8DC4-10294848D79D","at":500,"mg":72},{"id":"881D532F-A0D8-444F-9647-C80782182777","at":86405,"mg":99}]"#
    defaults.set(Data(coffee.utf8), forKey: "caffeine.intakes")
    let clock = DayClock(.gmt)
    var entry = JournalEntry(day: "2001-01-02")
    entry.mood = 4
    try entry.addLegacyDrinks(day: "2001-01-01", clock: clock, water: 500, defaults: defaults)
    #expect(JournalQuestions.totals(entry) == [.hydration: 500, .caffeine: 72, .mood: 4])
    #expect(entry.drinkLog(.water).needsReview)
    #expect(entry.drinkLog(.water).sum == 300)
    entry.answers[Intake.water.key] = DrinkLog().answer
    entry.mood = nil
    try entry.addLegacyDrinks(day: "2001-01-01", clock: clock, water: 500, defaults: defaults)
    #expect(JournalQuestions.totals(entry) == [.caffeine: 72])
    #expect(defaults.data(forKey: "journal.catalog.v2") == Data(delta.utf8))
}

@Test func mergeConcurrentGlassesAndRejectConcurrentEditOfSameGlass() throws {
    let at = Date.now
    var base = JournalEntry(day: "2026-12-26")
    let original = Drink(at: at, amount: 200)
    let key = Intake.water.key
    base.answers[key] = DrinkLog(rows: [original]).answer
    let page = JournalDay(original: base, baseline: base, owner: nil)
    var local = base
    var external = base
    local.answers[key] = DrinkLog(rows: [original, Drink(at: at, amount: 50)]).answer
    external.answers[key] = DrinkLog(rows: [original, Drink(at: at, amount: 100)]).answer
    let merged = try page.applying(local, to: external)
    #expect(merged.drinkLog(.water).total == 350)
    #expect(try page.applying(local, to: merged).drinkLog(.water).total == 350)
    local.answers[key] = DrinkLog().answer
    external.answers[key] = DrinkLog(rows: [Drink(id: original.id, at: at, amount: 245)]).answer
    #expect(throws: StorageError.concurrentChange) { try page.applying(local, to: external) }
}

@Test func unknownDoseHasNoInventedTotal() throws {
    let instant = Date()
    let drink = Drink(at: instant, amount: nil)
    #expect(DrinkLog(rows: [drink]).total == nil)
    #expect(drink.remaining(at: instant) == nil)
    let known = Drink(at: instant, amount: 100)
    #expect(known.remaining(at: instant.addingTimeInterval(-1)) == nil)
    #expect(known.remaining(at: instant.addingTimeInterval(5.5 * 3600)) == 50)
}

@Test func onlyExplicitYesAndNoCompareMatchedOutcomes() throws {
    let q = JournalBook.starters[0]
    var rows = [(DaySummary, JournalEntry)]()
    for i in 1...11 {
        var entry = JournalEntry(day: String(format: "2026-12-%02d", i))
        if i < 11 { entry.answers[q.id] = JournalAnswer(yes: i <= 5) }
        rows.append((DaySummary(day: entry.day, model: "v3", recovery: Double(100 - i)), entry))
    }
    let impact = try #require(JournalInsights.compare(rows, questions: [q]).comparisons[.recovery]?.first)
    #expect(impact.difference == 5)
    #expect(impact.yes == 5 && impact.no == 5)
    rows.removeFirst()
    #expect(JournalInsights.compare(rows, questions: [q]).comparisons[.recovery]?.isEmpty == true)
}

@Test func narrativeProposalsAreReviewableAndRespectAmbiguity() {
    let questions = JournalBook.starters + [Question(canonical: "Tea", kind: .numeric(unitLabel: "oz"))]
    let answers = QuickReview.parse(
        "I took magnesium, no alcohol. Tea: 3.5 oz. I felt stressed but wasn’t stressed.", questions: questions)
    #expect(answers[questions[8].id]?.yes == true)
    #expect(answers[questions[0].id]?.yes == false)
    #expect(answers["Tea"]?.value == 3.5)
    #expect(answers.count == 3)
    #expect(QuickReview.parse("Tea: 7 ml", questions: questions).isEmpty)
    let todayAnswers = JournalEntry(day: "2026-12-25", answers: answers)
    let rest = QuickReview.unanswered(questions, entry: todayAnswers, previous: nil)
    #expect(rest.count == questions.count - answers.count)
    #expect(rest.values.allSatisfy { !$0.yes })
}
