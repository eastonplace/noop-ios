#if os(iOS)
    import NOOPLogic
    import SwiftUI

    struct LiftCorrectionView: View {
        @Environment(\.locale) private var locale
        let model: TrainingModel
        @State var draft: LiftCorrection
        @State private var discard = false
        @State private var confirm = false
        @State private var issue: String?
        @Environment(\.dismiss) private var dismiss
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            let labels = draft.labels
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        TrainingSection {
                            Kicker("Workout")
                            TextField("Workout title", text: $draft.title).font(.title2.weight(.medium))
                            NOOPChoice("Session RPE", selection: $draft.effort, options: [nil] + (1...10).map(Optional.some)) {
                                $0.map { "\($0) / 10" } ?? "Unrated"
                            }
                            TextField("Workout notes", text: $draft.note, axis: .vertical).lineLimit(2...5)
                                .accessibilityIdentifier("train.correction.notes")
                        }
                        ForEach($draft.rows) { $row in
                            editor($row, label: labels[row.id] ?? "Removed")
                            Divider()
                        }
                        Text("Times stay the same. Changes apply in NOOP only. Copies in Apple Health and other apps stay as saved.")
                            .font(.footnote).foregroundStyle(Ink.secondary)
                    }.padding(16)
                }
                .scrollDismissesKeyboard(.interactively)
                .trainingCanvas()
                .navigationTitle("Edit sets").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            if draft.changed { discard = true } else { dismiss() }
                        }
                        .confirmationDialog("Discard changes?", isPresented: $discard, titleVisibility: .visible) {
                            Button("Discard changes", role: .destructive) { dismiss() }
                        }
                    }.plainChrome()
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                draft.title.count <= 120, draft.note.count <= 4000
                            else {
                                issue = "Enter a title up to 120 characters and limit notes to 4,000 characters."
                                return
                            }
                            guard (try? draft.applying()) != nil else {
                                issue = "Check the weights and reps. Keep at least one set and use 0 for bodyweight."
                                return
                            }
                            confirm = true
                        }
                        .disabled(!draft.changed)
                        .accessibilityIdentifier("train.correction.save")
                        .confirmationDialog("Update this workout?", isPresented: $confirm, titleVisibility: .visible) {
                            Button("Save changes") { Task { await save() } }
                        } message: {
                            Text("This updates your training history and personal records in NOOP.")
                        }
                    }.plainChrome()
                }
                .alert("Couldn’t save changes", isPresented: Binding(
                    get: { issue != nil }, set: { if !$0 { issue = nil } }
                )) {
                    Button("OK") { issue = nil }
                } message: { Text(issue ?? "") }
            }
            .disabled(model.busy).interactiveDismissDisabled(model.busy || draft.changed)
            .preferredColorScheme(.dark).tint(.white)
        }

        private func editor(_ row: Binding<LiftCorrection.Row>, label: String) -> some View {
            let item = row.wrappedValue
            let name = item.seed.exercise
            let time = item.seed.completedAt.formatted(.dateTime.hour().minute().showingTime(in: locale))
            return VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(name).font(.body.weight(.medium)).strikethrough(item.removed)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text(time).font(.caption).foregroundStyle(Ink.secondary)
                    if item.removed {
                        Button("Undo") { row.removed.wrappedValue = false }
                            .frame(minWidth: 44, minHeight: 44).accessibilityLabel("Restore \(name) at \(time)")
                    } else {
                        NOOPMenu("Set options") {
                            NOOPOption("Warmup", selected: item.warmup) {
                                updateRow(item.id) { $0.warmup.toggle() }
                            }
                            NOOPOption("Add set after this one") {
                                do { try draft.add(after: item.id) }
                                catch { issue = "Enter a valid weight and rep count before adding a set." }
                            }
                            NOOPOption("Remove set") { updateRow(item.id) { $0.removed = true } }
                        } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Options for \(name), \(label) at \(time)")
                    }
                }
                if !item.removed {
                    Kicker(label).accessibilityAddTraits(.isHeader)
                    let fields = type.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                    fields {
                        numberField(draft.units.weightUnit, text: row.input.weight, name: "\(name), \(label)", decimal: true)
                        numberField("reps", text: row.input.repetitions, name: "\(name), \(label)", decimal: false)
                        NOOPMenu("Set RPE") {
                            NOOPOption("Unrated", selected: item.rpe == nil) {
                                updateRow(item.id) { $0.rpe = nil }
                            }
                            ForEach(1...10, id: \.self) { rating in
                                NOOPOption("\(rating)", selected: item.rpe == Double(rating)) {
                                    updateRow(item.id) { $0.rpe = Double(rating) }
                                }
                            }
                        } label: {
                            Text(item.rpe.map { "RPE \($0.formatted())" } ?? "RPE –")
                                .font(.subheadline).frame(minWidth: 68, minHeight: 44)
                        }.accessibilityLabel("Set RPE, \(name), \(label)").accessibilityValue(item.rpe?.formatted() ?? "Unrated")
                    }
                    if !item.seed.note.isEmpty { Text(item.seed.note).font(.footnote).foregroundStyle(Ink.secondary) }
                }
            }
        }

        private func updateRow(_ id: UUID, _ update: (inout LiftCorrection.Row) -> Void) {
            guard let index = draft.rows.firstIndex(where: { $0.id == id && !$0.removed }) else { return }
            update(&draft.rows[index])
        }

        private func numberField(_ unit: String, text: Binding<String>, name: String, decimal: Bool) -> some View {
            HStack(spacing: 4) {
                TextField("–", text: text).keyboardType(decimal ? .decimalPad : .numberPad)
                    .frame(minHeight: 44)
                    .monospacedDigit().accessibilityLabel("\(name), \(unit)")
                    .accessibilityIdentifier(decimal ? "train.correction.weight" : "train.correction.reps")
                Text(unit).font(.caption).foregroundStyle(Ink.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(Ink.secondary.opacity(0.5)).frame(height: 1) }
        }

        private func save() async {
            do {
                try await model.correctLift(draft)
                dismiss()
            } catch {
                issue = "Your changes are still here. Try again, or reopen the workout if it changed elsewhere."
            }
        }
    }
#endif
