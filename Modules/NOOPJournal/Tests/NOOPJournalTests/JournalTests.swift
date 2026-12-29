import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing

@testable import NOOPJournal

private func withSession(_ work: (SourceSession) async throws -> Void) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try HealthStore(url: dir.appending(path: "fixture.sqlite"))
    let source = try await SourceSession.activate(Source(id: "a", model: "5.0"), in: store)
    try await work(source)
}

@Test func pausedTrackerExcludesItsStarterFromQuestionsStacksAndRemindersWithoutLosingIt() async throws {
    try await withSession { session in
        let original = try await Catalog.load(session)
        var book = original.value
        let yes = JournalAnswer(yes: true)
        let name = JournalBook.lateCaffeine
        let other = "Had tea?"
        book.questions.append(Question(canonical: other, custom: true))
        book.stacks = [Stack(name: "Evening", items: [name: yes, other: yes]), Stack(name: "Coffee", items: [name: yes])]
        let saved = try await original.saving(book, in: session)
        let paused = saved.presented(caffeine: false)
        #expect(paused.visible.map(\.id).contains(other) && !paused.visible.map(\.id).contains(name))
        #expect(paused.quickStacks.count == 1 && paused.quickStacks.first?.items == [other: yes])
        var entry = JournalEntry(day: "2026-12-28")
        for item in paused.visible { entry.answers[item.id] = yes }
        #expect(try await JournalQuestions.isComplete(entry, session: session, includeCaffeine: false))
        #expect(try await !JournalQuestions.isComplete(entry, session: session))
        let restored = paused.presented(caffeine: true)
        #expect(restored.visible == saved.visible && restored.quickStacks == book.stacks)
        #expect(try await Catalog.load(session).value == book)
    }
}

@Test func nextWakeDayHonorsDST() async throws {
    try await withSession { session in
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        for (date, wake) in [("2026-03-08", "2026-03-09"), ("2026-11-01", "2026-11-02"), ("2026-12-31", "2027-01-01")] {
            let start = try #require(clock.start(date))
            let entry = try await JournalQuestions.entry(for: start, session: session, clock: clock)
            #expect(entry.day == wake)
            #expect(entry.answers.isEmpty)
        }
    }
}

@Test func lateConcurrentEditorsKeepUnrelatedFieldsAndRejectConflicts() async throws {
    try await withSession { source in
        let day = try await JournalDay.load(.now, session: source, clock: DayClock())
        var a = day.baseline
        var b = day.baseline
        var c = day.baseline
        a.answers["Original?"] = JournalAnswer(yes: false, value: 0, note: "keep")
        b.note = "Day note"
        c.note = "Conflicting note"
        _ = try await day.save(a, session: source)
        let merged = try await day.save(b, session: source)
        #expect(merged.answers == a.answers)
        #expect(merged.note == b.note)
        await #expect(throws: StorageError.concurrentChange) { try await day.save(c, session: source) }
        #expect(try await source.journal(on: day.original.day) == merged)
    }
}

@Test func sourceFenceSurvivesRoundTrip() async throws {
    try await withSession { source in
        let catalog = try await Catalog.load(source)
        let page = try await JournalDay.load(.now, session: source, clock: DayClock())
        let other = try await SourceSession.activate(Source(id: "b", model: "4.0"), in: source.store)
        await #expect(throws: StorageError.staleSource) { try await catalog.saving(catalog.value, in: other) }
        await #expect(throws: StorageError.staleSource) { try await page.save(page.baseline, session: other) }
        _ = try await SourceSession.activate(source.source, in: source.store)
        await #expect(throws: StorageError.staleSource) { try await catalog.saving(catalog.value, in: source) }
        await #expect(throws: StorageError.staleSource) { try await page.save(page.baseline, session: source) }
    }
}

@Test func visibleNoAndZeroBothCount() async throws {
    try await withSession { source in
        let catalog = try await Catalog.load(source)
        var book = catalog.value
        for i in book.questions.indices { book.questions[i].hidden = i > 1 }
        book.questions[0].displayName = "Drinks"
        book.questions[0].kind = .numeric(unitLabel: "glasses")
        _ = try await catalog.saving(book, in: source)
        var entry = JournalEntry(day: "2026-03-08")
        entry.answers[book.questions[0].id] = JournalAnswer(yes: false, value: 0)
        #expect(try await !JournalQuestions.isComplete(entry, session: source))
        entry.answers[book.questions[1].id] = JournalAnswer(yes: false)
        #expect(try await JournalQuestions.isComplete(entry, session: source))
        await #expect(throws: StorageError.concurrentChange) { try await catalog.saving(catalog.value, in: source) }
    }
}

@Test func bulkTrendsUseBehaviorDatesAndSkipClearedValuesAcrossDST() async throws {
    try await withSession { session in
        let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let end = try #require(clock.start("2026-03-09"))
        let begin = clock.shifted(end, by: -2)
        for offset in 0..<3 {
            let day = clock.shifted(begin, by: offset)
            let page = try await JournalDay.load(day, session: session, clock: clock)
            var value = page.baseline
            value.mood = offset == 1 ? nil : offset + 1
            value.answers[Intake.water.key] = DrinkLog(rows: offset == 1 ? [] : [Drink(at: day, amount: 500)]).answer
            value.answers[Intake.coffee.key] =
                DrinkLog(rows: offset == 1 ? [] : [Drink(at: day, amount: offset == 2 ? 50 : nil)]).answer
            #expect(JournalQuestions.hasLog(value) == (offset != 1))
            _ = try await page.save(value, session: session)
        }
        let mood = try await JournalQuestions.series(.mood, end: end, length: 3, clock: clock, session: session)
        #expect(mood.points == [SignalPoint(begin, 1), SignalPoint(end, 3)])
        let water = try await JournalQuestions.series(.hydration, end: end, length: 3, clock: clock, session: session)
        #expect(water.points == [SignalPoint(begin, 500), SignalPoint(end, 500)])
        let caffeine = try await JournalQuestions.series(.caffeine, end: end, length: 3, clock: clock, session: session)
        #expect(caffeine.points == [SignalPoint(end, 50)])
        let earlier = try await JournalQuestions.series(.mood, end: begin, length: 1, clock: clock, session: session)
        #expect(earlier.points == [SignalPoint(begin, 1)])
    }
}

@Test func catalogProjectionKeepsQuestionOrderVisibilityAndSource() async throws {
    try await withSession { session in
        var book = JournalBook()
        let groups = Group.allCases
        for n in 0..<600 {
            var q = Question(canonical: "Question \(n)")
            q.hidden = n.isMultiple(of: 7)
            q.coachingGroup = groups[n % groups.count].rawValue
            book.questions.append(q)
        }
        var reference = 0
        var indexed = 0
        let before = ContinuousClock().measure {
            for _ in 0..<40 {
                for group in groups {
                    reference += book.visible.filter { $0.section == group }.count
                }
            }
        }
        let catalog = Catalog(value: book, original: nil, owner: session.token)
        let after = ContinuousClock().measure {
            for _ in 0..<40 {
                for group in groups { indexed += catalog.sections[group]?.count ?? 0 }
            }
        }
        #expect(indexed == reference)
        for group in groups {
            #expect(catalog.sections[group] == book.visible.filter { $0.section == group })
        }
        print("Journal sections: 40 passes × 600 questions. Refilter \(before), cached lookup \(after)")
        #expect(try await Catalog.current(catalog, session: session).visible == book.visible)
        let other = try await SourceSession.activate(Source(id: "b", model: "5.0"), in: session.store)
        #expect(try await Catalog.current(catalog, session: other).visible != book.visible)
        await #expect(throws: StorageError.staleSource) {
            try await Catalog.current(catalog, session: session)
        }
    }
}

@Test func scopedDrinkDefaultsPreserveLegacySizeAndDoNotChangePriorDoses() async throws {
    try await withSession { first in
        let original = try await Catalog.load(first)
        let prior = try JSONDecoder().decode(JournalBook.self, from: Data("""
            {"questions":[],"stacks":[],"waterEnabled":true,"serving":360,"bedtime":1380}
            """.utf8))
        #expect(prior.quickAmount(.water) == 360 && prior.quickAmount(.coffee) == nil)
        var book = original.value
        let size = 16.9 * 29.5735295625
        book.serving = size
        book.coffeeServing = 92.5
        let saved = try await original.saving(book, in: first)
        let clock = DayClock(.gmt)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let page = try await JournalDay.load(now, session: first, clock: clock)
        var draft = page.baseline
        draft.note = "Keep me"
        let id = UUID()
        draft.answers[Intake.water.key] = DrinkLog(rows: [Drink(id: id, at: now, amount: size)]).answer
        let stored = try await page.save(draft, session: first)
        #expect(try await page.save(draft, session: first) == stored)
        let reloaded = try await JournalDay.load(now, session: first, clock: clock)
        #expect(reloaded.baseline.drinkLog(.water).rows == [Drink(id: id, at: now, amount: size)])
        #expect(reloaded.baseline.note == draft.note)
        book.serving = 501
        book.coffeeServing = nil
        _ = try await saved.saving(book, in: first)
        #expect(try await first.journal(on: stored.day).answers[Intake.water.key]?.value == size)
        let other = try await SourceSession.activate(Source(id: "second", model: "4.0"), in: first.store)
        let otherBook = try await Catalog.load(other)
        #expect(otherBook.value.serving == 250 && otherBook.value.coffeeServing == nil)
        let back = try await SourceSession.activate(first.source, in: first.store)
        let backBook = try await Catalog.load(back)
        #expect(backBook.value.serving == 501 && backBook.value.coffeeServing == nil)
    }
}

@Test func archiveCanReadStoredWaterButNeverPhoneLogsOrPreferences() async throws {
    try await withSession { session in
        let scope = try await LegacyJournalScope.resolve(session)
        #expect(scope == .none)
    }
    let scope = LegacyJournalScope.archive
    #expect(scope.defaults == nil && LegacyJournalScope.none.defaults == nil)
    let catalog = try JournalBook.legacy(scope.defaults)
    #expect(catalog.serving == JournalBook().serving)
    var entry = JournalEntry(day: "2026-12-19")
    entry.note = "Archive note"
    try entry.addLegacyDrinks(day: "2026-12-18", clock: DayClock(.gmt), water: 730, defaults: scope.defaults)
    #expect(JournalQuestions.totals(entry) == [.hydration: 730])
    #expect(entry.drinkLog(.water).rows.isEmpty)
    #expect(entry.drinkLog(.coffee).rows.isEmpty)
    #expect(entry.note == "Archive note")
}
