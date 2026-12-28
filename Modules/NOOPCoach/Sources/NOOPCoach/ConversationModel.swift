import Foundation
import Observation
import NOOPPipeline
import NOOPLogic
import NOOPStorage
@_spi(Coach) import NOOPTraining

@MainActor @Observable
final class ConversationModel {
    let session: SourceSession
    let date: Date
    let clock: DayClock
    let training: TrainingModel?
    private let reviewID: UUID?
    private(set) var preferences = CoachPreferences()
    private(set) var library = CoachLibrary()
    private(set) var thread = Conversation(title: "")
    private(set) var suggestions: [String] = []
    private(set) var loading = true
    private(set) var writing = false
    private(set) var pending: String?
    private(set) var preview: Message?
    private(set) var unavailable = false
    private(set) var savedRoutines = Set<UUID>()
    var composer = ""
    @ObservationIgnored var locale: Locale = .autoupdatingCurrent
    var notice: String?
    var importing: [Conversation] = []
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private let store: CoachStore
    @ObservationIgnored private let onPrivacyChange: @MainActor () -> Void
    @ObservationIgnored private var previous: Question?

    init(session: SourceSession, date: Date, training: TrainingModel?, clock: DayClock = .init(),
         store: CoachStore = .shared, onPrivacyChange: @escaping @MainActor () -> Void = {}) {
        self.session = session
        self.date = date
        self.training = training
        self.reviewID = training?.reviewID
        self.clock = clock
        self.store = store
        self.onPrivacyChange = onPrivacyChange
    }

    var working: Bool { pending != nil }
    var busy: Bool { working || loading || writing || unavailable }
    var hasModel: Bool { preferences.languageModel && DeviceLanguage().available }

    func load() async {
        guard loading else { return }
        do {
            let options = try await store.options(session)
            let data = try await store.load(session)
            try await session.check()
            preferences = options
            library = data
            try await refreshSuggestions()
            loading = false
        } catch is CancellationError {
            return
        } catch {
            failClosed()
        }
    }

    func verify() async {
        do {
            try await session.check()
            if !loading && !writing {
                let existing = try await store.options(session)
                if existing != preferences { failClosed() }
            }
        }
        catch is CancellationError { return }
        catch { failClosed() }
    }

    private func failClosed() {
        cancel()
        library = CoachLibrary()
        thread = Conversation(title: "")
        previous = nil
        importing = []
        suggestions = []
        unavailable = true
        loading = false
        composer = ""
        preferences = CoachPreferences()
        notice = "Coach couldn’t verify the source or open its local history. Reopen Coach after checking the selected strap. Stored records were kept."
    }

    private func refreshSuggestions() async throws {
        if preferences.personal {
            let key = clock.key(date)
            let first = clock.key(clock.shifted(date, by: -30))
            let rows = try await session.store.days(from: first, through: key, source: session.id)
            guard try await store.options(session) == preferences else { throw CoachError.changed }
            let now = Date()
            let evening = clock.key(now) == key && clock.minute(now) >= 17 * 60
            suggestions = Question.suggestions(rows, for: key, evening: evening)
        } else {
            suggestions = ["How is Strain calculated?", "What is HRV?", "Explain sleep debt", "Which Coach is running?"]
        }
    }

    func select(_ chat: Conversation? = nil) {
        guard !busy else { return }
        thread = chat ?? Conversation(title: "")
        composer = ""
        previous = nil
        if let text = chat?.messages.last(where: { $0.role == .user })?.body.text {
            previous = try? Question(text, date: date, clock: clock)
        }
        notice = nil
    }

    /// Source-scoped, one-shot Shortcuts handoff. Never send, persist,
    /// enable access, or replace the user's text during presentation.
    func offerDraft(_ initialQuestion: @MainActor () -> String?) async {
        guard !busy, !Task.isCancelled else { return }
        await verify()
        guard !busy, !Task.isCancelled, thread.messages.isEmpty, composer.isEmpty,
              let draft = initialQuestion(), !draft.isEmpty else { return }
        composer = draft
    }

    func submit(_ prompt: String? = nil) {
        guard !busy, !thread.legacy else { return }
        let question: Question
        do { question = try Question(prompt ?? composer, date: date, clock: clock, prior: previous) }
        catch { notice = CoachError.empty.localizedDescription; return }
        guard thread.messages.count < 200 else { notice = "Start a new chat to continue."; return }
        composer = ""
        notice = nil
        if thread.messages.isEmpty { thread.title = String(question.raw.prefix(64)) }
        thread.append(.init(role: .user, body: Reply(text: question.raw)))
        previous = question
        pending = "Checking your question"
        let token = UUID()
        generation = token
        let engine = Responder(tools: .init(session: session, clock: clock, training: training, preferences: preferences, locale: locale))
        job = Task { [weak self] in
            do {
                let answer = try await engine.respond(question) { [weak self] event in
                    await self?.didReceive(event, token: token)
                }
                guard let self, self.generation == token else { return }
                try await self.session.check()
                guard self.generation == token else { return }
                self.thread.append(self.preview ?? .init(role: .assistant, body: answer))
                self.preview = nil
                self.pending = nil
                self.job = nil
                if self.preferences.remember {
                    var updated = self.library
                    updated.insert(self.thread)
                    await self.commit(updated)
                }
            } catch {
                guard let self, self.generation == token else { return }
                self.preview = nil
                self.pending = nil
                self.job = nil
                if (error as? StorageError) == .staleSource || error is CoachError { self.failClosed(); return }
                self.notice = "Couldn’t finish this answer. Your records are unchanged."
                self.composer = question.raw
            }
        }
    }

    private func didReceive(_ event: CoachEvent, token: UUID) {
        guard generation == token, !Task.isCancelled else { return }
        switch event {
        case .progress(let status): pending = status
        case .reply(let answer):
            if preview != nil { preview?.body = answer }
            else { preview = .init(role: .assistant, body: answer) }
        }
    }

    func cancel() {
        generation = UUID()
        job?.cancel()
        job = nil
        preview = nil
        if pending != nil, thread.messages.last?.role == .user {
            composer = thread.messages.removeLast().body.text
            previous = thread.messages.last(where: { $0.role == .user }).flatMap {
                try? Question($0.body.text, date: date, clock: clock)
            }
        }
        pending = nil
    }

    func saveSettings(_ settings: CoachPreferences) async {
        guard !busy else { return }
        writing = true
        defer { writing = false }
        do {
            try await store.save(settings, in: session)
            if preferences.personal != settings.personal || preferences.widgetBrief != settings.widgetBrief {
                onPrivacyChange()
            }
            try await session.check()
            if preferences.personal != settings.personal || preferences.journal != settings.journal ||
                preferences.nutrition != settings.nutrition || preferences.remember != settings.remember {
                // A first-time grant must not erase an unsent Shortcut or typed question.
                // Clear drafts when access narrows or they belong to an existing conversation.
                let revoked = (preferences.personal && !settings.personal) ||
                    (preferences.journal && !settings.journal) || (preferences.nutrition && !settings.nutrition) ||
                    (preferences.remember && !settings.remember)
                if revoked || !thread.messages.isEmpty { composer = "" }
                thread = Conversation(title: "")
                previous = nil
            }
            preferences = settings
            try await refreshSuggestions()
        } catch { failClosed() }
    }

    @discardableResult
    private func commit(_ value: CoachLibrary) async -> Bool {
        guard !busy else { return false }
        writing = true
        defer { writing = false }
        do {
            let saved = try await store.save(value, in: session)
            try await session.check()
            library = saved
            return true
        } catch {
            if (error as? StorageError) == .staleSource { failClosed() }
            else { notice = (error as? CoachError)?.localizedDescription ?? "Your latest change couldn’t be saved." }
            return false
        }
    }

    func rename(_ chat: Conversation, to name: String) async {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var copy = library
        guard !clean.isEmpty, let index = copy.threads.firstIndex(where: { $0.id == chat.id }) else { return }
        copy.threads[index].title = String(clean.prefix(80))
        if await commit(copy), thread.id == chat.id { thread.title = copy.threads[index].title }
    }

    func pin(_ conversation: Conversation) async {
        var copy = library
        guard let index = copy.threads.firstIndex(where: { $0.id == conversation.id }) else { return }
        copy.threads[index].pinned.toggle()
        if await commit(copy), thread.id == conversation.id { thread.pinned = copy.threads[index].pinned }
    }

    func remove(_ conversation: Conversation?) async {
        var copy = library
        if let conversation { copy.threads.removeAll { $0.id == conversation.id } }
        else { copy.threads.removeAll() }
        if await commit(copy), conversation == nil || thread.id == conversation?.id { select() }
    }

    func findPrevious() async {
        guard !busy, !library.legacyImported else { return }
        writing = true
        defer { writing = false }
        do {
            importing = try await store.previousLibrary(session)
        } catch {
            if (error as? StorageError) == .staleSource { failClosed(); return }
            notice = (error as? CoachError)?.localizedDescription ?? CoachError.unsupported.localizedDescription
        }
    }

    func copyPrevious() async {
        guard !importing.isEmpty, !library.legacyImported else { return }
        var copy = library
        let existing = Set(copy.threads.map(\.id))
        copy.threads += importing.filter { !existing.contains($0.id) }
        copy.legacyImported = true
        importing = []
        _ = await commit(copy)
    }

    func saveRoutine(_ draft: RoutineDraft, days: [ReviewedRoutine], dates: [Date]?,
                     sets: Int, reps: String, rest: Int) async -> Bool {
        guard !busy, !Task.isCancelled, preferences.personal, !thread.legacy,
              thread.messages.contains(where: { $0.role == .assistant && $0.body.routine == draft }),
              days.elementsEqual(draft.days, by: { $0.id == $1.id && $0.movements == $1.movements }),
              !savedRoutines.contains(draft.id), let training, let reviewID else { return false }
        writing = true
        defer { writing = false }
        do {
            try await session.check()
            guard try await store.options(session) == preferences else { throw CoachError.changed }
            try await session.check()
            let success = await training.saveReviewed(days, dates: dates, sets: sets, reps: reps,
                                                      restSeconds: rest, mode: draft.mode ?? "Hypertrophy",
                                                      source: reviewID)
            try await session.check()
            if success { savedRoutines.insert(draft.id) }
            return success
        } catch { failClosed(); return false }
    }
}
