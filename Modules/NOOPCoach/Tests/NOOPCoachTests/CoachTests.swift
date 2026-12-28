import Foundation
import Testing
import NOOPLogic
import NOOPStorage
import NOOPPipeline
@_spi(Coach) import NOOPTraining
@testable import NOOPCoach

private let date = Date(timeIntervalSince1970: 1_735_689_600)
private let clock = DayClock(.gmt)

@Test func toolExamplesResolveOffline() throws {
    #expect(CoachTool.allCases.count == 14)
    for capability in CoachTool.allCases {
        let q = try Question(capability.example, date: date, clock: clock)
        #expect(q.tool == capability)
    }
}

@Test func authorizationDefaultsClosed() {
    let prefs = CoachPreferences()
    #expect(CoachTool.allCases.filter { $0.allowed(prefs) } == [.diagnostics, .guide])
    var scoped = prefs
    scoped.personal = true
    #expect(!CoachTool.nutrition.allowed(scoped))
    #expect(!CoachTool.journal.allowed(scoped))
}

private func fixture(_ block: @Sendable (SourceSession) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("NOOPCoach-\(UUID())")
    let database = try await StoreLocation.open(under: root)
    do {
        let session = try await SourceSession.activate(Source(id: "alpha", model: "WHOOP 5", peripheralID: UUID()), in: database)
        try await block(session)
    } catch {
        await database.close()
        try? FileManager.default.removeItem(at: root)
        throw error
    }
    await database.close()
    try FileManager.default.removeItem(at: root)
}

private func summary(_ offset: Int = 0, recovery: Double = 70, hrv: Double = 45) -> DaySummary {
    var row = DaySummary(day: clock.key(clock.shifted(date, by: offset)), model: "test-model", recovery: recovery,
                         strain: 50, sleepScore: 89, metrics: ["sleepNeed": 480, "target": 10])
    row.hrv = hrv
    row.totalSleepMin = 390
    row.restingHR = 51
    return row
}

private func question(_ prompt: String) throws -> Question {
    try Question(prompt, date: date, clock: clock)
}

@Test func scopeAndLimits() throws {
    #expect(throws: CoachError.self) { try question("   ") }
    #expect(throws: CoachError.self) { try question(String(repeating: "o", count: 1201)) }
    #expect(try question("Average HRV last 104 weeks").days == 30)
    #expect(try question("Compare recovery over 2 weeks").days == 14)
    #expect(try question("Do I need medication?").isSafetySensitive)
    #expect(try question("Show my HRV on 2024-08-03").day == clock.start("2024-08-03"))
    #expect(try question("What changed yesterday?").day == clock.start("2024-12-31"))
    let followup = try Question("What about last week?", date: date, clock: clock, prior: question("How did I sleep?"))
    #expect(followup.measure == .sleepMinutes)
}

@Test func proactivePromptsRespectSourceDate() {
    let earlier = (-7 ... -1).map { summary($0) }
    let quiet = Question.suggestions(earlier, for: clock.key(date))
    #expect(!quiet.contains("Is my HRV trending down?"))
    var day = summary(0, recovery: 27, hrv: 33)
    day.totalSleepMin = 312
    let custom = Question.suggestions(earlier + [day], for: day.day)
    #expect(custom.count == 4)
    #expect(custom.first == "What changed in my recovery?")
    #expect(custom.contains("Is my HRV trending down?"))
    #expect(custom.last == "How did I sleep?")
}

@Test func dayEvidenceAndExactDates() throws {
    let key = clock.key(date)
    let actual = LocalTools.daily([summary()], question: try question("Brief"), tool: .day, from: key, key: key)
    #expect(actual.text.contains("70%"))
    #expect(actual.text.contains(Measure.strain.display(10.5)))
    #expect(actual.text.contains("inside"))
    #expect(actual.evidence.first?.detail == "test-model")
    let missing = LocalTools.daily([summary(-1)], question: try question("Brief"), tool: .day, from: key, key: key)
    #expect(!missing.text.contains("70%"))
    #expect(missing.destination == .device)
    let sleep = LocalTools.daily([summary()], question: try question("How did I sleep?"), tool: .sleep, from: key, key: key)
    #expect(sleep.text.contains("1h 30m"))
}

@Test func comparisonNeverCountsAbsentAsZero() throws {
    let rows = [summary(-9, hrv: 50), summary(-1, hrv: 55), summary(0, hrv: 65)]
    let query = try question("Compare my HRV this week")
    let answer = LocalTools.daily(rows, question: query, tool: .trend,
                                  from: clock.key(clock.shifted(date, by: -6)), key: clock.key(date))
    #expect(answer.text.contains("60 ms"))
    #expect(answer.text.contains("50 ms"))
    #expect(answer.text.contains("2 of 7"))
}

@Test func explicitAnswersOnlyAndNoFreeText() {
    let rows = (0..<10).map { summary(-$0, recovery: $0 < 5 ? 80 : 55) }
    let entries = rows.enumerated().map { i, row in
        JournalEntry(day: row.day, note: "private", answers: [
            "Stretch": JournalAnswer(yes: i < 5, note: "sensitive"),
            "noop.3/journal/mood": JournalAnswer(yes: i < 5)
        ])
    }
    let report = LocalTools.journal(entries, days: rows, key: clock.key(date), text: "")
    #expect(report.text.contains("Next-wake Recovery"))
    #expect(report.text.contains("80%"))
    #expect(report.text.contains("55%"))
    #expect(!report.text.contains("private"))
    #expect(!report.text.contains("sensitive"))
    #expect(!report.text.contains("mood"))
    let tooFew = LocalTools.journal(Array(entries.dropFirst()), days: rows, key: clock.key(date), text: "")
    #expect(!tooFew.text.contains("80%"))
    let duplicate = LocalTools.journal(Array(entries.dropFirst()) + [entries[1]], days: rows, key: clock.key(date), text: "")
    #expect(!duplicate.text.contains("80%"))
}

@Test func nutritionUnitsAndMissing() {
    let food = LocalTools.nutrition(["a": ["protein_g": 100, "calories_in": 2000],
                                     "b": ["protein_g": 80, "carbs_g": -2]], range: "This week")
    #expect(food.text.contains("90 g from 2 days"))
    #expect(!food.text.contains("Carbohydrates"))
    #expect(!food.personal) // Only the authorized dispatcher publishes a personal reply.
}

@Test func readBlockAndStaleToken() async throws {
    try await fixture { active in
        try await active.store.save(summary(), for: active.token)
        let tools = LocalTools(session: active, clock: clock, training: nil, preferences: .init())
        let locked = try await tools.ask(question("my day"), via: .day, model: false)
        #expect(!locked.text.contains("70%"))
        #expect(!locked.personal)
        let other = try await SourceSession.activate(Source(id: "beta", model: "WHOOP 4", peripheralID: UUID()), in: active.store)
        _ = try await SourceSession.activate(active.source, in: other.store)
        await #expect(throws: StorageError.staleSource) {
            try await tools.ask(question("explain HRV"), via: .guide, model: false)
        }
    }
}

@Test func trainingLoadAnswersUseCalibratedHistoryWithoutLeakingEarlierDays() async throws {
    try await fixture { session in
        let options = CoachPreferences(personal: true)
        try await CoachStore.shared.save(options, in: session)
        let tools = LocalTools(session: session, clock: clock, training: nil, preferences: options)
        // Enough history even for the first prior comparison day. The
        // scalar on the last day is deliberately stale and cannot win.
        for i in -80...0 {
            var row = DaySummary(day: clock.key(clock.shifted(date, by: i)), model: "2.0.4",
                                 strain: 50, strainVersion: i == -1 ? nil : 2)
            if i == 0 { row.metrics["trainingLoad"] = 19 }
            try await session.store.save(row, for: session.token)
        }
        let expected = try await session.trainingLoadSeries(through: date, clock: clock)
        let load = try #require(expected.current.load)
        let current = try await tools.ask(question("How is my training load?"), via: .load, model: false)
        #expect(current.text.contains("7-day load \(Measure.trainingLoad.display(load.acute))"))
        #expect(current.text.contains("42-day load \(Measure.trainingLoad.display(load.chronic))"))
        let missing = try await tools.ask(question("Training load yesterday"), via: .load, model: false)
        #expect(!missing.text.contains("42-day load"))
        #expect(missing.text.contains("14 measured days"))
        let compare = try question("Compare my training load over 30 days")
        #expect(compare.tool == .trend && compare.measure == .trainingLoad)
        let reply = try await tools.ask(compare, via: .trend, model: false)
        #expect(reply.text.contains("29 of 30 days"))
        #expect(reply.text.contains("from 30 readings"))
        #expect(reply.chart?.days.count == 30)
        #expect(reply.chart?.days.last?.value == load.acute)
        #expect(reply.chart?.days[28].value == nil)
        #expect(reply.destination == .trend(.trainingLoad))
    }
}

@Test func sourceIsolationRevisionAndNoReset() async throws {
    try await fixture { active in
        let store = CoachStore()
        let empty = try await store.load(active)
        var library = empty
        library.insert(Conversation(title: "My session"))
        let updated = try await store.save(library, in: active)
        #expect(updated.revision == 1)
        #expect(try await store.load(active) == updated)
        await #expect(throws: CoachError.self) { try await store.save(empty, in: active) }
        try await store.save(CoachPreferences(personal: true), in: active)
        let other = try await SourceSession.activate(Source(id: "beta", model: "WHOOP 4", peripheralID: UUID()), in: active.store)
        #expect(try await store.load(other).threads.isEmpty)
        #expect(try await !store.options(other).personal)
        await #expect(throws: StorageError.staleSource) { try await store.save(updated, in: active) }
        let back = try await SourceSession.activate(active.source, in: active.store)
        #expect(try await store.load(back) == updated)
    }
}

@Test func legacyConversionOwnerAndFloor() throws {
    let line = UUID(), thread = UUID()
    let bytes = Data("""
    {"version":1,"sourceID":"origin","conversations":[
      {"id":"\(thread)","updatedAt":42,"pinned":true,"title":"My session","messages":[
        {"id":"\(UUID())","role":"user","text":"cleared","createdAt":0},
        {"id":"\(line)","role":"assistant","text":"saved","createdAt":39,"cards":[{"action":"ignored"}],
        "evidence":[{"title":"HRV","detail":"dated record","source":"source"}]}]}],
      "historyFloor":1,"memories":[{"text":"goal","category":"goals","enabled":true,"updatedAt":45}]}
    """.utf8)
    #expect(throws: CoachError.self) { try LegacyHistory.convert(bytes, owner: "other") }
    let chats = try LegacyHistory.convert(bytes, owner: "origin")
    #expect(chats.count == 2)
    #expect(chats[0].legacy)
    #expect(chats[0].pinned)
    #expect(chats[0].messages.map(\.id) == [line])
    #expect(chats[0].messages[0].body.evidence.first?.title == "HRV")
    #expect(chats[0].messages[0].body.destination == nil)
}

private struct MockLanguage: CoachLanguage {
    var available: Bool { true }
    let line: String
    func tool(for question: String) async throws -> CoachTool? { .day }
    func observation(question: String, facts: String, preferences: String,
                     deliver: @Sendable (String) async throws -> Void) async throws {
        try await deliver(line)
    }
}

private actor Events {
    var total = 0
    func record(_ event: CoachEvent) {
        if case .reply = event { total += 1 }
    }
}

@Test func streamFactsThenBoundedReflection() async throws {
    try await fixture { active in
        try await active.store.save(summary(), for: active.token)
        let tools = LocalTools(session: active, clock: clock, training: nil,
                               preferences: CoachPreferences(personal: true))
        try await CoachStore.shared.save(tools.preferences, in: active)
        let events = Events()
        let engine = Responder(tools: tools, language: MockLanguage(line: "How did that effort feel?"))
        let answer = try await engine.respond(question("Brief")) { await events.record($0) }
        #expect(answer.text.contains("70%"))
        #expect(answer.text.hasSuffix("How did that effort feel?"))
        #expect(await events.total == 2)
        let bad = Responder(tools: tools, language: MockLanguage(line: "Did your recovery reach 99%?"))
        let grounded = try await bad.respond(question("Brief")) { _ in }
        #expect(!grounded.text.contains("99%"))
        let warning = try await engine.respond(question("Diagnose my symptoms")) { _ in }
        #expect(warning.evidence.isEmpty)
        #expect(!warning.text.contains("70%"))
    }
}

@Test @MainActor func temporaryChatsDoNotPersist() async throws {
    try await fixture { session in
        let model = await ConversationModel(session: session, date: date, training: nil, clock: clock)
        await model.load()
        await model.submit("Explain HRV")
        for _ in 0..<200 where await model.working { try await Task.sleep(for: .milliseconds(5)) }
        #expect(await model.thread.messages.count == 2)
        #expect(try await session.data(in: "coach", for: "library") == nil)
        await model.saveSettings(CoachPreferences(remember: true))
        await model.submit("Explain Strain")
        for _ in 0..<200 where await model.busy { try await Task.sleep(for: .milliseconds(5)) }
        #expect(try await CoachStore.shared.load(session).threads.count == 1)
        await model.remove(nil)
        #expect(try await CoachStore.shared.load(session).threads.isEmpty)
    }
}

private struct Revocation: CoachLanguage {
    var available: Bool { true }
    let source: SourceSession
    func tool(for question: String) async throws -> CoachTool? { .day }
    func observation(question: String, facts: String, preferences: String,
                     deliver: @Sendable (String) async throws -> Void) async throws {
        try await CoachStore.shared.save(CoachPreferences(), in: source)
        try await deliver("How did that effort feel?")
    }
}

@Test func revocationPreventsLateModelOutput() async throws {
    try await fixture { active in
        try await active.store.save(summary(), for: active.token)
        let settings = CoachPreferences(personal: true)
        try await CoachStore.shared.save(settings, in: active)
        let tools = LocalTools(session: active, clock: clock, training: nil, preferences: settings)
        let events = Events()
        let engine = Responder(tools: tools, language: Revocation(source: active))
        await #expect(throws: CoachError.self) {
            try await engine.respond(question("brief")) { await events.record($0) }
        }
        #expect(await events.total == 1)
        await #expect(throws: CoachError.self) { try await tools.ask(question("brief"), via: .day, model: true) }
        #expect(try await sessionHistory(active).isEmpty)
    }
}

private func sessionHistory(_ session: SourceSession) async throws -> [Conversation] {
    try await CoachStore.shared.load(session).threads
}

@Test func unsupportedVersionsDoNotOverwriteOriginal() async throws {
    try await fixture { active in
        let original = Data(#"{"version":99,"threads":[],"legacyImported":false,"revision":0}"#.utf8)
        try await active.set(original, in: "coach", for: "library")
        await #expect(throws: CoachError.self) { try await CoachStore.shared.load(active) }
        await #expect(throws: CoachError.self) { try await CoachStore.shared.save(CoachLibrary(), in: active) }
        #expect(try await active.data(in: "coach", for: "library") == original)
    }
}

@Test func noZoneInterpolationOrPrivateNotes() async throws {
    try await fixture { active in
        let settings = CoachPreferences(personal: true)
        try await CoachStore.shared.save(settings, in: active)
        let tools = LocalTools(session: active, clock: clock, training: nil, preferences: settings)
        var item = StoredWorkout(id: UUID(), start: date, end: date.addingTimeInterval(600), sport: "Run",
                                 origin: "test", duration: 600, strain: 50, notes: "private",
                                 zonesJSON: "[0,10,20,30,0,0]")
        let report = tools.workout([item], zones: true, range: "recent")
        #expect(report.text.contains("50%"))
        #expect(!report.text.contains("private"))
        #expect(report.destination == .workout(item.id))
        #expect(tools.workout([item], zones: false, range: "recent").text.contains(Measure.strain.display(10.5)))
        item.zonesJSON = "[0,10,20,30,0,-10]"
        #expect(!tools.workout([item], zones: true, range: "recent").text.contains("50%"))
        item.origin = "whoop"
        item.zonesJSON = #"{"z1":20,"zone3":0,"z4":30}"#
        let imported = tools.workout([item], zones: true, range: "recent")
        #expect(imported.text.contains("Zone 1 · 20%"))
        #expect(imported.text.contains("Zone 2 · Not reported"))
        #expect(imported.text.contains("Zone 3 · 0%"))
        #expect(imported.text.contains("Zone 4 · 30%"))
        #expect(!imported.text.contains("Below Z1"))
        #expect(!imported.text.contains("private"))
        #expect(imported.destination == .workout(item.id))
    }
}

@Test func partialWhoopCSVPreservesOriginalSharesAndMissingZones() async throws {
    try await fixture { session in
        let options = CoachPreferences(personal: true)
        try await CoachStore.shared.save(options, in: session)
        let tools = LocalTools(session: session, clock: clock, training: nil, preferences: options)
        var item = StoredWorkout(id: UUID(), start: date, end: date.addingTimeInterval(600), sport: "Running",
                                 origin: "import.whoop", duration: 600, notes: "private",
                                 zonesJSON: "[0,120,0,0,180,0]")
        let answer = tools.workout([item], zones: true, range: "today")
        #expect(answer.text.contains("Zone 1 · 20%"))
        #expect(answer.text.contains("Zone 4 · 30%"))
        #expect(answer.text.contains("Zone 2 · Not reported"))
        #expect(!answer.text.contains("Below Z1") && !answer.text.contains("private"))
        #expect(answer.destination == .workout(item.id))
        for invalid in ["[0,0,0,0,0,0]", "[0,601,0,0,0,0]", "[6,120,0,0,180,0]"] {
            item.zonesJSON = invalid
            #expect(tools.workout([item], zones: true, range: "today").text.contains("No recorded zone split"))
        }
    }
}

@Test func dispatchAllFourteenWithSparseStorage() async throws {
    try await fixture { source in
        let prefs = CoachPreferences(personal: true, journal: true, nutrition: true)
        try await CoachStore.shared.save(prefs, in: source)
        let tools = LocalTools(session: source, clock: clock, training: nil, preferences: prefs)
        for capability in CoachTool.allCases {
            let reply = try await tools.ask(question(capability.example), via: capability, model: false)
            #expect(!reply.text.isEmpty)
            #expect(!reply.evidence.isEmpty)
            #expect(reply.routine == nil)
        }
    }
}

@Test func weeklyBriefSeparatesAveragesAndNamesPeriods() throws {
    let query = try question("My weekly brief")
    #expect(query.tool == .trend)
    let report = LocalTools.daily([summary(-8, recovery: 10), summary(-1, recovery: 60), summary()],
                                  question: query, tool: .trend, from: "2024-12-26", key: clock.key(date))
    #expect(report.text.contains("65%"))
    #expect(report.text.contains("2 days"))
    #expect(report.evidence.first?.detail.contains("2024-12-26") == true)
}

@Test func transcriptShowsOnlyVisibleEvidence() {
    let reply = Reply(text: "Saved", evidence: [.init(title: "My record", detail: "two readings")],
                      destination: .workout(UUID()), prompt: "internal", personal: true)
    let conversation = Conversation(title: "First", messages: [.init(role: .assistant, body: reply)])
    #expect(conversation.transcript == "First\n\nCoach\nSaved\n• My record · two readings")
}

@Test func staleEditAfterRenameCannotResurrectDeletedChat() async throws {
    try await fixture { session in
        let store = CoachStore()
        var library = CoachLibrary()
        library.insert(Conversation(title: "Saved"))
        let old = try await store.save(library, in: session)
        var fresh = old
        fresh.threads = []
        _ = try await store.save(fresh, in: session)
        await #expect(throws: CoachError.self) { try await store.save(old, in: session) }
        #expect(try await sessionHistory(session).isEmpty)
    }
}

@Test func missingChartDaysStayEmpty() throws {
    let rows = [summary(-7), summary(-3, hrv: 45), summary(0, hrv: 55)]
    let card = try #require(TrendCard(measure: .hrv, through: "2025-01-01", count: 7, rows: rows))
    #expect(card.days.map(\.value) == [nil, nil, nil, 45, nil, nil, 55])
    #expect(card.days.last?.day == "2025-01-01")
    #expect(TrendCard(measure: .hrv, through: "2025-01-01", count: 2, rows: rows) == nil)
}

@Test func shortcutPromptsRespectTheOfflineToolAndConsent() throws {
    let handoffs: [(String, CoachTool)] = [
        ("Give me my morning brief", .day),
        ("Give me an evening summary", .day),
        ("Give me a weekly review", .trend),
        ("Review my last workout", .workout),
        ("How did I sleep last night?", .sleep),
        ("Build a full body strength routine", .exercises),
        ("What routines have I saved?", .routines)
    ]
    for (draft, expected) in handoffs {
        let item = try question(draft)
        #expect(item.tool == expected)
        #expect(!expected.allowed(CoachPreferences()))
        #expect(expected.allowed(CoachPreferences(personal: true)))
    }
}

@Test func initialQuestionDoesNotSubmitOrOverwriteAndFailsClosedOnSourceChange() async throws {
    try await fixture { session in
        let model = await ConversationModel(session: session, date: date, training: nil, clock: clock)
        await model.load()
        await model.offerDraft { "Review my last workout" }
        await model.offerDraft { "Private second draft" }
        #expect(await model.composer == "Review my last workout")
        #expect(await model.thread.messages.isEmpty)
        #expect(await !model.preferences.personal)
        await model.saveSettings(CoachPreferences(personal: true))
        #expect(await model.composer == "Review my last workout")
        #expect(await model.thread.messages.isEmpty)
        await model.saveSettings(CoachPreferences())
        #expect(await model.composer.isEmpty)
        #expect(try await session.data(in: "coach", for: "library") == nil)
        _ = try await SourceSession.activate(Source(id: "beta", model: "WHOOP 4", peripheralID: UUID()), in: session.store)
        await model.offerDraft { "Do not display" }
        #expect(await model.unavailable)
        #expect(await model.composer.isEmpty)
    }
}

@Test func journalRequiresBothGrantsAndMatchesNinetyDayWindow() async throws {
    try await fixture { session in
        let query = try question("Compare my journal habits")
        let options = CoachPreferences(personal: true, journal: true)
        let enabled = LocalTools(session: session, clock: clock, training: nil, preferences: options)
        func saveDay(_ ago: Int, didStretch: Bool) async throws {
            let row = summary(-ago, recovery: didStretch ? 80 : 55)
            try await session.store.save(row, for: session.token)
            let log = JournalEntry(day: row.day, note: "private", answers: ["Stretch": .init(yes: didStretch)])
            try await session.store.save(log, for: session.token)
        }
        for i in 0..<9 { try await saveDay(i, didStretch: i < 4) }
        try await saveDay(90, didStretch: true)
        try await CoachStore.shared.save(options, in: session)
        let short = try await enabled.ask(query, via: .journal, model: false)
        #expect(!short.text.contains("Stretch"))
        try await saveDay(89, didStretch: true)
        let full = try await enabled.ask(query, via: .journal, model: false)
        #expect(full.text.contains("Stretch"))
        #expect(full.text.contains("80% (5 days)"))
        #expect(!full.text.contains("private"))
        for access in [CoachPreferences(personal: true), CoachPreferences(journal: true)] {
            try await CoachStore.shared.save(access, in: session)
            await #expect(throws: CoachError.changed) { try await enabled.ask(query, via: .journal, model: false) }
            let limited = LocalTools(session: session, clock: clock, training: nil, preferences: access)
            let blocked = try await limited.ask(query, via: .journal, model: false)
            #expect(blocked.evidence.isEmpty)
            #expect(!blocked.text.contains("Stretch"))
        }
    }
}

@Test func widgetBriefNeedsSeparateConsentAndNeverCarriesConversationOrJournalText() async throws {
    try await fixture { session in
        let now = date.addingTimeInterval(9 * 3600)
        try await session.store.save(summary(), for: session.token)
        try await session.store.save(JournalEntry(day: clock.key(now), note: "do-not-share"), for: session.token)
        let defaults = CoachPreferences(personal: true, instructions: "do-not-share")
        let prior = try JSONEncoder().encode(defaults)
        #expect(!String(decoding: prior, as: UTF8.self).contains("widgetBrief"))
        try await CoachStore.shared.save(defaults, in: session)
        #expect(try await CoachBrief.current(in: session, now: now, clock: clock) == nil)
        var allowed = defaults
        allowed.widgetBrief = true
        try await CoachStore.shared.save(allowed, in: session)
        let brief = try #require(await CoachBrief.current(in: session, now: now, clock: clock))
        #expect(brief.title == "Morning brief")
        #expect(brief.day == clock.key(now))
        #expect(brief.evidence.contains("70%"))
        #expect(brief.evidence.contains("6h 30m"))
        #expect(brief.text.contains("Sleep"))
        #expect(!(brief.text + brief.evidence).contains("do-not-share"))
        #expect(try await session.data(in: "coach", for: "library") == nil)
        #expect(try await CoachBrief.current(in: session, now: clock.shifted(now, by: 1), clock: clock) == nil)
        allowed.personal = false
        try await CoachStore.shared.save(allowed, in: session)
        #expect(try await CoachBrief.current(in: session, now: now, clock: clock) == nil)
        allowed.personal = true
        try await CoachStore.shared.save(allowed, in: session)
        let second = try await SourceSession.activate(.init(id: "other", model: "WHOOP 4"), in: session.store)
        try await second.store.save(summary(), for: second.token)
        #expect(try await CoachBrief.current(in: second, now: now, clock: clock) == nil)
        _ = try await SourceSession.activate(session.source, in: session.store)
        await #expect(throws: StorageError.staleSource) {
            try await CoachBrief.current(in: session, now: now, clock: clock)
        }
    }
}

@Test func widgetBriefExpiresAtLocalEveningAndMidnightEvenOnShortAndLongDays() throws {
    let local = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    for day in ["2026-03-08", "2026-11-01"] {
        let start = try #require(local.start(day))
        let cutoff = try #require(local.occurrence(17 * 60, on: start))
        let row = DaySummary(day: day, model: "hidden custom model", recovery: 22, strain: 50,
                             metrics: ["target": 10])
        let early = try #require(CoachBrief.make(row, now: start, clock: local))
        #expect(!early.evening)
        #expect(early.text.contains("easier"))
        #expect(early.expiresAt == cutoff)
        let late = try #require(CoachBrief.make(row, now: cutoff, clock: local))
        #expect(late.evening)
        #expect(late.evidence.contains(Measure.strain.display(10.5)))
        #expect(late.text.contains("wind down"))
        #expect(late.expiresAt == local.shifted(start, by: 1))
        #expect(!late.evidence.contains(row.model))
        #expect(CoachBrief.make(row, now: late.expiresAt, clock: local) == nil)
    }
}

@Test func widgetBriefUsesOnlyBoundedObservations() throws {
    let key = clock.key(date)
    var row = DaySummary(day: key, model: "test", recovery: .nan, strain: 110,
                         sleepScore: -1, metrics: ["target": 9, "sleepNeed": 400])
    #expect(CoachBrief.make(row, now: date, clock: clock) == nil)
    row.strain = 0
    let partial = try #require(CoachBrief.make(row, now: date, clock: clock))
    #expect(partial.evidence.contains("Strain"))
    #expect(partial.text.contains("Recovery is missing"))
    row.metrics["asOf"] = date.addingTimeInterval(5).timeIntervalSince1970
    #expect(CoachBrief.make(row, now: date, clock: clock) == nil)
    row.metrics["asOf"] = date.addingTimeInterval(-5).timeIntervalSince1970
    #expect(CoachBrief.make(row, now: date, clock: clock) == nil)
    let evening = date.addingTimeInterval(19 * 3600)
    for time in [date, evening] {
        for recovery: Double in [0, 34, 67, 100] {
            for strain: Double in [0, 45, 100] {
                var item = summary(recovery: recovery)
                item.strain = strain
                let brief = try #require(CoachBrief.make(item, now: time, clock: clock))
                #expect(brief.text.count <= 68)
                #expect(brief.evidence.count <= 44)
            }
        }
    }
}

@Test func explicitBriefQuestionsReturnOnlyOneLocalAnswer() async throws {
    try await fixture { session in
        try await session.store.save(summary(), for: session.token)
        let options = CoachPreferences(personal: true)
        try await CoachStore.shared.save(options, in: session)
        let tools = LocalTools(session: session, clock: clock, training: nil, preferences: options)
        let engine = Responder(tools: tools, language: MockLanguage(line: "How did that effort feel?"))
        for part in ["morning", "evening"] {
            let events = Events()
            let answer = try await engine.respond(question("Give me my \(part) brief")) { await events.record($0) }
            #expect(await events.total == 1)
            #expect(answer.text.contains(part.capitalized + " brief"))
            #expect(answer.text.contains(clock.key(date)))
            #expect(!answer.text.contains("How did that effort feel?"))
            #expect(answer.personal)
        }
        #expect(Question.suggestions([summary()], for: clock.key(date), evening: true)
            .contains("Give me my evening brief"))
    }
}

@MainActor private final class BriefChangeCounter {
    var value = 0
}

@Test func widgetConsentCallbackTracksGrantsAndRevocationsOnly() async throws {
    try await fixture { session in
        let counter = await MainActor.run { BriefChangeCounter() }
        let model = await ConversationModel(session: session, date: date, training: nil, clock: clock,
                                            onPrivacyChange: { counter.value += 1 })
        await model.load()
        #expect(await counter.value == 0)
        var options = CoachPreferences(personal: true, widgetBrief: true)
        await model.saveSettings(options)
        #expect(await counter.value == 1)
        options.instructions = "local only"
        await model.saveSettings(options)
        #expect(await counter.value == 1)
        options.widgetBrief = false
        await model.saveSettings(options)
        #expect(await counter.value == 2)
    }
}

@Test func habitQuestionsMatchWordsAndRequireOneSupportedAnswer() throws {
    let caffeine = "Did you have caffeine late in the day?"
    let alcohol = "Did you drink any alcohol?"
    let rows = (0..<14).map { summary(-$0, recovery: $0 < 7 ? 80 : 55) }
    var entries = rows.enumerated().map { i, row in
        JournalEntry(day: row.day, note: "sauna", answers: [
            caffeine: .init(yes: i < 7),
            alcohol: .init(yes: i >= 7),
            "Coffeehouse visit": .init(yes: i >= 7),
            "Exercise": .init(yes: i < 7)
        ])
    }
    func ask(_ text: String) throws -> String {
        let q = try question(text)
        #expect(q.tool == .journal)
        return LocalTools.journal(entries, days: rows, key: clock.key(date), text: q.text).text
    }
    for phrase in ["Does caffeine affect my recovery?", "What about late coffee?", "Journal: CAFFEINE!",
                   "How does my caffeine intake affect next morning’s recovery?"] {
        let answer = try ask(phrase)
        #expect(answer.contains(caffeine))
        #expect(answer.contains("Yes · 80%"))
        #expect(!answer.contains("Coffeehouse"))
        #expect(!answer.contains(alcohol))
    }
    #expect(try ask("How does drinking alcohol impact Recovery?").contains("Yes · 55%"))
    #expect(try ask("Beer vs recovery?").contains(alcohol))
    #expect(try ask(CoachTool.journal.example).contains("Next-wake Recovery"))
    for prompt in ["Does sauna help recovery?", "Does caffeine or alcohol affect recovery?"] {
        let reply = try ask(prompt)
        #expect(!reply.contains("%"))
        #expect(!reply.contains("Exercise"))
    }
    for i in entries.indices { entries[i].answers["Morning coffee"] = .init(yes: i < 6) }
    let ambiguous = try ask("Does coffee affect my recovery?")
    #expect(ambiguous.contains("Which habit"))
    #expect(ambiguous.contains("Morning coffee"))
    #expect(ambiguous.contains(caffeine))
    #expect(!ambiguous.contains("%"))
    #expect(try ask("Late caffeine and recovery").contains("Yes · 80%"))
    for i in 0..<3 { entries[i].answers.removeValue(forKey: caffeine) }
    let sparse = try ask("Late caffeine and recovery")
    #expect(sparse.contains("at least five"))
    #expect(!sparse.contains("Morning coffee"))
    for i in entries.indices { entries[i].answers["Morning caffeine"] = .init(yes: i >= 7) }
    #expect(try ask("Morning espresso and recovery").contains("Which habit"))
    #expect(try ask("Journal: Morning coffee").contains("Yes · 80%"))
    #expect(try ask("Morning caffeine").contains("Yes · 55%"))
}

@Test func workoutDateLimitsPreserveEmptyDaysAndDatedZoneFollowups() async throws {
    try await fixture { session in
        let options = CoachPreferences(personal: true)
        try await CoachStore.shared.save(options, in: session)
        let tools = LocalTools(session: session, clock: clock, training: nil, preferences: options)
        let before = clock.shifted(date, by: -2)
        let prior = StoredWorkout(id: UUID(), start: before, end: before.addingTimeInterval(600),
                                  sport: "Ride", origin: "test", zonesJSON: "[0,10,20,30,0,0]")
        let current = StoredWorkout(id: UUID(), start: date, end: date.addingTimeInterval(600),
                                    sport: "Run", origin: "test")
        try await session.store.save(prior, for: session.token)
        try await session.store.save(current, for: session.token)
        func ask(_ prompt: String) async throws -> Reply {
            let q = try question(prompt)
            let tool = try #require(q.tool)
            return try await tools.ask(q, via: tool, model: false)
        }
        for prompt in ["Yesterday’s workout", "Average pulse in my workout yesterday",
                       "Review yesterday’s dumbbell workout", "Zones on 2024-12-31"] {
            let result = try await ask(prompt)
            #expect(result.text.contains("No saved workouts"))
            #expect(result.evidence.first?.detail == "2024-12-31")
            #expect(result.destination == .training)
        }
        let exact = try await ask("Review my workout on 2024-12-30")
        #expect(exact.destination == .workout(prior.id))
        let followup = try #require(exact.prompt)
        #expect(try await ask(followup).destination == .workout(prior.id))
        let latest = try await ask("Review my last workout")
        #expect(latest.destination == .workout(current.id))
        #expect(latest.text.contains("2 workouts"))
        #expect(!latest.text.contains("0 timed"))
        #expect(try await ask("Today's workout").evidence.first?.detail == "test · 2025-01-01")
        #expect(try await ask("My workouts over 3 days").text.contains("2 workouts"))
        for prompt in ["Workout on 2024-02-31", "Compare workouts yesterday vs today", "Zones 2024-12-30 and 2025-01-01"] {
            let result = try await ask(prompt)
            #expect(result.destination == nil)
            #expect(result.text.contains("Which day"))
        }
    }
}

@Test func yesterdayIncludesTheWholeLocalDayAcrossClockChanges() async throws {
    try await fixture { session in
        let local = DayClock(try #require(TimeZone(identifier: "America/New_York")))
        let options = CoachPreferences(personal: true)
        try await CoachStore.shared.save(options, in: session)
        let tools = LocalTools(session: session, clock: local, training: nil, preferences: options)
        for (key, hours) in [("2025-03-09", 23), ("2025-11-02", 25)] {
            let first = try #require(local.start(key))
            let next = first.addingTimeInterval(Double(hours * 3600))
            let last = next.addingTimeInterval(-60)
            let workout = StoredWorkout(id: UUID(), start: last, end: next, sport: "Lift", origin: "test")
            try await session.store.save(workout, for: session.token)
            try await session.store.save(StoredWorkout(id: UUID(), start: next, end: next.addingTimeInterval(60),
                                                      sport: "Run", origin: "test"), for: session.token)
            let q = try Question("Yesterday’s workout", date: next, clock: local)
            let reply = try await tools.ask(q, via: .workout, model: false)
            #expect(reply.destination == .workout(workout.id))
            #expect(reply.evidence.first?.detail == "test · " + key)
        }
    }
}

@Test func latestWorkoutIsIndependentOfComparisonWordsAndHistoryCapIsExplicit() async throws {
    try await fixture { session in
        let options = CoachPreferences(personal: true)
        try await CoachStore.shared.save(options, in: session)
        let tools = LocalTools(session: session, clock: clock, training: nil, preferences: options)
        let start = clock.shifted(date, by: -15)
        let first = StoredWorkout(id: UUID(), start: start, end: start.addingTimeInterval(60),
                                  sport: "Walk", origin: "test", averageHR: 97)
        try await session.store.save(first, for: session.token)
        let latest = try question("Average HR on my last workout?")
        let answer = try await tools.ask(latest, via: .workout, model: false)
        #expect(answer.destination == .workout(first.id))
        #expect(answer.text.contains("97 bpm"))
        let week = try await tools.ask(question("Workouts this week"), via: .workout, model: false)
        #expect(week.text.contains("2024-12-26 – 2025-01-01"))
        #expect(week.destination == .training)
        for index in 1...60 {
            let time = start.addingTimeInterval(Double(index * 600))
            let item = StoredWorkout(id: UUID(), start: time, end: time.addingTimeInterval(300),
                                     sport: "Run", origin: "test", duration: 300)
            try await session.store.save(item, for: session.token)
        }
        let capped = try await tools.ask(latest, via: .workout, model: false)
        #expect(capped.text.contains("Latest 60 workouts"))
        #expect(!capped.text.contains("97 bpm"))
    }
}

@Test func liftDraftUsesRequestedSplitEquipmentAndMinuteBudget() async throws {
    let q = try question("Build a 3-day push pull legs plan, 35 minutes, dumbbells")
    #expect(q.tool == .exercises)
    let reply = try await LiftPlanner.draft(q.text)
    let draft = try #require(reply.routine)
    #expect(draft.days.map(\.title) == ["Push · 1", "Pull · 2", "Legs · 3"])
    #expect(draft.minutes == 35)
    #expect(draft.sets == 3)
    #expect(draft.reps == "10")
    for day in draft.days {
        #expect(day.movements.count >= 2)
        #expect(day.movements.contains { $0.name.contains("Dumbbell") })
        #expect(!day.movements.contains { $0.name.contains("bench") })
        #expect(Set(day.movements.map(\.id)).count == day.movements.count)
        #expect(day.movements.count * (45 + 3 * 30 + 2 * 75) <= 30 * 60)
    }
    let bytes = try JSONEncoder().encode(reply)
    #expect(try JSONDecoder().decode(Reply.self, from: bytes) == reply)
    let shorter = try await LiftPlanner.draft("build a four day upper/lower strength split 10min dumbbells only")
    let quick = try #require(shorter.routine)
    #expect(quick.days.map(\.title) == ["Upper · 1", "Legs · 2", "Upper · 3", "Legs · 4"])
    #expect(quick.sets == 1)
    #expect(quick.reps == "6")
    #expect(quick.days.flatMap(\.movements).allSatisfy { $0.name.hasPrefix("Dumbbell") })
    let long = try await LiftPlanner.draft("14 sessions, 180 minutes, full body endurance, no equipment")
    #expect(long.routine?.days.count == 14)
    #expect(long.routine?.reps == "15")
    let core = try await LiftPlanner.draft("draft a core routine 2x/week")
    #expect(core.routine?.days.count == 2)
    #expect(core.routine?.days.first?.movements.allSatisfy { $0.name.contains("crunch") } == true)
}

@Test func plannerDeclinesInvalidRangesAndUnrepresentablePlans() async throws {
    for prompt in ["15 days", "0-day split", "2 sessions 9min", "181 minutes", "20 or 30 minutes", "5 days 3 days", "-2 days", "45–60 min",
                   "plan cardio", "draft rehab", "plan yoga", "3 weeks", "bodyweight and dumbbells only",
                   "legs without squats", "no lunges", "trx only", "machine only", "kettlebells only chest"] {
        let result = try await LiftPlanner.draft(prompt)
        #expect(result.routine == nil, "Unexpected draft for \(prompt)")
    }
}

@Test func proposalDatesUseCivilDaysAndPrePlanChatsStillDecode() async throws {
    let ny = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    let first = try #require(ny.start("2026-03-07"))
    let split = try await LiftPlanner.draft("3 day ppl dumbbells")
    #expect(split.routine?.dates(start: first, clock: ny).map(ny.key) == ["2026-03-07", "2026-03-08", "2026-03-10"])
    let full = try await LiftPlanner.draft("3 day full body")
    #expect(full.routine?.dates(start: first, clock: ny).map(ny.key) == ["2026-03-07", "2026-03-09", "2026-03-11"])
    let old = """
        {"id":"\(UUID())","title":"Older","movements":[{"id":"\(UUID())","name":"Squat"}],"sets":3,"reps":"8–12","rest":90}
        """
    let prior = try JSONDecoder().decode(RoutineDraft.self, from: Data(old.utf8))
    #expect(prior.days.count == 1)
    #expect(prior.days.first?.movements.first?.name == "Squat")
}

@Test func onlyReviewedChatCanCommitAndRevocationStopsPendingPlan() async throws {
    try await fixture { session in
        let training = await TrainingModel()
        await training.configure(load: { _ in nil }, save: { _, _ in }, publish: { _ in }, complete: { _ in })
        await training.restore()
        let initial = await training.savedRoutines
        let prefs = CoachPreferences(personal: true, languageModel: false)
        try await CoachStore.shared.save(prefs, in: session)
        let model = await ConversationModel(session: session, date: date, training: training, clock: clock)
        await model.load()
        let tools = LocalTools(session: session, clock: clock, training: training, preferences: prefs)
        let reply = try await tools.ask(question("Build a 3-day dumbbell plan"), via: .exercises, model: false)
        let draft = try #require(reply.routine)
        let thread = Conversation(title: "Review", messages: [.init(role: .assistant, body: reply)])
        await model.select(thread)
        #expect(await training.savedRoutines == initial)
        #expect(await training.scheduled.isEmpty)
        func save(_ days: [ReviewedRoutine]) async -> Bool {
            await model.saveRoutine(draft, days: days, dates: nil, sets: draft.sets, reps: draft.reps, rest: draft.rest)
        }
        #expect(!(await save(Array(draft.days.reversed()))))
        await model.select()
        #expect(!(await save(draft.days)))
        await model.select(thread)
        try await CoachStore.shared.save(CoachPreferences(), in: session)
        #expect(!(await save(draft.days)))
        #expect(await training.savedRoutines == initial)
        #expect(await training.scheduled.isEmpty)
        try await CoachStore.shared.save(prefs, in: session)
        let next = await ConversationModel(session: session, date: date, training: training, clock: clock)
        await next.load()
        await next.select(thread)
        #expect(await next.saveRoutine(draft, days: draft.days, dates: nil, sets: 2, reps: "8", rest: 60))
        #expect(await training.savedRoutines.count == initial.count + 3)
        #expect(await training.scheduled.isEmpty)
        #expect(!(await next.saveRoutine(draft, days: draft.days, dates: nil, sets: 2, reps: "8", rest: 60)))
    }
}
