import Foundation

/// A delayed picker dismissal may outlive the current WHOOP or a newer workout.
struct QuickLiftRequest: Identifiable {
    let id: UUID

    @MainActor func review(_ move: Movement, in model: TrainingModel) {
        guard id == model.configurationID, !model.isPresented, !model.isActive else { return }
        let entry = Prescription(move: move, restSeconds: model.index.restSeconds)
        let routine = Routine(name: "Quick Lift", items: [entry])
        model.setup(TrainingLaunch(sport: "Strength", gps: false, routine: routine))
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct LiftHome: View {
        var model: TrainingModel
        let day: Date
        let showPlans: Bool
        @State private var request: QuickLiftRequest?
        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    Button { request = QuickLiftRequest(id: model.configurationID) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Quick Lift").font(.title3.weight(.medium))
                                Text("Choose a starting exercise").font(.subheadline).foregroundStyle(Ink.secondary)
                            }
                            Spacer()
                            Image(systemName: "arrow.right").font(.subheadline).foregroundStyle(Ink.secondary)
                        }.frame(minHeight: 68).contentShape(.rect)
                    }.buttonStyle(.plain).disabled(model.isActive)
                    Divider()
                    TrainingSection {
                        HStack {
                            Text("Routines").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                            Spacer()
                            NavigationLink(value: TrainDestination.newRoutine) {
                                Label("New", systemImage: "plus").font(.subheadline.weight(.medium))
                                    .frame(minWidth: 44, minHeight: 44)
                            }.disabled(model.isActive).accessibilityLabel("New routine")
                        }
                        ForEach(model.index.routines) { routine in
                            NavigationLink(value: TrainDestination.routine(routine.id)) {
                                RoutineLine(routine: routine)
                            }.buttonStyle(.plain)
                        }
                    }
                    VStack(spacing: 0) {
                        TrainingLink("Import routines", .importRoutines).disabled(model.isActive)
                        TrainingLink("Exercise library", .library)
                        TrainingLink("Progress", .progress)
                        TrainingLink("Plates", .plates)
                        if showPlans { TrainingLink("Schedule", .schedule(day)) }
                    }
                }.padding(16)
            }
            .trainingCanvas()
            .navigationTitle("Lift")
            .modifier(QuickLiftPicker(model: model, request: $request))
        }
    }

    struct QuickLiftPicker: ViewModifier {
        let model: TrainingModel
        @Binding var request: QuickLiftRequest?
        @State private var pending: (QuickLiftRequest, Movement)?

        func body(content: Content) -> some View {
            content.sheet(item: $request, onDismiss: {
                guard let (origin, move) = pending else { return }
                pending = nil
                origin.review(move, in: model)
            }) { origin in
                NavigationStack {
                    ExerciseLibrary(model: model) { move in
                        guard request?.id == origin.id else { return }
                        pending = (origin, move)
                        request = nil
                    }
                }
            }
            .onChange(of: model.configurationID) { _, _ in request = nil }
        }
    }

    struct RoutineLine: View {
        let routine: Routine
        @Environment(\.dynamicTypeSize) private var type
        var body: some View {
            HStack(spacing: 10) {
                SportArtwork(sport: "Lift", dimension: 40, routine: routine.name)
                VStack(alignment: .leading, spacing: 5) {
                    Text(routine.name).font(.body.weight(.medium)).lineLimit(type.isAccessibilitySize ? nil : 2)
                    Text(routine.summary)
                        .font(.subheadline).foregroundStyle(Ink.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }.frame(minHeight: 48).contentShape(.rect)
        }
    }

    struct PrescriptionRow: View {
        let item: Prescription
        let units: Units
        var body: some View {
            HStack(spacing: 12) {
                ExerciseImage(move: item.move, dimension: 62)
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.move.name).font(.body.weight(.medium))
                    let target = item.targetKg.map { " · \(units.load($0)) \(units.weightUnit)" } ?? ""
                    Text("\(item.sets) × \(item.reps)\(target) · \(Units.clock(Double(item.restSeconds))) rest")
                        .font(.subheadline).foregroundStyle(Ink.secondary)
                    if let pair = item.superset {
                        Text("Superset \(pair)").font(.caption.weight(.medium)).foregroundStyle(Ink.accent)
                    }
                }
                Spacer(minLength: 0)
            }.contentShape(.rect)
        }
    }

    struct RoutineDetail: View {
        let model: TrainingModel
        let id: UUID
        let showPlans: Bool
        @State private var remove = false
        @State private var scheduling = false
        @State private var editingRoutine = false
        @Environment(\.dismiss) private var dismiss
        var body: some View {
            if let routine = model.index.routines.first(where: { $0.id == id }) {
                // Only the agenda can disambiguate two bookings for this routine today.
                let matches = showPlans ? model.plans(on: .now, calendar: .current).filter { $0.routineID == id } : []
                let launch = TrainingLaunch(sport: "Strength", gps: false, routine: routine,
                                            plan: matches.count == 1 ? matches.first : nil)
                ScrollView {
                    VStack(spacing: 18) {
                        TrainingSection {
                            VStack(alignment: .leading, spacing: 6) {
                                Kicker(routine.mode)
                                Text(routine.name).font(.title.weight(.medium))
                                Text(routine.summary(working: true))
                                    .font(.subheadline).foregroundStyle(Ink.secondary)
                            }
                            if !routine.note.isEmpty { Text(routine.note).foregroundStyle(Ink.secondary) }
                        }
                        TrainingSection {
                            ForEach(routine.items) { item in
                                NavigationLink {
                                    ExerciseDetail(model: model, move: item.move).plainBackButton()
                                } label: {
                                    PrescriptionRow(item: item, units: model.units)
                                }.buttonStyle(.plain)
                                if !item.note.isEmpty { Text(item.note).font(.footnote).foregroundStyle(Ink.secondary) }
                            }
                        }
                    }.padding(16)
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    ReadingRow {
                        Button("Adjust for today") { model.setup(launch) }
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                        Spacer(minLength: 6)
                        Button("Start Lift") { model.setup(launch, startImmediately: true) }
                            .buttonStyle(LiftPrimary()).disabled(routine.items.isEmpty)
                    }
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Ink.canvas).overlay(alignment: .top) { Divider() }
                    .disabled(model.isActive || model.busy)
                }
                .trainingCanvas()
                .navigationTitle("Routine")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NOOPMenu("Routine options") {
                            NOOPOption("Edit") { editingRoutine = true }
                            if showPlans { NOOPOption("Schedule") { scheduling = true } }
                            NOOPOption("Duplicate") {
                                guard !model.isActive, !model.busy,
                                      var copy = model.index.routines.first(where: { $0.id == id }) else { return }
                                copy.id = UUID()
                                copy.name += " copy"
                                Task { await model.editIndex { $0.routines.append(copy) } }
                            }
                            NOOPOption("Delete routine", role: .destructive) { remove = true }
                        } label: {
                            PlainBarIcon("ellipsis", label: "Routine options")
                        }
                        .disabled(model.isActive || model.busy)
                    }.plainChrome()
                }
                .confirmationDialog(
                    "Delete this routine and its pending plans? Past workouts are kept.", isPresented: $remove,
                    titleVisibility: .visible
                ) {
                    Button("Delete", role: .destructive) {
                        Task {
                            if await model.editIndex({ index in
                                index.routines.removeAll { $0.id == id }
                                index.plans.removeAll { $0.routineID == id && $0.completedID == nil }
                            }) {
                                dismiss()
                            }
                        }
                    }
                }
                .navigationDestination(isPresented: $editingRoutine) {
                    RoutineComposer(model: model, draft: routine).plainBackButton()
                }
                .navigationDestination(isPresented: $scheduling) {
                    PlanComposer(model: model, day: Date(), selected: id).plainBackButton()
                }
            } else {
                Text("Routine not found").font(.title3.weight(.medium)).trainingCanvas()
            }
        }
    }

    struct RoutineComposer: View {
        let model: TrainingModel
        @State var draft: Routine
        @State private var choosing = false
        @State private var editing: Prescription?
        @State private var issue: String?
        @Environment(\.dismiss) private var dismiss
        var body: some View {
            List {
                Section {
                    TextField("Name", text: $draft.name).font(.title2.weight(.medium)).frame(minHeight: 44)
                    NOOPChoice("Goal", selection: $draft.mode, options: ["Strength", "Hypertrophy", "Endurance"]) { $0 }
                    TextField("Notes", text: $draft.note, axis: .vertical).lineLimit(2...6)
                }.listRowBackground(Ink.canvas)
                Section {
                    ForEach(draft.items) { item in
                        Button {
                            editing = item
                        } label: {
                            PrescriptionRow(item: item, units: model.units)
                        }.buttonStyle(.plain)
                    }
                    .onMove { draft.items.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { draft.items.remove(atOffsets: $0) }
                    Button("Add exercise", systemImage: "plus") { choosing = true }
                } header: {
                    HStack {
                        Text("Exercises")
                        Spacer()
                        if !draft.items.isEmpty { EditButton().frame(minHeight: 44) }
                    }
                } footer: {
                    if !draft.items.isEmpty { Text("Tap a movement to adjust its sets, load, rest or superset.") }
                }.listRowBackground(Ink.canvas)
                if let issue { Text(issue).foregroundStyle(Ink.secondary) }
            }.listStyle(.plain).trainingCanvas().scrollDismissesKeyboard(.interactively)
                .navigationTitle(model.index.routines.contains { $0.id == draft.id } ? "Edit routine" : "New routine")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            let trimmed = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else {
                                issue = "Give this routine a name."
                                return
                            }
                            draft.name = trimmed
                            Task {
                                if await model.editIndex({ index in
                                    if let i = index.routines.firstIndex(where: { $0.id == draft.id }) {
                                        index.routines[i] = draft
                                        for i in index.plans.indices where index.plans[i].routineID == draft.id
                                            && index.plans[i].completedID == nil {
                                            index.plans[i].title = draft.name
                                        }
                                    } else {
                                        index.routines.append(draft)
                                    }
                                }) {
                                    dismiss()
                                }
                            }
                        }.disabled(draft.name.isEmpty || draft.items.isEmpty || model.busy || model.isActive)
                    }.plainChrome()
                }
                .sheet(isPresented: $choosing) {
                    NavigationStack {
                        ExerciseLibrary(model: model) { move in
                            if draft.items.contains(where: { $0.id == move.id }) {
                                issue = "Already in this routine. Tap the exercise to edit it."
                            } else {
                                let target =
                                    draft.mode == "Strength" ? "3–6" : draft.mode == "Endurance" ? "12–20" : "8–12"
                                draft.items.append(
                                    Prescription(move: move, reps: target, restSeconds: model.index.restSeconds))
                                issue = nil
                            }
                            choosing = false
                        }
                    }
                }
                .sheet(item: $editing) { item in
                    PrescriptionEditor(item: item, units: model.units) { changed in
                        if let i = draft.items.firstIndex(where: { $0.id == changed.id }) { draft.items[i] = changed }
                        editing = nil
                    }
                }
        }
    }

    struct PrescriptionEditor: View {
        @State var item: Prescription
        let units: Units
        var save: (Prescription) -> Void
        @State private var load: Double?
        @Environment(\.dismiss) private var dismiss
        var body: some View {
            NavigationStack {
                List {
                    Section {
                        HStack(spacing: 12) {
                            ExerciseImage(move: item.move, dimension: 72)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.move.name).font(.body.weight(.medium))
                                Text([item.move.muscle, item.move.equipment].filter { !$0.isEmpty }.joined(separator: " · "))
                                    .font(.subheadline).foregroundStyle(Ink.secondary)
                            }
                        }
                        Stepper(value: $item.sets, in: 1...100) { LabeledContent("Sets", value: item.sets.formatted()) }
                        LabeledContent("Target reps") {
                            TextField("8–12", text: $item.reps).multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Load (\(units.weightUnit))") {
                            TextField("Optional", value: $load, format: .number).keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                        }
                        Stepper(value: $item.restSeconds, in: 0...3600, step: 15) {
                            LabeledContent("Rest", value: Units.clock(Double(item.restSeconds)))
                        }
                        TextField("Target effort", text: $item.targetEffort)
                        TextField("Notes", text: $item.note, axis: .vertical)
                    }.listRowBackground(Ink.canvas)
                    Section {
                        NOOPChoice("Superset", selection: $item.superset, options: [nil] + (1...8).map(Optional.some)) {
                            $0.map { "Group \($0)" } ?? "None"
                        }
                    } footer: {
                        Text("Assign two movements the same number to alternate their sets.")
                    }.listRowBackground(Ink.canvas)
                }.listStyle(.plain).trainingCanvas().scrollDismissesKeyboard(.interactively)
                    .navigationTitle("Edit target").navigationBarTitleDisplayMode(.inline)
                    .onAppear { load = item.targetKg.map { units.weight($0) } }
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") {
                                item.targetKg = load.map { units.kilograms($0) }
                                save(item)
                                dismiss()
                            }
                            .disabled(item.reps.isEmpty || !(0...10000).contains(load ?? 0))
                        }.plainChrome()
                    }
            }.tint(Ink.accent).preferredColorScheme(.dark)
        }
    }

    private struct ReminderLabel: View {
        let state: PlanReminderState
        var iconOnly = false

        var body: some View {
            switch state {
            case .off: EmptyView()
            case .unavailable: label("Reminders are unavailable for this history.")
            case .disabled: label("Turn on Planned workouts in NOOP’s notification settings.")
            case .permission: label("Allow notifications for NOOP to receive reminders.")
            case .quiet: label("This reminder falls in quiet hours and won’t be scheduled.")
            case .late: label("The reminder time has passed. Choose a later start or a shorter lead time.")
            case .requested(let item):
                if iconOnly {
                    Image(systemName: "clock").accessibilityLabel("Reminder not confirmed")
                } else if case .once(let time) = item.trigger {
                    Text("Reminder for \(time, format: .dateTime.month().day().hour().minute()). A bell confirms it’s scheduled.")
                }
            case .scheduled(let time):
                // Expire a visible bell once, without polling the notification center.
                TimelineView(.explicit([time])) { _ in
                    if time > Date() {
                        label("Reminder scheduled for \(time, format: .dateTime.month().day().hour().minute()).", confirmed: true)
                    } else if !iconOnly {
                        Text("The reminder time has passed.")
                    }
                }
            }
        }

        @ViewBuilder private func label(_ text: LocalizedStringKey, confirmed: Bool = false) -> some View {
            if iconOnly {
                Image(systemName: confirmed ? "bell" : "bell.slash").accessibilityLabel(Text(text))
            } else {
                Text(text)
            }
        }
    }

    struct PlanRow: View {
        let model: TrainingModel
        let plan: TrainingPlan
        var compact = false
        let edit: () -> Void
        @Environment(\.locale) private var locale
        @Environment(\.dynamicTypeSize) private var type
        @Environment(\.calendar) private var calendar

        private var timing: String {
            let time = plan.timeLabel(calendar: calendar, locale: locale) + (plan.minutes.map { " · \($0) min" } ?? "")
            guard !compact else { return time }
            let day = plan.scheduledDate(in: calendar).formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().locale(locale))
            return day + " · " + time
        }

        var body: some View {
            HStack(spacing: 10) {
                Button(action: edit) { information }
                    .accessibilityHint("Change this workout plan")
                    .accessibilityIdentifier("train.plan.edit.\(plan.id)")
                Button {
                    model.openPlan(plan.id)
                } label: {
                    Text("Start").font(.subheadline.weight(.medium))
                        .frame(minWidth: 48, minHeight: 48, alignment: .trailing)
                        .contentShape(.rect)
                }
                .accessibilityLabel("Start \(plan.title), \(timing)")
                .accessibilityHint("Review before starting")
                .accessibilityIdentifier("train.plan.open.\(plan.id)")
            }.buttonStyle(.plain).disabled(model.isActive || model.busy)
        }

        private var information: some View {
            HStack(spacing: 10) {
                if !type.isAccessibilitySize {
                    PlanArtwork(plan: plan, training: model, dimension: compact ? 40 : 32)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(plan.title).font(.body.weight(.medium))
                        .accessibilityLabel("\(plan.title), Edit")
                    HStack(spacing: 5) {
                        let sport = plan.sport.flatMap { $0 == plan.title ? nil : " · " + $0 }
                        Text(timing + (sport ?? "")).monospacedDigit()
                        if plan.remind && plan.date > Date() {
                            ReminderLabel(state: model.reminderState(plan), iconOnly: true)
                        }
                    }.font(.subheadline).foregroundStyle(Ink.secondary)
                    if compact, let routine = model.index.routines.first(where: { $0.id == plan.routineID }) {
                        Text(routine.summary).font(.footnote).foregroundStyle(Ink.secondary)
                    }
                    if !plan.note.isEmpty {
                        Text(plan.note).font(.footnote).foregroundStyle(Ink.secondary).lineLimit(2)
                    }
                }.multilineTextAlignment(.leading)
            }.frame(maxWidth: .infinity, minHeight: 48, alignment: .leading).contentShape(.rect)
        }
    }

    struct TrainingCalendar: View {
        @Environment(\.calendar) private var calendar
        let model: TrainingModel
        let day: Date
        @State private var editing: TrainingPlan?
        @State private var deleting: TrainingPlan?
        var body: some View {
            List {
                let scheduled = model.scheduled(in: calendar)
                Section("Planned") {
                    if scheduled.isEmpty {
                        Text(model.isActive ? "No other workouts scheduled" : "No workouts scheduled")
                            .foregroundStyle(Ink.secondary)
                    }
                    ForEach(scheduled) { plan in
                        PlanRow(model: model, plan: plan) { editing = plan }
                            .swipeActions(allowsFullSwipe: false) {
                                Button("Delete", role: .destructive) { deleting = plan }
                                Button("Edit") { editing = plan }.tint(Ink.accent)
                            }
                            .contextMenu {
                                Button("Edit") { editing = plan }
                                Button("Delete", role: .destructive) { deleting = plan }
                            }
                    }
                }.listRowBackground(Ink.canvas)
                let completed = model.scheduled(in: calendar, completed: true)
                if !completed.isEmpty {
                    let ids = Set(completed.compactMap(\.completedID))
                    let starts = Dictionary(uniqueKeysWithValues: model.index.summaries.compactMap {
                        ids.contains($0.id) ? ($0.id, $0.start) : nil
                    })
                    Section("Completed") {
                        ForEach(completed) { plan in
                            Button {
                                if let id = plan.completedID { Task { await model.openDetail(id) } }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(plan.title).font(.body.weight(.medium))
                                    if let id = plan.completedID, let start = starts[id] {
                                        Text("Started \(start.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.subheadline).foregroundStyle(Ink.secondary)
                                    }
                                    Text("Planned \(plan.scheduledDate(in: calendar).formatted(date: .abbreviated, time: plan.hasTime ? .shortened : .omitted))")
                                        .font(.footnote).foregroundStyle(Ink.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect)
                            }
                        }
                    }.listRowBackground(Ink.canvas)
                }
            }.listStyle(.plain).trainingCanvas()
                .navigationTitle("Schedule")
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        NavigationLink(value: TrainDestination.plan(day)) {
                            Label("Plan", systemImage: "plus").labelStyle(.titleAndIcon)
                        }
                        .disabled(model.isActive || model.busy)
                        .accessibilityLabel("Schedule workout")
                        .accessibilityIdentifier("train.schedule.create")
                    }.plainChrome()
                }
                .sheet(item: $editing) { plan in
                    NavigationStack {
                        PlanComposer(model: model, day: plan.scheduledDate(in: calendar), existing: plan)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Cancel") { editing = nil }
                                }.plainChrome()
                            }
                    }
                    .modifier(TrainingEditor(model: model, active: true))
                    .preferredColorScheme(.dark).tint(Ink.accent)
                }
                .confirmationDialog(
                    "Remove this plan?",
                    isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                    presenting: deleting
                ) { plan in
                    Button("Remove", role: .destructive) {
                        Task { await model.editIndex { $0.plans.removeAll { $0 == plan } } }
                    }
                }
        }
    }

    struct PlanComposer: View {
        @Environment(\.savedTrainingDay) private var savedTrainingDay
        private enum Target: Hashable {
            case routine(UUID), sport(String)
        }
        let model: TrainingModel
        let existing: TrainingPlan?
        @State private var day: Date
        @State private var target: Target
        @State private var draftID = UUID()
        @State private var name: String
        @State private var timed: Bool
        @State private var remind: Bool
        @State private var note: String
        @State private var deleting = false
        @State private var saveIssue: PlanSaveIssue?
        @Environment(\.dismiss) private var dismiss
        @Environment(\.calendar) private var calendar

        init(model: TrainingModel, day: Date, selected: UUID? = nil, existing: TrainingPlan? = nil) {
            self.model = model
            self.existing = existing
            _day = State(initialValue: day)
            _timed = State(initialValue: existing?.hasTime ?? false)
            _remind = State(initialValue: existing?.remind ?? false)
            _note = State(initialValue: existing?.note ?? "")
            let custom = existing.flatMap { $0.sport != nil && $0.title != $0.sport ? $0.title : nil }
            _name = State(initialValue: custom ?? "")
            let routine = existing?.routineID ?? selected ?? model.index.routines.first?.id
            let initial = existing?.sport.map(Target.sport) ?? routine.map(Target.routine) ?? .sport("Running")
            _target = State(initialValue: initial)
        }

        private var scheduledDate: Date {
            timed ? calendar.dateInterval(of: .minute, for: day)?.start ?? day : calendar.startOfDay(for: day)
        }

        private var plan: TrainingPlan? {
            let preserve = !timed && existing?.keepsOriginalInstant(on: day, calendar: calendar) == true
            let date = preserve ? (existing?.date ?? scheduledDate) : scheduledDate
            let id = existing?.id ?? draftID
            switch target {
            case .routine(let key):
                guard let routine = model.index.routines.first(where: { $0.id == key }) else { return nil }
                return TrainingPlan(id: id, date: date, title: routine.name, remind: timed && remind,
                                    routineID: key, note: note, hasTime: timed, calendar: preserve ? nil : calendar)
            case .sport(let sport):
                guard Sports.all.contains(sport) else { return nil }
                let title = name == existing?.title ? name : name.trimmingCharacters(in: .whitespacesAndNewlines)
                return TrainingPlan(id: id, date: date, title: title, remind: timed && remind,
                                    note: note, hasTime: timed, sport: sport, calendar: preserve ? nil : calendar)
            }
        }

        private var selectedRoutine: UUID? {
            if case .routine(let id) = target { return id }
            return nil
        }

        private var activity: Binding<String> {
            Binding(get: {
                if case .sport(let name) = target { return name }
                return ""
            }, set: { target = .sport($0) })
        }

        var body: some View {
            List {
                Section {
                    NavigationLink {
                        SportPicker(sport: activity, modal: false, routines: model.index.routines,
                                    routineID: selectedRoutine, selectRoutine: { target = .routine($0) })
                            .plainBackButton()
                    } label: {
                        let routine = selectedRoutine.flatMap { id in model.index.routines.first { $0.id == id } }
                        HStack(spacing: 12) {
                            if let routine {
                                SportArtwork(sport: "Lift", dimension: 40, routine: routine.name)
                            } else if selectedRoutine == nil {
                                SportArtwork(sport: activity.wrappedValue, dimension: 40)
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Kicker(routine == nil ? "Workout" : "Routine")
                                Text(selectedRoutine == nil ? activity.wrappedValue : routine?.name ?? "Unavailable")
                                    .font(.title3.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.vertical, 4)
                    }.accessibilityIdentifier("train.plan.workout")
                    if case .sport(let sport) = target {
                        LabeledContent("Name") {
                            TextField(sport, text: $name).multilineTextAlignment(.trailing)
                                .accessibilityLabel("Workout name")
                                .accessibilityIdentifier("train.plan.title")
                                .onChange(of: name) { _, value in
                                    if value.count > 80 { name = String(value.prefix(80)) }
                                }
                        }
                    }
                    if model.index.routines.isEmpty {
                        NavigationLink(
                            "Create routine",
                            destination: RoutineComposer(model: model, draft: Routine(name: "", items: [])).plainBackButton())
                    }
                }.listRowBackground(Ink.canvas)
                Section {
                    DatePicker("Day", selection: $day, displayedComponents: .date)
                    Toggle("Set start time", isOn: $timed).accessibilityIdentifier("train.plan.timed")
                    if timed {
                        DatePicker("Start", selection: $day, displayedComponents: .hourAndMinute)
                        Toggle("Remind me", isOn: $remind).accessibilityIdentifier("train.plan.remind")
                    }
                } footer: {
                    if timed && remind {
                        if scheduledDate <= Date() {
                            Text("Choose a future time for a reminder.")
                        } else if let plan {
                            ReminderLabel(state: model.reminderState(plan))
                        }
                    }
                }.listRowBackground(Ink.canvas)
                VStack(alignment: .leading, spacing: 6) {
                    Kicker("Notes").accessibilityHidden(true)
                    TextField("Notes", text: $note, prompt: Text("Shown during setup").foregroundStyle(Ink.secondary),
                              axis: .vertical)
                        .font(.subheadline).lineLimit(2...6)
                        .accessibilityIdentifier("train.plan.notes")
                }.padding(.vertical, 4)
                .listRowBackground(Ink.canvas)
                if existing != nil {
                    Button("Remove from schedule", role: .destructive) { deleting = true }
                        .disabled(model.isActive || model.busy)
                        .listRowBackground(Ink.canvas)
                }
            }
            .listStyle(.plain).trainingCanvas().scrollDismissesKeyboard(.interactively)
            .navigationTitle(existing == nil ? "Plan workout" : "Edit workout plan")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: model.index.routines.first?.id) { old, id in
                if old == nil, let id { target = .routine(id) }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task { [plan] in
                            do throws(PlanSaveIssue) {
                                guard let saved = try await model.commitPlan(plan, replacing: existing) else { return }
                                savedTrainingDay?.wrappedValue = saved.scheduledDate(in: calendar)
                                dismiss()
                            } catch {
                                saveIssue = error
                            }
                        }
                    }
                    .disabled(model.isActive || model.busy)
                    .accessibilityIdentifier("train.plan.save")
                }.plainChrome()
            }
            .alert("Couldn’t save plan", isPresented: Binding(
                get: { saveIssue != nil }, set: { if !$0 { saveIssue = nil } }
            )) {
                Button("OK", role: .cancel) { saveIssue = nil }
            } message: {
                Text(saveIssue?.rawValue ?? "")
            }
            .confirmationDialog("Remove this workout from your schedule?", isPresented: $deleting,
                                titleVisibility: .visible) {
                Button("Remove", role: .destructive) {
                    guard let existing else { return }
                    Task {
                        guard model.index.plans.contains(existing) else { saveIssue = .changed; return }
                        if await model.editIndex({ index in index.plans.removeAll { $0 == existing } }) {
                            dismiss()
                        }
                    }
                }
            }
        }
    }
#endif
