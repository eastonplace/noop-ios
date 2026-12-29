#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import NOOPPipeline
    import NOOPStorage

    struct BookView: View {
        let session: SourceSession
        let catalog: Catalog
        let current: JournalEntry
        let done: (Catalog) -> Void
        let features: FeatureChoices
        let water: DrinkAmount
        let caffeine: DrinkAmount
        @State private var vessel: String
        @State private var dose: String
        @State private var book: JournalBook
        @State private var saving = false
        @State private var failure: String?
        @State private var field: Question?
        @State private var stack: Stack?
        @Environment(\.dismiss) private var dismiss

        init(session: SourceSession, catalog: Catalog, current: JournalEntry, units: DisplayUnits,
             locale: Locale, features: FeatureChoices, done: @escaping (Catalog) -> Void) {
            let water = DrinkAmount(kind: .water, units: units, locale: locale)
            let caffeine = DrinkAmount(kind: .coffee, units: units, locale: locale)
            self.features = features
            self.water = water
            self.caffeine = caffeine
            _vessel = State(initialValue: water.display(catalog.value.serving))
            _dose = State(initialValue: catalog.value.coffeeServing.map(caffeine.display) ?? "")
            self.session = session
            self.catalog = catalog
            self.current = current
            self.done = done
            _book = State(initialValue: catalog.value)
        }

        private var edited: JournalBook? {
            var result = book
            if features.hydration {
                guard let size = water.parse(vessel, preserving: book.serving) else { return nil }
                result.serving = size
            }
            if features.caffeine {
                if dose.trimmed.isEmpty { result.coffeeServing = nil }
                else {
                    guard let amount = caffeine.parse(dose, preserving: book.coffeeServing) else { return nil }
                    result.coffeeServing = amount
                }
            }
            return result.validDrinks ? result : nil
        }

        private var drinkSettings: some View {
            Section {
                if features.hydration {
                    amountField("My container", unit: water.unit, text: $vessel, hint: "Amount")
                        .accessibilityIdentifier("journal.water.serving")
                }
                if features.caffeine {
                    amountField("My caffeine dose", unit: "mg", text: $dose, hint: "Time only")
                        .accessibilityIdentifier("journal.coffee.serving")
                    DatePicker("Estimate bedtime", selection: Binding(
                        get: { Calendar.current.date(bySettingHour: book.bedtime / 60, minute: book.bedtime % 60,
                                                     second: 0, of: .now) ?? Date() },
                        set: { value in
                            let cal = Calendar.current
                            book.bedtime = cal.component(.hour, from: value) * 60 + cal.component(.minute, from: value)
                        }), displayedComponents: .hourAndMinute)
                }
            } header: {
                Text("Quick drinks").font(.subheadline.weight(.medium)).textCase(nil)
            } footer: {
                if edited == nil {
                    Text("Check your serving size.")
                } else if features.caffeine {
                    Text("Leave caffeine blank to log time only. New amounts apply to future entries on this source.")
                }
            }.listRowBackground(Ink.canvas)
        }

        private func amountField(_ title: String, unit: String, text: Binding<String>, hint: String) -> some View {
            JournalRow {
                Text(title)
                HStack {
                    TextField(hint, text: text).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        .monospacedDigit().accessibilityLabel(title + " in " + unit)
                    Text(unit).foregroundStyle(Ink.muted)
                }
            }
        }

        var body: some View {
            NavigationStack {
                List {
                    if let failure { Text(failure).foregroundStyle(Ink.accent) }
                    if features.hydration || features.caffeine { drinkSettings }
                    Section {
                        Button("Add question", systemImage: "plus") { field = Question(canonical: "", custom: true) }
                        let displayed = book.questions.filter { $0.included(caffeine: features.caffeine) }
                        ForEach(displayed) { item in
                            Button {
                                field = item
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(item.title).foregroundStyle(item.hidden ? Ink.muted : .white)
                                        Text(
                                            item.section.rawValue
                                                + (item.numeric ? "  ·  " + (item.unit.meaningful ?? "Amount") : "")
                                        )
                                        .font(.caption).foregroundStyle(Ink.muted)
                                    }
                                    Spacer()
                                    Image(systemName: item.hidden ? "eye.slash" : "chevron.right").font(.caption)
                                        .foregroundStyle(Ink.muted)
                                }
                            }
                        }.onMove { offsets, destination in
                            var ordered = displayed
                            ordered.move(fromOffsets: offsets, toOffset: destination)
                            let positions = book.questions.indices.filter { book.questions[$0].included(caffeine: features.caffeine) }
                            for (index, question) in zip(positions, ordered) { book.questions[index] = question }
                        }
                    } header: {
                        HStack {
                            Text("Questions").font(.subheadline.weight(.medium)).textCase(nil)
                            Spacer()
                            EditButton().textCase(nil)
                        }
                    } footer: {
                        Text("Reorder questions within each section. Renaming and hiding keep past answers intact.")
                    }.listRowBackground(Ink.canvas)
                    Section {
                        Button("New stack", systemImage: "plus") { stack = Stack(name: "", items: [:]) }
                        ForEach(book.stacks) { saved in
                            Button {
                                stack = saved
                            } label: {
                                LabeledContent(
                                    saved.name, value: saved.active ? "\(saved.items.count) answers" : "Hidden")
                            }
                        }
                    } header: {
                        Text("Quick log").font(.subheadline.weight(.medium)).textCase(nil)
                    } footer: {
                        Text("A stack lets you apply several answers together. You can review each one before logging.")
                    }.listRowBackground(Ink.canvas)
                }
                .journalForm()
                .navigationTitle("Customize Journal")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            guard let edited else { return }
                            saving = true
                            Task {
                                defer { saving = false }
                                do {
                                    let result = try await catalog.saving(edited, in: session)
                                    try await session.check()
                                    done(result)
                                    dismiss()
                                } catch { failure = Ink.failure(error) }
                            }
                        }.disabled(edited == nil || edited == catalog.value).fontWeight(.medium)
                    }.plainChrome()
                }
                .disabled(saving)
                .interactiveDismissDisabled(edited != catalog.value || saving)
                .sheet(item: $field) { original in
                    QuestionEditor(initial: original, questions: book.questions) { next in
                        if let i = book.questions.firstIndex(where: { $0.id == original.id }) {
                            if let next {
                                book.questions[i] = next
                            } else {
                                book.questions.remove(at: i)
                                for j in book.stacks.indices { book.stacks[j].items[original.id] = nil }
                                book.stacks.removeAll { $0.items.isEmpty }
                            }
                        } else if let next {
                            book.questions.append(next)
                        }
                    }
                }
                .sheet(item: $stack) { initial in
                    StackEditor(initial: initial, current: current,
                                questions: book.questions.filter { $0.included(caffeine: features.caffeine) }) { new in
                        if let index = book.stacks.firstIndex(where: { $0.id == initial.id }) {
                            if let new { book.stacks[index] = new } else { book.stacks.remove(at: index) }
                        } else if let new {
                            book.stacks.append(new)
                        }
                    }
                }
            }
        }
    }

    private struct QuestionEditor: View {
        let initial: Question
        let questions: [Question]
        let apply: (Question?) -> Void
        @State private var title: String
        @State private var section: Group
        @State private var numeric: Bool
        @State private var unit: String
        @State private var visible: Bool
        @State private var deleting = false
        @Environment(\.dismiss) private var dismiss

        init(initial: Question, questions: [Question], apply: @escaping (Question?) -> Void) {
            self.initial = initial
            self.questions = questions
            self.apply = apply
            _title = State(initialValue: initial.title)
            _section = State(initialValue: initial.section)
            _numeric = State(initialValue: initial.numeric)
            _unit = State(initialValue: initial.unit)
            _visible = State(initialValue: !initial.hidden)
        }

        private var duplicate: Bool {
            questions.contains {
                $0.id != initial.id
                    && ($0.title.localizedCaseInsensitiveCompare(title.trimmed) == .orderedSame
                        || $0.id.localizedCaseInsensitiveCompare(title.trimmed) == .orderedSame)
            }
        }

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        TextField("Question", text: $title, axis: .vertical)
                        if duplicate { Text("That question already exists.").foregroundStyle(Ink.accent) }
                        NOOPChoice("Group", selection: $section, options: Group.allCases) { $0.rawValue }
                        NOOPChoice("Answer", selection: $numeric, options: [false, true]) {
                            $0 ? "Amount" : "Yes or no"
                        }
                        if numeric { TextField("Unit, for example mg", text: $unit) }
                        Toggle("Show on daily check-in", isOn: $visible)
                    } footer: {
                        if !initial.id.isEmpty {
                            Text(
                                "Original question · " + initial.id + "\nChanging units leaves prior values unchanged.")
                        }
                    }.listRowBackground(Ink.canvas)
                    if initial.custom && !initial.id.isEmpty {
                        Button("Remove question", role: .destructive) { deleting = true }
                    }
                }
                .journalForm().navigationTitle(initial.id.isEmpty ? "New question" : "Edit question")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") {
                            var next = initial
                            if next.id.isEmpty { next.canonical = title.trimmed }
                            next.displayName = next.id == title.trimmed ? nil : title.trimmed
                            next.coachingGroup = section.rawValue
                            next.kind = numeric ? .numeric(unitLabel: unit.meaningful) : .bool
                            next.hidden = !visible
                            apply(next)
                            dismiss()
                        }.disabled(!Question.valid(title.trimmed) || duplicate).fontWeight(.medium)
                    }.plainChrome()
                }.confirmationDialog(
                    "Remove from your catalog and stacks? Saved answers will remain in your history.",
                    isPresented: $deleting, titleVisibility: .visible
                ) {
                    Button("Remove", role: .destructive) {
                        apply(nil)
                        dismiss()
                    }
                }
            }
        }
    }

    private struct StackEditor: View {
        let initial: Stack
        let current: JournalEntry
        let questions: [Question]
        let apply: (Stack?) -> Void
        @State private var stack: Stack
        @State private var editing: Question?
        @Environment(\.dismiss) private var dismiss

        init(initial: Stack, current: JournalEntry, questions: [Question], apply: @escaping (Stack?) -> Void) {
            self.initial = initial
            self.current = current
            self.questions = questions
            self.apply = apply
            _stack = State(initialValue: initial)
        }

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        TextField("Stack name", text: $stack.name)
                        TextField(
                            "Notes", text: Binding(get: { stack.notes ?? "" }, set: { stack.notes = $0.meaningful }),
                            axis: .vertical)
                        Toggle("Show in Quick log", isOn: $stack.active)
                    }.listRowBackground(Ink.canvas)
                    Section {
                        ForEach(questions) { q in
                            Button {
                                editing = q
                            } label: {
                                let item = stack.items[q.id]
                                HStack {
                                    Text(q.title).foregroundStyle(.white)
                                    Spacer()
                                    if let item {
                                        Text(
                                            item.value.map { $0.formatted() + " " + q.unit }
                                                ?? (item.yes ? "Yes" : "No"))
                                    } else {
                                        Text("Add").font(.subheadline).foregroundStyle(Ink.muted)
                                    }
                                }
                            }
                        }
                    } header: { Text("Select answers").font(.subheadline.weight(.medium)).textCase(nil) }.listRowBackground(Ink.canvas)
                    if !initial.name.isEmpty {
                        Button("Remove stack", role: .destructive) {
                            apply(nil)
                            dismiss()
                        }
                    }
                }
                .journalForm().navigationTitle("Quick log stack")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Apply") {
                            stack.name = stack.name.trimmed
                            apply(stack)
                            dismiss()
                        }
                        .disabled(stack.name.trimmed.isEmpty || stack.items.isEmpty).fontWeight(.medium)
                    }.plainChrome()
                }
                .sheet(item: $editing) { q in
                    FieldEditor(
                        question: q,
                        current: stack.items[q.id]
                            ?? current.answers[q.id].map { JournalAnswer(yes: $0.yes, value: $0.value) }
                    ) {
                        stack.items[q.id] = $0
                    }
                }
            }
        }
    }
#endif
