#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import NOOPStorage

    enum Ink {
        static let canvas = Color.black
        static let muted = Color(white: 0.68)
        static let accent = Color.white
        static let rule = Color(white: 0.22)

        static func failure(_ error: Error) -> String {
            if let failure = error as? StorageError {
                switch failure {
                case .concurrentChange:
                    return "This was edited elsewhere. Reload the day to review the other changes before saving."
                case .staleSource: return "Your active device changed. Reopen Journal from the current device."
                default: break
                }
            }
            return "Journal couldn’t access this data. Try again. Your original entries are safe."
        }
    }

    extension View {
        func journalSection() -> some View {
            frame(maxWidth: .infinity, alignment: .leading).padding(.bottom, 16)
                .overlay(alignment: .bottom) { Divider() }
        }
        func journalForm() -> some View {
            listStyle(.plain).scrollContentBackground(.hidden).background(Ink.canvas.ignoresSafeArea()).tint(Ink.accent)
                .environment(\.defaultMinListRowHeight, 50)
                .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.65)))
                .toolbarBackground(Ink.canvas, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .preferredColorScheme(.dark).navigationBarTitleDisplayMode(.inline)
        }
    }

    /// Keep controls next to a prompt when they fit, below it at larger text sizes.
    struct JournalRow<Content: View>: View {
        @Environment(\.dynamicTypeSize) private var type
        @ViewBuilder var content: Content
        var body: some View {
            let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                : AnyLayout(HStackLayout(spacing: 10))
            layout { content }
        }
    }

    struct ReviewBatch: Identifiable {
        let id = UUID()
        var title: String
        var items: [String: JournalAnswer]
    }

    struct ReviewView: View {
        let title: String
        let questions: [Question]
        let current: JournalEntry
        let apply: ([String: JournalAnswer]) -> Void
        @State private var selected: [String: JournalAnswer]
        @State private var skipped = Set<String>()
        @Environment(\.dismiss) private var dismiss

        init(
            batch: ReviewBatch, questions: [Question], current: JournalEntry,
            apply: @escaping ([String: JournalAnswer]) -> Void
        ) {
            title = batch.title
            self.questions = questions.filter { batch.items[$0.id] != nil }
            self.current = current
            self.apply = apply
            _selected = State(initialValue: batch.items)
        }

        var body: some View {
            NavigationStack {
                List {
                    if questions.isEmpty {
                        Text("No matching questions. You can still save your note.")
                    } else {
                        Section {
                            ForEach(questions) { q in
                                if let value = selected[q.id] {
                                    VStack(alignment: .leading, spacing: 10) {
                                        Button {
                                            if !skipped.insert(q.id).inserted { skipped.remove(q.id) }
                                        } label: {
                                            Label(
                                                q.title,
                                                systemImage: skipped.contains(q.id) ? "circle" : "checkmark.circle.fill"
                                            )
                                            .foregroundStyle(skipped.contains(q.id) ? Ink.muted : Ink.accent)
                                            .frame(minHeight: 44, alignment: .leading).contentShape(Rectangle())
                                        }.buttonStyle(.borderless)
                                            .accessibilityAddTraits(skipped.contains(q.id) ? [] : .isSelected)
                                        JournalRow {
                                            if let dose = value.value {
                                                Text(dose.formatted() + " " + q.unit).monospacedDigit()
                                            } else {
                                                ChoiceRow(
                                                    q.title,
                                                    options: [true, false],
                                                    selection: Binding(
                                                        get: { value.yes },
                                                        set: { selected[q.id]?.yes = $0 }
                                                    )
                                                ) { $0 ? "Yes" : "No" }.frame(maxWidth: 130)
                                            }
                                            if let old = current.answers[q.id], old != value {
                                                Text("Replaces " + (old.value?.formatted() ?? (old.yes ? "Yes" : "No")))
                                                    .font(.caption).foregroundStyle(Ink.accent)
                                            }
                                        }.disabled(skipped.contains(q.id))
                                    }.padding(.vertical, 4)
                                }
                            }
                        } footer: {
                            Text("Apply to your draft, then save the day to keep these answers.")
                        }.listRowBackground(Ink.canvas)
                    }
                }.journalForm().navigationTitle(title)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Apply") {
                                let visible = Set(questions.map(\.id)).subtracting(skipped)
                                apply(selected.filter { visible.contains($0.key) })
                                dismiss()
                            }.disabled(questions.count == skipped.count).fontWeight(.medium)
                        }.plainChrome()
                    }
            }
        }
    }

    struct FieldEditor: View {
        let question: Question
        let current: JournalAnswer?
        let apply: (JournalAnswer?) -> Void
        @State private var quantity: String
        @State private var note: String
        @State private var affirmative: Bool
        @Environment(\.dismiss) private var dismiss

        init(question: Question, current: JournalAnswer?, apply: @escaping (JournalAnswer?) -> Void) {
            self.question = question
            self.current = current
            self.apply = apply
            _quantity = State(
                initialValue: current?.value?.formatted(.number.grouping(.never).precision(.fractionLength(0...8)))
                    ?? "")
            _note = State(initialValue: current?.note ?? "")
            _affirmative = State(initialValue: current?.yes ?? true)
        }

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        if question.numeric {
                            HStack {
                                TextField("Amount", text: $quantity).keyboardType(.decimalPad)
                                    .font(.title2.monospacedDigit())
                                Text(question.unit).foregroundStyle(Ink.muted)
                            }
                        } else {
                            ChoiceRow("Answer", options: [true, false], selection: $affirmative) { $0 ? "Yes" : "No" }
                        }
                        TextField("Add a note", text: $note, axis: .vertical).lineLimit(2...6)
                    } header: {
                        Text(question.title).textCase(nil).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                    }.listRowBackground(Ink.canvas)
                    if current != nil {
                        Button("Clear answer", role: .destructive) {
                            apply(nil)
                            dismiss()
                        }.listRowBackground(Ink.canvas)
                    }
                }.journalForm().navigationTitle("Answer")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Apply") {
                                let value = question.numeric ? quantity.amount : current?.value
                                apply(
                                    JournalAnswer(
                                        yes: question.numeric ? (value ?? 0) > 0 : affirmative, value: value,
                                        note: note.meaningful))
                                dismiss()
                            }.disabled(question.numeric && quantity.amount == nil).fontWeight(.medium)
                        }.plainChrome()
                    }
            }.presentationDetents([.medium, .large])
        }
    }

    extension String {
        var amount: Double? {
            let text = trimmed.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
            guard let n = Double(text), n.isFinite, (0...1_000_000).contains(n) else { return nil }
            return n
        }
    }
#endif
