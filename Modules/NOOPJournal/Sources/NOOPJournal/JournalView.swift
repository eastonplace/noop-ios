#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import NOOPVoice
    import NOOPPipeline
    import NOOPStorage

    public struct JournalView: View {
        let session: SourceSession
        let clock: DayClock
        let units: DisplayUnits
        let features: FeatureChoices
        let compare: JournalHealthComparison?
        let onEditing: @MainActor (Bool) -> Void
        let onSaved: @MainActor (JournalEntry) -> Void
        @State private var showCalendar = false
        @State private var date: Date
        @State private var day: JournalDay?
        @State private var catalog: Catalog?
        @State private var draft = JournalEntry(day: "")
        @State private var previous: JournalEntry?
        @State private var activity: [String: Bool] = [:]
        @State private var failed: String?
        @State private var saving = false
        @State private var dictating = false
        @State private var pending: Date?
        @State private var discarding = false
        @State private var reload = UUID()
        @State private var manager = false
        @State private var collapsed = Set<Group>()
        @State private var intake: Intake?
        @State private var lastDrink: DrinkUndo?
        @Environment(\.locale) private var locale
        @Environment(\.dynamicTypeSize) private var type
        @ScaledMetric(relativeTo: .subheadline) private var dayDiameter = 32.0
        @State private var question: Question?
        @State private var review: ReviewBatch?
        @State private var tag = ""
        @State private var showTags = false
        @Environment(\.dismiss) private var dismiss

        public init(
            session: SourceSession, date: Date = .now, clock: DayClock = DayClock(),
            units: DisplayUnits = DisplayUnits(), features: FeatureChoices = .init(), compare: JournalHealthComparison? = nil,
            onEditing: @escaping @MainActor (Bool) -> Void = { _ in },
            onSaved: @escaping @MainActor (JournalEntry) -> Void = { _ in }
        ) {
            self.session = session
            self.clock = clock
            self.units = units
            self.features = features
            self.compare = compare
            self.onEditing = onEditing
            self.onSaved = onSaved
            _date = State(initialValue: clock.start(of: min(date, Date())))
        }

        private var dirty: Bool { day.map { $0.baseline != draft } ?? false }
        private var protectsDraft: Bool {
            dirty || saving || dictating || manager || showTags || intake != nil || question != nil || review != nil
        }
        private var today: Date { clock.start(of: Date()) }
        private var title: String {
            date == today
                ? "Today"
                : date == clock.shifted(today, by: -1)
                    ? "Yesterday"
                    : date.formatted(.dateTime.month(.abbreviated).day().year())
        }

        public var body: some View {
            ScrollView {
                LazyVStack(spacing: 18) {
                    datePicker
                    if let failed {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(failed).foregroundStyle(Ink.muted)
                            Button { navigate(date) } label: {
                                Text("Reload day").frame(minHeight: 44).contentShape(Rectangle())
                            }
                        }.journalSection()
                    }
                    if let catalog, let day, draft.day == day.original.day {
                        if features.mood { checkIn }
                        if features.hydration || features.caffeine { drinks(catalog.value) }
                        notes(catalog)
                        habits(catalog)
                        NavigationLink {
                            ImpactView(session: session, clock: clock, date: date, questions: catalog.visible).plainBackButton()
                        } label: {
                            HStack {
                                Text("Behavior insights").font(.body.weight(.medium))
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Ink.muted)
                            }.frame(minHeight: 44).contentShape(Rectangle()).journalSection()
                        }.buttonStyle(.plain)
                    } else if failed == nil {
                        ProgressView().accessibilityLabel("Loading Journal").padding(64)
                    }
                }.padding(.horizontal, 16).padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .journalForm().navigationTitle("Journal")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(dirty ? "Cancel" : "Done") { navigate(nil) }.disabled(saving)
                }.plainChrome()
                ToolbarItem(placement: .confirmationAction) {
                    if saving { ProgressView() } else { Button("Save") { save() }.fontWeight(.medium).disabled(!dirty) }
                }.plainChrome()
            }
            .environment(\.timeZone, clock.calendar.timeZone)
            .disabled(saving)
            .interactiveDismissDisabled(dirty || saving || dictating)
            .onChange(of: protectsDraft, initial: true) { _, value in onEditing(value) }
            .task(id: reload) { await load() }
            .onChange(of: session.token) { _, _ in
                dictating = false
                day = nil
                catalog = nil
                draft = JournalEntry(day: "")
                dismiss()
            }
            .confirmationDialog("Discard unsaved changes?", isPresented: $discarding, titleVisibility: .visible) {
                Button("Discard changes", role: .destructive) { changeDay(pending) }
                Button("Keep editing", role: .cancel) {}
            }
            .sheet(isPresented: $dictating) {
                DictationReview(.journal, text: noteText)
            }
            .sheet(isPresented: $manager) {
                if let catalog {
                    BookView(session: session, catalog: catalog, current: draft, units: units, locale: locale, features: features) { self.catalog = $0.presented(caffeine: features.caffeine) }
                }
            }
            .sheet(item: $intake) { kind in
                if let book = catalog?.value {
                    DrinksView(
                        kind: kind, date: date, clock: clock, book: book, units: units, initial: draft.drinkLog(kind),
                        comparison: compare?(kind == .water ? .hydration : .caffeine, date, clock)
                    ) { log in
                        apply(log, kind: kind)
                    }
                }
            }
            .sheet(item: $question) { item in
                FieldEditor(question: item, current: draft.answers[item.id]) { draft.answers[item.id] = $0 }
            }
            .sheet(item: $review) { batch in
                ReviewView(batch: batch, questions: catalog?.value.questions ?? [], current: draft) { draft.apply($0) }
            }
            .alert("Add a tag", isPresented: $showTags) {
                TextField("Travel", text: $tag)
                Button("Add") {
                    if let value = tag.meaningful,
                        !draft.tags.contains(where: { $0.caseInsensitiveCompare(value) == .orderedSame })
                    {
                        draft.tags.append(value)
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
        }

        private func navigate(_ next: Date?) {
            pending = next
            if dirty { discarding = true } else { changeDay(next) }
        }

        private func changeDay(_ next: Date?) {
            dictating = false
            guard let next else {
                dismiss()
                return
            }
            day = nil
            previous = nil
            lastDrink = nil
            activity = [:]
            failed = nil
            date = clock.start(of: next)
            reload = UUID()
        }

        private func load() async {
            let request = reload
            let selected = date
            do {
                async let page = JournalDay.load(selected, session: session, clock: clock)
                let cached = catalog
                async let book = Catalog.current(cached, session: session)
                let (opened, configuration) = try await (page, book)
                guard request == reload, !Task.isCancelled else { return }
                if day == nil {
                    day = opened
                    catalog = configuration.presented(caffeine: features.caffeine)
                    draft = opened.baseline
                }
                var dates: [String: Bool] = [:]
                let priorRows = try await session.store.journals(
                    from: clock.key(clock.shifted(selected, by: -5)),
                    through: clock.key(selected), source: session.id)
                try await session.check()
                guard request == reload else { return }
                for prior in priorRows {
                    guard let wake = clock.start(prior.day) else { continue }
                    dates[clock.key(clock.shifted(wake, by: -1))] = JournalQuestions.hasLog(prior)
                    if prior.day == clock.key(selected) { previous = prior }
                }
                activity = dates
            } catch {
                guard request == reload, !Task.isCancelled else { return }
                failed = Ink.failure(error)
            }
        }

        private func save() {
            guard let day, !saving else { return }
            saving = true
            let record = draft
            Task { @MainActor in
                defer { saving = false }
                do {
                    let saved = try await day.save(record, session: session)
                    try await session.check()
                    onSaved(saved)
                    dismiss()
                } catch { failed = Ink.failure(error) }
            }
        }

        private var datePicker: some View {
            VStack(spacing: 8) {
                HStack {
                    Button {
                        navigate(clock.shifted(date, by: -1))
                    } label: {
                        Image(systemName: "chevron.left").frame(width: 44, height: 44)
                    }.accessibilityLabel("Previous day")
                    Spacer()
                    Button {
                        showCalendar = true
                    } label: {
                        HStack(spacing: 5) {
                            Text(title).font(.body.weight(.medium)).monospacedDigit()
                            Image(systemName: "chevron.down").font(.caption.weight(.medium)).foregroundStyle(
                                Ink.muted)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .popover(isPresented: $showCalendar) {
                            DatePicker(
                                "Choose date",
                                selection: Binding(
                                    get: { date },
                                    set: {
                                        showCalendar = false
                                        navigate($0)
                                    }),
                                in: ...Date.now, displayedComponents: .date
                            ).labelsHidden().datePickerStyle(.graphical).padding(12).presentationCompactAdaptation(
                                .popover)
                        }
                    Spacer()
                    Button {
                        navigate(clock.shifted(date, by: 1))
                    } label: {
                        Image(systemName: "chevron.right").frame(width: 44, height: 44)
                    }.disabled(date >= today).accessibilityLabel("Next day")
                }
                ViewThatFits(in: .horizontal) {
                    week
                    ScrollView(.horizontal) { week }.defaultScrollAnchor(.trailing).scrollIndicators(.hidden)
                }
            }
        }

        private var week: some View {
            HStack(spacing: 0) {
                ForEach(-6...0, id: \.self) { offset in
                    let d = clock.shifted(date, by: offset)
                    let selected = offset == 0
                    let logged =
                        selected ? JournalQuestions.hasLog(draft) : activity[clock.key(d)] == true
                    Button {
                        if !selected { navigate(d) }
                    } label: {
                        VStack(spacing: 6) {
                            Text(d.formatted(.dateTime.weekday(.narrow))).font(.caption.weight(.medium))
                                .foregroundStyle(Ink.muted)
                            Text(d.formatted(.dateTime.day())).font(.subheadline.weight(.medium).monospacedDigit())
                                .foregroundStyle(selected ? Ink.canvas : Ink.accent)
                                .frame(width: dayDiameter, height: dayDiameter)
                                .background(selected ? Ink.accent : Color.clear, in: Circle())
                            Circle().fill(Ink.accent).frame(width: 5, height: 5).opacity(
                                logged ? 1 : 0)
                        }
                        .frame(minWidth: 44, maxWidth: .infinity).padding(.vertical, 5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(d.formatted(.dateTime.weekday(.wide).month().day()))
                        .accessibilityValue(logged ? "Logged" : "Empty")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }

        private var checkIn: some View {
            let labels = ["Low", "Off", "Okay", "Good", "Great"]
            return VStack(alignment: .leading, spacing: 8) {
                Text(date == today ? "How’s today going?" : "How was your day?").font(.body.weight(.medium))
                let choices = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 5))
                choices {
                    ForEach(1...5, id: \.self) { value in
                        let selected = draft.mood == value
                        Button {
                            draft.mood = selected ? nil : value
                        } label: {
                            let choice = type.isAccessibilitySize ? AnyLayout(HStackLayout(spacing: 12))
                                : AnyLayout(VStackLayout(spacing: 4))
                            choice {
                                Text(value.formatted()).font(.title3.monospacedDigit())
                                Text(labels[value - 1]).font(.caption).foregroundStyle(selected ? Ink.accent : Ink.muted)
                            }.frame(maxWidth: .infinity, minHeight: 44, alignment: type.isAccessibilitySize ? .leading : .center)
                                .padding(.vertical, 7)
                                .overlay(alignment: .bottom) {
                                    (selected ? Ink.accent : Ink.rule).frame(height: selected ? 2 : 1)
                                }
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }

        private func apply(_ log: DrinkLog, kind: Intake) {
            if let change = DrinkUndo(applying: log, kind: kind, to: &draft) { lastDrink = change }
        }

        // The editor keeps its original precision and canonical value.
        private func amountLabel(_ value: Double, measure: DrinkAmount) -> String {
            let ounces = units.converted(value, .hydration)
            if measure.kind == .water, !units.metric, ounces >= 0.1 {
                return ounces.formatted(.number.locale(locale).precision(.fractionLength(0...1))) + " " + measure.unit
            }
            return measure.display(value) + " " + measure.unit
        }

        private func drinks(_ book: JournalBook) -> some View {
            VStack(spacing: 6) {
                ForEach(Intake.allCases.filter { $0 == .water ? features.hydration : features.caffeine }) { kind in
                    let answer = draft.answers[kind.key]
                    let measure = DrinkAmount(kind: kind, units: units, locale: locale)
                    let amount = book.quickAmount(kind)
                    JournalRow {
                        Button { intake = kind } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(kind.title).font(.body.weight(.medium))
                                    Text(answer?.value.map { amountLabel($0, measure: measure) }
                                        ?? (answer?.yes == true ? "Time logged" : "No entries"))
                                        .font(.subheadline.monospacedDigit()).foregroundStyle(Ink.muted)
                                }
                                Spacer(minLength: 2)
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityHint("Review or edit entries")
                            .accessibilityIdentifier("journal.\(kind.rawValue).review")
                        if date == today {
                            let label = amount.map { amountLabel($0, measure: measure) } ?? "Time only"
                            Button {
                                let now = Date()
                                var editor = DrinkEditor(draft.drinkLog(kind))
                                guard clock.start(of: now) == date,
                                    editor.save(Drink(at: now, amount: amount), kind: kind, replacing: false,
                                                date: date, clock: clock, now: now)
                                else { intake = kind; return }
                                apply(editor.log, kind: kind)
                            } label: {
                                Label(label, systemImage: "plus")
                                    .font(.subheadline.weight(.medium)).monospacedDigit()
                                    .frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .contextMenu {
                                    Button("Edit quick amounts", systemImage: "slider.horizontal.3") { manager = true }
                                }
                                .accessibilityLabel("Add " + kind.title + ", " + label)
                                .accessibilityIdentifier("journal.\(kind.rawValue).add")
                        } else {
                            Button("Add") { intake = kind }.fontWeight(.medium).frame(minHeight: 44)
                        }
                    }
                }
                if let change = lastDrink {
                    HStack {
                        Text(change.kind.title + (dirty ? " updated · Tap Save" : " restored"))
                            .font(.footnote).foregroundStyle(Ink.muted)
                        Spacer()
                        Button("Undo") {
                            change.revert(in: &draft)
                            lastDrink = nil
                        }.fontWeight(.medium).frame(minHeight: 44).accessibilityIdentifier("journal.drink.undo")
                    }
                }
            }.journalSection()
        }

        private var noteText: Binding<String> {
            let selected = draft.day
            return Binding(get: { draft.note ?? "" }, set: { text in
                guard !saving, draft.day == selected, day?.original.day == selected else { return }
                draft.note = text.isEmpty ? nil : text
            })
        }

        private func notes(_ book: Catalog) -> some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Notes").font(.subheadline.weight(.medium))
                    Spacer()
                    Button { dictating = true } label: {
                        Image(systemName: "mic").font(.body).frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dictate a note")
                    .accessibilityHint("Review your words on this iPhone before adding them.")
                    .accessibilityIdentifier("journal-entry-dictate")
                    Button {
                        tag = ""
                        showTags = true
                    } label: {
                        Text("Tag").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }.font(.subheadline)
                }
                TextField(
                    "What stood out?",
                    text: noteText,
                    prompt: Text("What stood out?").foregroundColor(Ink.muted),
                    axis: .vertical
                ).lineLimit(2...8).textFieldStyle(.plain)
                if !draft.tags.isEmpty {
                    ScrollView(.horizontal) {
                        HStack {
                            ForEach(draft.tags, id: \.self) { name in
                                Button {
                                    draft.tags.removeAll { $0 == name }
                                } label: {
                                    HStack {
                                        Text(name)
                                        Image(systemName: "xmark")
                                    }.font(.caption.weight(.medium))
                                        .padding(.horizontal, 10).frame(minHeight: 44).contentShape(Rectangle())
                                }.accessibilityLabel("Remove " + name)
                            }
                        }
                    }.scrollIndicators(.hidden)
                }
                if let text = draft.note?.meaningful {
                    Button {
                        review = ReviewBatch(
                            title: "From your note", items: QuickReview.parse(text, questions: book.visible))
                    } label: {
                        Text("Suggest answers from note").frame(minHeight: 44).contentShape(Rectangle())
                    }.font(.subheadline)
                }
            }.journalSection()
        }

        private func habits(_ book: Catalog) -> some View {
            LazyVStack(spacing: 12) {
                JournalRow {
                    HStack {
                        Text("Habits").font(.subheadline.weight(.medium))
                        let answered = book.progress(draft)
                        Text("\(answered.count)/\(answered.total)").font(.subheadline.monospacedDigit())
                            .foregroundStyle(Ink.muted)
                            .accessibilityLabel("\(answered.count) of \(answered.total) questions answered")
                        Spacer()
                    }
                    HStack {
                        NOOPMenu("Quick log") {
                            NOOPOption("Copy previous day") {
                                if let previous {
                                    review = ReviewBatch(
                                        title: "Previous answers",
                                        items: QuickReview.unanswered(book.visible, entry: draft, previous: previous))
                                }
                            }.disabled(previous == nil)
                            NOOPOption("Mark remaining as no") {
                                review = ReviewBatch(
                                    title: "Mark remaining as no",
                                    items: QuickReview.unanswered(book.visible, entry: draft, previous: nil))
                            }
                            ForEach(book.quickStacks) { stack in
                                NOOPOption(stack.name) {
                                    review = ReviewBatch(title: stack.name, items: stack.items)
                                }
                            }
                        } label: {
                            Text("Quick log").font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        Button {
                            manager = true
                        } label: {
                            Image(systemName: "slider.horizontal.3").frame(width: 44, height: 44)
                        }
                        .accessibilityLabel("Manage Journal")
                    }
                }
                ForEach(Group.allCases, id: \.self) { section in
                    if let items = book.sections[section] {
                        LazyVStack(spacing: 4) {
                            Button {
                                if !collapsed.insert(section).inserted { collapsed.remove(section) }
                            } label: {
                                HStack {
                                    Text(section.rawValue).font(.body.weight(.medium))
                                    Spacer()
                                    Text("\(items.lazy.filter { draft.answers[$0.id] != nil }.count)/\(items.count)")
                                        .font(
                                            .caption.monospacedDigit()
                                        ).foregroundStyle(Ink.muted)
                                    Image(systemName: collapsed.contains(section) ? "chevron.right" : "chevron.down")
                                        .font(.caption)
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            if !collapsed.contains(section) {
                                ForEach(items) { q in
                                    Divider()
                                    row(q)
                                }
                            }
                        }.journalSection()
                    }
                }

            }
        }

        private func row(_ q: Question) -> some View {
            let answer = draft.answers[q.id]
            return JournalRow {
                Button {
                    question = q
                } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(q.title).font(.subheadline).multilineTextAlignment(.leading)
                        if let note = answer?.note { Text(note).font(.caption).foregroundStyle(Ink.muted).lineLimit(2) }
                    }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityHint("Edit answer and notes")
                if q.numeric {
                    Button {
                        question = q
                    } label: {
                        Text((answer?.value?.formatted() ?? "Add") + " " + q.unit)
                            .font(.subheadline.weight(.medium)).monospacedDigit()
                            .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                    }
                } else {
                    HStack(spacing: 6) {
                        ForEach([true, false], id: \.self) { yes in
                            let active = answer?.yes == yes
                            Button {
                                if answer?.value != nil || (active && answer?.note != nil) {
                                    question = q
                                } else {
                                    draft.answers[q.id] = active ? nil : JournalAnswer(yes: yes, note: answer?.note)
                                }
                            } label: {
                                Text(yes ? "Yes" : "No").font(.subheadline.weight(.medium))
                                    .frame(minWidth: 44, minHeight: 44)
                                    .foregroundStyle(active ? Ink.accent : Ink.muted)
                                    .overlay(alignment: .bottom) {
                                        if active { Ink.accent.frame(height: 2) }
                                    }
                                    .contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(q.title + (yes ? " Yes" : " No"))
                                .accessibilityAddTraits(active ? .isSelected : [])
                        }
                    }
                }
            }
        }
    }
#endif
