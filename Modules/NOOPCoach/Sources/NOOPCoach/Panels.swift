#if os(iOS)
import SwiftUI
import NOOPLogic
@_spi(Coach) import NOOPTraining

private extension View {
    func coachList() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 50)
            .background(Color.black.ignoresSafeArea())
            .toolbarBackground(.black, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
    }
}

struct ConversationTurn: View {
    let message: Message
    let allowActions, saved: Bool
    var showLink = true
    let read: (String) -> Void
    let route: (Destination) -> Void
    let review: (RoutineDraft) -> Void

    var body: some View {
        if message.role == .user {
            VStack(alignment: .leading, spacing: 10) {
                CoachRule()
                Text("You").font(.subheadline.weight(.medium)).foregroundStyle(Ink.muted)
                Text(verbatim: message.body.text)
                    .font(.body)
                    .textSelection(.enabled)
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Coach").font(.subheadline.weight(.medium)).foregroundStyle(Color.white)
                    Spacer()
                    Button { read(message.body.text) } label: {
                        Image(systemName: "speaker.wave.2").foregroundStyle(Ink.muted)
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Read or stop answer")
                }
                Text(verbatim: message.body.text).lineSpacing(4).textSelection(.enabled)
                if let card = message.body.chart { TrendPanel(card: card) }
                if !message.body.evidence.isEmpty {
                    DisclosureGroup("Sources") {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(message.body.evidence, id: \.self) { source in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: source.title).fontWeight(.medium)
                                    Text(verbatim: source.detail).foregroundStyle(Ink.muted)
                                }
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    }
                    .font(.callout).tint(.white).padding(.vertical, 8)
                }
                if allowActions, showLink, let destination = message.body.destination {
                    Button(destination.title, systemImage: "arrow.up.right") { route(destination) }
                        .buttonStyle(.plain).font(.callout.weight(.medium)).frame(minHeight: 44)
                }
                if allowActions, let draft = message.body.routine {
                    let label = draft.days.count > 1 ? "Review plan" : "Review routine"
                    if saved {
                        Label("Saved to Lift", systemImage: "checkmark")
                            .font(.callout.weight(.medium)).frame(minHeight: 44)
                            .accessibilityIdentifier("coach.plan.saved")
                    } else {
                        Button { review(draft) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(label).font(.callout.weight(.medium))
                                    Spacer()
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.muted)
                                }
                                Text("Check the exercises and dates before saving.")
                                    .font(.footnote).foregroundStyle(Ink.muted)
                            }.frame(minHeight: 44).padding(.vertical, 12)
                                .overlay(alignment: .top) { CoachRule() }
                                .overlay(alignment: .bottom) { CoachRule() }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(label)
                            .accessibilityIdentifier("coach.plan.review")
                    }
                }
            }
        }
    }
}

struct PrivacyPanel: View {
    let model: ConversationModel
    @State private var options: CoachPreferences
    @Environment(\.dismiss) private var dismiss

    init(model: ConversationModel) {
        self.model = model
        _options = State(initialValue: model.preferences)
    }

    var body: some View {
        List {
            Section {
                Toggle("Use my records", isOn: $options.personal).tint(Color(white: 0.56))
                Toggle("Journal answers", isOn: $options.journal).disabled(!options.personal).tint(Color(white: 0.56))
                Toggle("Nutrition imports", isOn: $options.nutrition).disabled(!options.personal).tint(Color(white: 0.56))
            } header: {
                Text("Local access").font(.subheadline.weight(.medium)).textCase(nil)
            } footer: {
                Text("Allow readings, workouts and Lift for the selected strap. Journal uses yes or no answers only. Nutrition comes from your local CSV import across straps.")
            }.listRowBackground(Ink.canvas)
            Section {
                Toggle("Coach brief on widgets", isOn: Binding(
                    get: { options.personal && options.widgetBrief == true },
                    set: { options.widgetBrief = $0 }
                )).disabled(!options.personal).tint(Color(white: 0.56))
            } footer: {
                Text("Show a morning or evening suggestion from saved scores. Also requires widget sharing and health details. Chats and Journal entries stay private.")
            }.listRowBackground(Ink.canvas)
            Section {
                Toggle("Use Apple Intelligence", isOn: $options.languageModel).tint(Color(white: 0.56))
                if options.languageModel {
                    TextField("Preferred tone, optional", text: $options.instructions, axis: .vertical)
                        .lineLimit(1...3)
                    Text(DeviceLanguage().available ? "Available on this iPhone" : "Unavailable here. Local answers still work.")
                        .foregroundStyle(Ink.muted).font(.footnote)
                }
            } footer: {
                Text("When available, Apple’s on-device model can match questions to tools and suggest a reflection using your question, tone and the displayed summary. No cloud model is used. Coach can make mistakes.")
            }.listRowBackground(Ink.canvas)
            Section {
                Toggle("Save conversations", isOn: $options.remember).tint(Color(white: 0.56))
            } footer: {
                Text("Temporary chats disappear when you close Coach or change access. Saved conversations stay in this strap’s local library until deleted and can be included in app backups. Changing access does not delete past chats.")
            }.listRowBackground(Ink.canvas)
            Section {
                Text("Dictation requires on-device speech recognition. Microphone audio isn’t saved. Review the transcript before sending. Tap the speaker to hear a reply or stop it.")
                    .font(.subheadline).foregroundStyle(Ink.muted)
            } header: { Text("Voice").font(.subheadline.weight(.medium)).textCase(nil) }
                .listRowBackground(Ink.canvas)
        }
        .coachList().toggleStyle(.switch)
        .navigationTitle("Coach privacy")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    var next = options
                    next.instructions = String(next.instructions.prefix(120))
                    if !next.personal { next.journal = false; next.nutrition = false; next.widgetBrief = false }
                    Task { await model.saveSettings(next); dismiss() }
                }.disabled(model.busy)
            }.plainChrome()
        }
    }
}

struct HistoryPanel: View {
    let model: ConversationModel
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: Conversation?
    @State private var deleteAll = false
    @State private var editing: Conversation?
    @State private var title = ""
    @State private var copyPrompt = false

    var body: some View {
        List {
            if model.library.threads.isEmpty {
                CoachMessage(title: "No saved chats", detail: "Enable saving in Coach privacy to keep future chats.")
                    .listRowBackground(Ink.canvas)
            } else {
                ForEach(model.library.sorted) { chat in
                    Button {
                        model.select(chat)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                if chat.pinned { Image(systemName: "pin.fill").foregroundStyle(Color.white) }
                                Text(verbatim: chat.title).foregroundStyle(.primary).lineLimit(2)
                            }
                            HStack {
                                if chat.legacy { Text("2.0.4 · Read only") }
                                Text(chat.updatedAt, format: .dateTime.month().day().year())
                            }.font(.caption).foregroundStyle(Ink.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 6)
                            .contentShape(Rectangle())
                    }
                    .listRowBackground(Ink.canvas)
                    .contextMenu {
                        Button("Rename", systemImage: "pencil") {
                            title = chat.title
                            editing = chat
                        }
                        ShareLink(item: chat.transcript, subject: Text(chat.title)) {
                            Label("Share transcript", systemImage: "square.and.arrow.up")
                        }
                        Button(chat.pinned ? "Unpin" : "Pin", systemImage: "pin") {
                            Task { await model.pin(chat) }
                        }
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = chat }
                    }
                    .swipeActions(edge: .leading) {
                        Button(chat.pinned ? "Unpin" : "Pin", systemImage: "pin") {
                            Task { await model.pin(chat) }
                        }.tint(Color(white: 0.4))
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Delete", systemImage: "trash", role: .destructive) { deleting = chat }
                    }
                }
                Button("Delete saved chats", role: .destructive) { deleteAll = true }
            }
            if !model.library.legacyImported {
                Section {
                    Button("Find 2.0.4 chats") {
                        Task {
                            await model.findPrevious()
                            copyPrompt = !model.importing.isEmpty
                        }
                    }
                } footer: {
                    Text("Only matching history for this database and strap can be copied. The 2.0.4 original stays untouched.")
                }.listRowBackground(Ink.canvas)
            }
            if let notice = model.notice { Text(notice).foregroundStyle(Ink.muted) }
        }
        .disabled(model.busy)
        .coachList()
        .navigationTitle("Conversations").navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }.plainChrome() }
        .alert("Rename chat", isPresented: Binding(
            get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { target in
            TextField("Title", text: $title)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let newTitle = title
                Task { await model.rename(target, to: newTitle) }
            }
        }
        .confirmationDialog("Delete this saved chat?", isPresented: Binding(
            get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible,
                            presenting: deleting) { target in
            Button("Delete", role: .destructive) { Task { await model.remove(target) } }
        }
        .confirmationDialog("Delete all saved Coach chats for this strap?", isPresented: $deleteAll, titleVisibility: .visible) {
            Button("Delete all chats", role: .destructive) { Task { await model.remove(nil) } }
        }
        .confirmationDialog("Copy \(model.importing.count) conversations and notes?", isPresented: $copyPrompt, titleVisibility: .visible) {
            Button("Copy into Coach") { Task { await model.copyPrevious() } }
            Button("Cancel", role: .cancel) { model.importing = [] }
        } message: {
            Text("These records may contain personal information. They will stay read only and won’t grant access to your health records.")
        }
    }
}

struct ToolPanel: View {
    @Environment(\.dismiss) private var dismiss
    let ask: (String) -> Void
    var body: some View {
        List(CoachTool.allCases, id: \.rawValue) { tool in
            Button { ask(tool.example) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Text(tool.label).font(.caption).foregroundStyle(Ink.muted)
                    Text(tool.example).foregroundStyle(.primary)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                    .contentShape(Rectangle())
            }.listRowBackground(Ink.canvas).accessibilityHint("Ask Coach")
        }.coachList().navigationTitle("Ask Coach").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }.plainChrome() }
    }
}

struct RoutinePanel: View {
    let model: ConversationModel
    @Environment(\.dynamicTypeSize) private var type
    let draft: RoutineDraft
    @State private var days: [ReviewedRoutine]
    @State private var dates: [Date]
    @State private var schedule = false
    @State private var sets: Int
    @State private var reps: String
    @State private var rest: Int
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(model: ConversationModel, draft: RoutineDraft) {
        self.model = model
        self.draft = draft
        _days = State(initialValue: draft.days)
        _dates = State(initialValue: draft.dates(start: .now, clock: .init()))
        _sets = State(initialValue: draft.sets)
        _reps = State(initialValue: draft.reps)
        _rest = State(initialValue: draft.rest)
    }

    private var issue: String? {
        let titles = days.map { $0.title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        guard titles.allSatisfy({ !$0.isEmpty && $0.count <= 128 }), Set(titles).count == titles.count else {
            return "Give each routine a different title of up to 128 characters."
        }
        guard schedule else { return nil }
        let calendar = Calendar.current
        let occupied = Set((model.training?.scheduled ?? []).map { calendar.startOfDay(for: $0.date) })
        for i in dates.indices {
            if dates[i] < calendar.startOfDay(for: .now) || (i > 0 && dates[i] <= dates[i-1]) {
                return "Choose future days in order, starting today or later."
            }
            if occupied.contains(dates[i]) {
                return "\(dates[i].formatted(date: .abbreviated, time: .omitted)) already has a plan. Choose another day."
            }
        }
        return nil
    }

    private func date(_ i: Int) -> Binding<Date> {
        Binding(get: { dates[i] }, set: { day in
            let start = Calendar.current.startOfDay(for: day)
            if i == 0 { dates = draft.dates(start: start, clock: .init()) }
            else { dates[i] = start }
        })
    }

    var body: some View {
        let warning = issue ?? (reps.isEmpty ? "Enter a rep count or range." : nil)
        VStack(spacing: 0) {
            header(canSave: warning == nil)
            if let feedback = warning ?? error {
                Text(feedback).font(.footnote).foregroundStyle(Ink.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.bottom, 10)
            }
            CoachRule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    calendar
                    targets
                    ForEach(days.indices, id: \.self) { i in
                        session(i)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8).padding(.bottom, 24)
                .disabled(model.busy)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .background(Ink.canvas.ignoresSafeArea())
        .toolbar(.hidden, for: .navigationBar)
        .interactiveDismissDisabled(model.writing)
    }

    private func header(canSave: Bool) -> some View {
        let cancel = Button { dismiss() } label: {
            Image(systemName: "xmark").font(.body.weight(.medium))
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel("Cancel")
        .disabled(model.writing)
        let title = Text(days.count > 1 ? "Review plan" : "Review routine")
            .font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
        let save = Button {
            Task {
                if await model.saveRoutine(draft, days: days, dates: schedule ? dates : nil,
                                           sets: sets, reps: reps, rest: rest) { dismiss() }
                else { error = CoachError.training.localizedDescription }
            }
        } label: {
            Text(schedule ? "Save and schedule" : "Save to Lift")
                .font(.subheadline.weight(.medium)).multilineTextAlignment(.trailing)
                .frame(minHeight: 44).contentShape(.rect)
        }
        .disabled(!canSave || model.busy)
        .accessibilityIdentifier("coach.plan.save")

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                cancel
                title.fixedSize()
                Spacer(minLength: 0)
                save.fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    cancel
                    Spacer(minLength: 8)
                    save
                }
                title.padding(.leading, 12)
            }
        }
        .buttonStyle(.plain)
        .padding(.leading, 8).padding(.trailing, 20).padding(.vertical, 6)
    }

    private var calendar: some View {
        VStack(alignment: .leading, spacing: 3) {
            Toggle("Add to Lift calendar", isOn: $schedule)
                .font(.body.weight(.medium)).tint(Color(white: 0.66)).frame(minHeight: 44)
                .accessibilityIdentifier("coach.plan.calendar")
            if schedule {
                Text(days.count > 1 ? "Moving the first date shifts all sessions. No reminders." : "No reminders will be set.")
                    .font(.footnote).foregroundStyle(Ink.muted)
            }
        }
    }

    private var targets: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(draft.mode ?? "Targets").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
            if let minutes = draft.minutes {
                Text("\(minutes) min target, including a 5 min warm-up")
                    .font(.footnote).foregroundStyle(Ink.muted).padding(.top, 4)
            }
            CoachRule().padding(.top, 12)
            Stepper(value: $sets, in: 1...12) {
                Text(sets == 1 ? "1 set per exercise" : "\(sets) sets per exercise")
            }
            .frame(minHeight: 46)
            CoachRule()
            LabeledContent("Reps") {
                TextField("Reps or range", text: $reps).multilineTextAlignment(.trailing)
                    .foregroundStyle(.white).textFieldStyle(.plain)
                    .accessibilityLabel("Reps or range").frame(minHeight: 46)
            }
            CoachRule()
            Stepper("Rest · \(rest) seconds", value: $rest, in: 0...600, step: 15)
                .frame(minHeight: 46)
        }
        .font(.callout).monospacedDigit()
    }

    private func session(_ i: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            CoachRule().padding(.bottom, 14)
            Text("Session \(i + 1) of \(days.count)")
                .font(.caption.weight(.medium)).foregroundStyle(Ink.muted)
                .accessibilityAddTraits(.isHeader)
            TextField("Routine title", text: $days[i].title, axis: .vertical)
                .font(.body.weight(.medium)).textFieldStyle(.plain)
                .accessibilityLabel("Session \(i + 1) title")
                .padding(.trailing, 24).frame(minHeight: 44)
                .overlay(alignment: .trailing) {
                    Image(systemName: "pencil").font(.subheadline).foregroundStyle(Ink.muted)
                        .accessibilityHidden(true).allowsHitTesting(false)
                }
            if schedule {
                DatePicker(i == 0 ? "Start" : "Date", selection: date(i),
                           in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
                    .font(.callout).frame(minHeight: 44).padding(.bottom, 6)
                    .accessibilityLabel("Session \(i + 1) date")
            }
            ForEach(days[i].movements) { item in
                HStack(spacing: 12) {
                    if !type.isAccessibilitySize {
                        CoachExerciseArtwork(id: item.id, name: item.name, dimension: 44)
                    }
                    Text(verbatim: item.name).font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 4)
            }
        }
    }
}
#endif
