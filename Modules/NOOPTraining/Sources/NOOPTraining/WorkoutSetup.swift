#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct SessionSetup: View {
        let model: TrainingModel
        @State var launch: TrainingLaunch
        @State private var picking = false
        @State private var adding = false
        @Environment(\.calendar) private var calendar
        @Environment(\.locale) private var locale

        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    TrainingSection {
                        if launch.routine != nil || launch.plan != nil {
                            heading
                        } else {
                            Button { picking = true } label: { heading.contentShape(.rect) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Change activity")
                                .accessibilityIdentifier("train.setup.activity")
                        }
                        if let plan = launch.plan, !plan.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(plan.note).font(.body).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("train.setup.plan.note")
                        }
                    }
                    if let routine = launch.routine {
                        TrainingSection {
                            if launch.planID == nil && !model.index.routines.isEmpty {
                                NOOPMenu("Choose a routine") {
                                    ForEach(model.index.routines) { saved in
                                        NOOPOption(saved.name, detail: saved.summary(working: true), selected: routine.id == saved.id) {
                                            if let current = model.index.routines.first(where: { $0.id == saved.id }) {
                                                launch.routine = current
                                            }
                                        }
                                    }
                                } label: {
                                    HStack {
                                        Text("Choose a routine")
                                        Image(systemName: "chevron.down").font(.caption)
                                    }.frame(minHeight: 44).contentShape(.rect)
                                }.font(.subheadline.weight(.medium)).accessibilityLabel("Choose a routine")
                            }
                            ForEach(routine.items) { item in
                                PrescriptionRow(item: item, units: model.units)
                            }
                            Button("Add exercise", systemImage: "plus") { adding = true }
                                .frame(minHeight: 44)
                            if !routine.items.isEmpty {
                                Text("Setup changes apply to this session only.").font(.footnote).foregroundStyle(
                                    Ink.secondary)
                            }
                        }
                    } else {
                        TrainingSection {
                            if launch.sport == Sports.treadmillRun {
                                Text("Enter the treadmill distance when you finish. GPS stays off.")
                                    .font(.footnote).foregroundStyle(Ink.secondary)
                            } else {
                                Toggle("Record GPS route", isOn: $launch.gps)
                            }
                            if launch.gps && launch.sport != Sports.treadmillRun {
                                Text(
                                    "Location is recorded on this iPhone during active segments, including when the screen is locked."
                                )
                                .font(.footnote).foregroundStyle(Ink.secondary)
                            }
                        }
                        TrainingSection {
                            Toggle(
                                "Intervals",
                                isOn: Binding(
                                    get: { launch.interval != nil },
                                    set: { launch.interval = $0 ? TrainingInterval() : nil }))
                            if let interval = Binding($launch.interval) {
                                IntervalFields(plan: interval, restLabel: "Rest")
                                Text("Recording continues until you finish.")
                                    .font(.footnote).foregroundStyle(Ink.secondary)
                            }
                        }
                    }
                    StatusPulse(model: model)
                }.padding(16)
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    model.countdown(launch)
                } label: {
                    Text(launch.routine == nil ? "Start workout" : "Start Lift")
                }
                .buttonStyle(ActionStyle())
                .padding(16).background(Ink.canvas)
                .disabled(launch.routine?.items.isEmpty == true)
                .accessibilityIdentifier("train.setup.start")
            }
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.minimize() } }.plainChrome() }
            .navigationTitle("Set up")
            .sheet(isPresented: $adding) {
                NavigationStack {
                    ExerciseLibrary(model: model) { move in
                        if launch.routine?.items.contains(where: { $0.id == move.id }) == false {
                            launch.routine?.items.append(Prescription(move: move, restSeconds: model.index.restSeconds))
                        }
                        adding = false
                    }
                }.tint(Ink.accent)
            }
            .sheet(isPresented: $picking) {
                NavigationStack {
                    SportPicker(sport: Binding(get: { launch.sport }, set: { launch.selectSport($0) }))
                }.tint(Ink.accent)
            }
        }

        @Environment(\.dynamicTypeSize) private var type

        private var heading: some View {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    if launch.routine == nil && launch.plan == nil { Kicker("Activity") }
                    HStack(spacing: 10) {
                        Text(launch.title).font(.title.weight(.medium)).foregroundStyle(.white)
                            .fixedSize(horizontal: false, vertical: true)
                        if launch.routine == nil && launch.plan == nil {
                            Image(systemName: "chevron.down").font(.subheadline).foregroundStyle(Ink.secondary)
                        }
                    }
                    if let routine = launch.routine {
                        Text(routine.summary)
                    } else if launch.title != launch.sport {
                        Text(launch.sport)
                    }
                    if let plan = launch.plan {
                        let day = plan.scheduledDate(in: calendar)
                        let timing = plan.timeLabel(calendar: calendar, locale: locale)
                        if calendar.isDateInToday(day) {
                            Text("Today · \(timing)").accessibilityIdentifier("train.setup.plan.time")
                        } else {
                            let date = day.formatted(.dateTime.month(.abbreviated).day().year().locale(locale))
                            Text("Planned for \(date) · \(timing)").accessibilityIdentifier("train.setup.plan.time")
                            Text("Starting now records this workout today.")
                        }
                    }
                }
                .font(.subheadline).foregroundStyle(Ink.secondary).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                if !type.isAccessibilitySize {
                    SportArtwork(sport: launch.routine == nil ? launch.sport : "Lift",
                                 dimension: type >= .xxLarge ? 54 : 72, routine: launch.routine?.name)
                }
            }
            .frame(minHeight: 76)
        }
    }

    struct IntervalFields: View {
        @Binding var plan: TrainingInterval
        var restLabel: String = "Recovery"

        var body: some View {
            VStack(spacing: 8) {
                Stepper(value: $plan.work, in: 5...3600, step: 5) {
                    LabeledContent("Work", value: Units.clock(Double(plan.work)))
                }
                Stepper(value: $plan.recovery, in: 0...1800, step: 5) {
                    LabeledContent(restLabel, value: Units.clock(Double(plan.recovery)))
                }
                Stepper(value: $plan.rounds, in: 1...100) {
                    LabeledContent("Rounds", value: plan.rounds.formatted())
                }
                IntervalTimeline(plan: plan)
                let duration = (plan.work + plan.recovery) * plan.rounds - plan.recovery
                LabeledContent("Total", value: Units.clock(Double(duration))).font(.subheadline.weight(.medium))
            }.monospacedDigit()
        }
    }

    private struct StatusPulse: View {
        var model: TrainingModel
        var body: some View {
            TimelineView(.periodic(from: .now, by: 2)) { time in
                HStack(spacing: 11) {
                    if let pulse = model.recentPulse, abs(time.date.timeIntervalSince(pulse.date)) <= 8 {
                        Circle().fill(Ink.pulse).frame(width: 7, height: 7).accessibilityHidden(true)
                        Text("\(pulse.bpm) BPM · Live").font(.subheadline.weight(.medium))
                    } else {
                        Text("Waiting for WHOOP · Start anytime").font(.subheadline)
                            .foregroundStyle(Ink.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    /// Ad hoc workouts allow free text. A plan must point to a saved routine
    /// or a known sport. Both lists keep their own selection and back behavior.
    struct SportPicker: View {
        @Binding var sport: String
        var modal = true
        var routines: [Routine] = []
        var routineID: UUID?
        var selectRoutine: ((UUID) -> Void)?
        @State private var query = ""
        @Environment(\.dismiss) private var dismiss

        var body: some View {
            let input = query.trimmingCharacters(in: .whitespacesAndNewlines)
            let saved = routines.filter { input.isEmpty || $0.name.localizedCaseInsensitiveContains(input) }
            let sports = Sports.all.filter { input.isEmpty || $0.localizedCaseInsensitiveContains(input) }
            List {
                if selectRoutine == nil && !input.isEmpty
                    && !sports.contains(where: { $0.localizedCaseInsensitiveCompare(input) == .orderedSame }) {
                    Button("Use “\(input)”") { sport = String(input.prefix(70)); dismiss() }
                }
                if let selectRoutine, !saved.isEmpty {
                    Section("Routines") {
                        ForEach(saved) { routine in
                            Button { selectRoutine(routine.id); dismiss() } label: {
                                HStack(spacing: 12) {
                                    SportArtwork(sport: "Lift", dimension: 32, routine: routine.name)
                                    Text(routine.name)
                                    Spacer()
                                    if routine.id == routineID { Image(systemName: "checkmark") }
                                }.frame(minHeight: 56).contentShape(.rect)
                            }.buttonStyle(.plain)
                            .accessibilityAddTraits(routine.id == routineID ? .isSelected : [])
                        }
                    }.listRowInsets(rowInsets).listRowBackground(Ink.canvas)
                }
                if !sports.isEmpty {
                    Section {
                        ForEach(sports, id: \.self) { option in
                            Button { sport = option; dismiss() } label: {
                                HStack(spacing: 12) {
                                    SportArtwork(sport: option, dimension: 32)
                                    Text(option)
                                    Spacer()
                                    if option == sport { Image(systemName: "checkmark") }
                                }.frame(minHeight: 56).contentShape(.rect)
                            }.buttonStyle(.plain).accessibilityLabel(option)
                                .accessibilityAddTraits(option == sport ? .isSelected : [])
                        }
                    } header: {
                        if selectRoutine != nil { Text("Activities") }
                    }.listRowInsets(rowInsets).listRowBackground(Ink.canvas)
                } else if selectRoutine != nil && saved.isEmpty {
                    Text("No matching workouts").foregroundStyle(Ink.secondary)
                }
            }.listStyle(.plain).trainingCanvas()
                .inlineSearch(selectRoutine == nil ? "Search or enter an activity" : "Search workouts",
                                text: $query, id: "train.activity.search")
                .navigationTitle(selectRoutine == nil ? "Activity" : "Workout")
                .toolbar {
                    if modal {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                    }
                }
        }

        private var rowInsets: EdgeInsets { EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16) }
    }

    struct Countdown: View {
        let model: TrainingModel
        let launch: TrainingLaunch
        let deadline: Date
        @Environment(\.accessibilityReduceMotion) private var reduced
        var body: some View {
            VStack(spacing: 26) {
                Spacer()
                Kicker(launch.title)
                TimelineView(.animation(minimumInterval: 1 / 30, paused: reduced)) { time in
                    ZStack {
                        Circle().stroke(Ink.rule, lineWidth: 10)
                        Circle().trim(from: 0, to: min(1, max(0, deadline.timeIntervalSince(time.date) / 3)))
                            .stroke(Ink.accent, style: .init(lineWidth: 10, lineCap: .round)).rotationEffect(
                                .degrees(-90))
                        Text(deadline, style: .timer).font(.system(size: 66, weight: .medium))
                            .monospacedDigit()
                            .minimumScaleFactor(0.4).padding()
                    }
                }
                .frame(maxWidth: 240, maxHeight: 240)
                .accessibilityLabel("Workout starting")
                if model.busy { ProgressView() }
                Spacer()
                HStack {
                    Button("Cancel") { model.setup(launch) }.buttonStyle(ActionStyle(color: .white, quiet: true))
                    Button("Start now") { Task { await model.beginCountdownIfCurrent(deadline) } }
                        .buttonStyle(ActionStyle()).accessibilityIdentifier("train.countdown.skip")
                }.disabled(model.busy)
            }
            .padding(16)
            .task(id: deadline) {
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
                await model.beginCountdownIfCurrent(deadline)
            }
        }
    }

    struct ManualWorkout: View {
        var model: TrainingModel
        let candidate: Bool
        let legacy: InterruptedWorkout?
        @State private var belongsToSource = false
        @State private var sport: String
        @State private var start: Date
        @State private var end: Date
        @State private var distance = 0.0
        @State private var note = ""
        @Environment(\.dismiss) private var dismiss
        init(
            model: TrainingModel, sport: String = "Running", start: Date = Date().addingTimeInterval(-1800),
            end: Date = Date(), candidate: Bool = false, legacy: InterruptedWorkout? = nil
        ) {
            self.model = model
            self.candidate = candidate
            self.legacy = legacy
            _sport = State(initialValue: sport)
            _start = State(initialValue: start)
            _end = State(initialValue: end)
        }

        var body: some View {
            List {
                if legacy != nil {
                    Section {
                        Text("Interrupted 2.0 workout").font(.body.weight(.medium))
                        Text(
                            "The old workout has no device ID. Check the times and confirm it belongs to your current WHOOP. This saves a new workout with recorded pauses. The old route and heart rate file stay separate. This workout won’t be sent to Apple Health."
                        )
                        .font(.subheadline).foregroundStyle(Ink.secondary)
                        Toggle("This belongs to my current WHOOP", isOn: $belongsToSource)
                    }.listRowBackground(Ink.canvas)
                } else if candidate {
                    Section {
                        Text("Detected activity").font(.body.weight(.medium))
                        Text(
                            "Review the sport and times before saving. Duration and scores use your confirmed interval."
                        )
                        .font(.subheadline).foregroundStyle(Ink.secondary)
                    }.listRowBackground(Ink.canvas)
                }
                NavigationLink {
                    SportPicker(sport: $sport, modal: false).plainBackButton()
                } label: {
                    HStack(spacing: 12) {
                        SportArtwork(sport: sport, dimension: 32)
                        LabeledContent("Sport", value: sport)
                    }
                }
                DatePicker("Start", selection: $start, in: ...Date())
                DatePicker("End", selection: $end, in: ...Date())
                HStack {
                    Text("Distance (\(model.units.distanceUnit))")
                    TextField("0", value: $distance, format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
                if legacy == nil && (1...86_400).contains(end.timeIntervalSince(start)) {
                    LabeledContent("Duration", value: Units.clock(end.timeIntervalSince(start)))
                        .monospacedDigit()
                }
                TextField("Add notes", text: $note, axis: .vertical).lineLimit(2...6)
                if !valid {
                    Text("Choose a positive duration of at most one day and a valid distance.").foregroundStyle(
                        Ink.secondary)
                }
            }.listStyle(.plain).trainingCanvas()
                .scrollDismissesKeyboard(.interactively)
                .navigationTitle(candidate ? "Review workout" : "Log workout")
                .toolbar {
                    if candidate {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { model.minimize() }.disabled(model.busy)
                        }.plainChrome()
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task {
                                await model.saveManual(
                                    sport: sport, start: start, end: end, meters: distance * model.units.unitMeters,
                                    note: note, legacy: legacy)
                                if !candidate && model.isPresented { dismiss() }
                            }
                        }.disabled(!valid || model.busy || model.isActive || (legacy != nil && !belongsToSource))
                    }.plainChrome()
                }
        }

        private var valid: Bool {
            (1...86_400).contains(end.timeIntervalSince(start)) && end <= Date()
                && (0...1_000_000).contains(distance * model.units.unitMeters)
        }
    }

    struct TrainingSettings: View {
        let model: TrainingModel
        @Environment(\.dismiss) private var dismiss
        @State private var rest = 90
        @State private var haptics = true
        @AppStorage("workoutKeepScreenOn") private var savedAwake = false
        @State private var keepAwake = false
        var body: some View {
            List {
                Section("Rest timer") {
                    Stepper(value: $rest, in: 0...1200, step: 15) {
                        LabeledContent("Default", value: Units.clock(Double(rest))).monospacedDigit()
                    }
                    Text("Used for newly added exercises. Each exercise can have its own duration.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.listRowBackground(Ink.canvas)
                Section("Feedback") { Toggle("Rest and interval haptics", isOn: $haptics) }
                Section {
                    Toggle("Keep workout screen on", isOn: $keepAwake)
                } footer: {
                    Text("Keeps the display awake while a workout is open and running. This uses more battery.")
                }.listRowBackground(Ink.canvas)
                Section("Heart rate") {
                    LabeledContent("Maximum", value: "\(model.maximumHR) BPM")
                    Text("Training uses the max heart rate from your profile. Changes apply to your next session.")
                        .font(.footnote).foregroundStyle(.secondary)
                }.listRowBackground(Ink.canvas)
            }.listStyle(.plain).trainingCanvas()
                .onAppear {
                    rest = model.index.restSeconds
                    keepAwake = savedAwake
                    haptics = model.index.haptics
                }
                .navigationTitle("Training settings")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            Task {
                                if await model.editIndex({
                                    $0.restSeconds = rest
                                    $0.haptics = haptics
                                }) {
                                    savedAwake = keepAwake
                                    dismiss()
                                }
                            }
                        }.disabled(model.busy || model.isActive)
                    }.plainChrome()
                }
        }
    }
#endif
