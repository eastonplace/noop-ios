#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPPipeline

@MainActor
public struct HealthSettingsView: View {
    private let session: SourceSession
    private let bridge: HealthBridge
    @State private var draft = Set<HealthFeed>()
    @State private var saving = false
    @State private var confirmStop = false
    @Environment(\.scenePhase) private var phase
    @State private var history = false

    public init(session: SourceSession, bridge: HealthBridge) {
        self.session = session
        self.bridge = bridge
        _draft = State(initialValue: bridge.options.enabled)
        _history = State(initialValue: bridge.options.reviewsHistory)
    }

    private var busy: Bool { saving || bridge.configuring }
    private var active: Bool { !bridge.options.enabled.isEmpty }
    private var dirty: Bool { draft != bridge.options.enabled || history != bridge.options.reviewsHistory }

    public var body: some View {
        Group {
            if bridge.session.token != session.token {
                ContentUnavailableView("WHOOP changed", systemImage: "arrow.triangle.2.circlepath",
                                       description: Text("Reopen Apple Health for the current WHOOP."))
            } else if !bridge.port.available {
                ContentUnavailableView("Apple Health unavailable", systemImage: "heart.slash",
                                       description: Text("Use an iPhone with Apple Health to sync."))
            } else {
                List {
                    overview
                    imports
                    if !bridge.options.reads.isEmpty {
                        Section {
                            NavigationLink("Review readings and sources") { ReadingList(bridge: bridge).plainBackButton() }
                            if bridge.fileProtected {
                                Text("A saved import already covers today. The observer left it unchanged.").font(.footnote)
                            }
                            if let message = bridge.reviewProblem { Text(message).foregroundStyle(.orange) }
                        }
                    }
                    training
                    signals
                    actions
                }
                .healthRows()
                .task {
                    await bridge.start()
                    draft = bridge.options.enabled
                    history = bridge.options.reviewsHistory
                }
                .onChange(of: phase) { _, phase in
                    if phase == .active && !busy { bridge.checkAccess() }
                }
                .onChange(of: bridge.options) { _, current in
                    if !saving { draft = current.enabled; history = current.reviewsHistory }
                }
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if dirty {
                            Button("Apply") { save(draft) }
                                .disabled(busy)
                        }
                    }.plainChrome()
                }
            }
        }
        .navigationTitle("Apple Health")
        .navigationBarTitleDisplayMode(.inline)
        .tint(.white)
        .preferredColorScheme(.dark)
        .confirmationDialog("Stop syncing this WHOOP?", isPresented: $confirmStop) {
            Button("Stop syncing", role: .destructive) { save([]) }
        } message: {
            Text("Previously saved Apple Health data stays in Health. To revoke access, open your profile in Health.")
        }
    }

    private var overview: some View {
        Section {
            HStack(spacing: 14) {
                Image(systemName: "heart.fill")
                    .font(.title2)
                    .foregroundStyle(.pink)
                    .frame(width: 42, height: 42)
                    .background(.white, in: .rect(cornerRadius: 11))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(active ? "Sync is on" : "Sync is off")
                        .font(.body.weight(.medium))
                    Text(session.source.displayName)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if busy || bridge.refreshing || bridge.exporting { ProgressView() }
            }
            .accessibilityElement(children: .combine)
            if let last = bridge.lastRead {
                LabeledContent("Last checked") { Text(last, style: .relative) }
            }
            if bridge.pending > 0 && bridge.options.enabled.contains(.workout) {
                LabeledContent("Workouts waiting", value: bridge.pending.formatted())
                Text("Check workout permissions and review shared workouts. NOOP won’t attach a route if the saved times differ or the workout appears twice.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if !bridge.denied.isEmpty {
                Text("Review write access in Health. Open your profile, then Apps and NOOP.")
                    .foregroundStyle(.orange)
            }
            if let message = bridge.problem ?? bridge.readProblem ?? bridge.writeProblem {
                Text(message).foregroundStyle(.orange)
            }
            if !bridge.held.isEmpty {
                DisclosureGroup("Review changed nights") {
                    ForEach(bridge.held.keys.sorted(by: >), id: \.self) { day in
                        let fields = bridge.held[day]?.map(\.title).sorted().joined(separator: ", ") ?? ""
                        LabeledContent(day, value: fields)
                    }
                }
            }
            if bridge.hadRequest && !active {
                Button("Select previous import types") { draft.formUnion(HealthFeed.legacy) }
                    .disabled(busy)
            }
        } footer: {
            Text("Choose what to share for this WHOOP. Tap Apply to review access with Apple Health.")
        }
    }

    @ViewBuilder private var imports: some View {
        Section {
            rows([.steps, .weight, .active, .basal])
        } header: {
            Text("Daily totals from Health").font(.subheadline.weight(.medium)).textCase(nil)
        } footer: {
            Text("Today’s steps can fill gaps and energy can inform calories. Weight uses the latest reading within 90 days.")
        }
        Section {
            DisclosureGroup("Body and fitness") { rows([.fat, .lean, .bmi, .vo2]) }
            DisclosureGroup("Water and caffeine") { rows([.water, .caffeine]) }
            DisclosureGroup("Vitals") {
                rows([.dailyPulse, .dailyResting, .dailySDNN, .dailyRespiration, .dailyOxygen])
            }
            if !draft.isDisjoint(with: HealthFeed.reads) {
                Toggle("Review the last 14 days", isOn: $history).disabled(busy)
            }
        } header: {
            Text("Read for review only").font(.subheadline.weight(.medium)).textCase(nil)
        } footer: {
            Text("These readings stay separate from WHOOP scores. You can compare water and caffeine in Journal without adding them to your log. History stores daily summaries for selected reads on this iPhone. Average and peak heart rate load only when requested and aren’t saved. Apple keeps read permissions private.")
        }
    }

    private var training: some View {
        Section {
            rows([.workout])
            if draft.contains(.workout) { rows([.distance, .workoutEnergy, .route]) }
            if bridge.options.writes.contains(.workout), !bridge.denied.contains(.workout) {
                NavigationLink("Review shared workouts") { SharedWorkoutList(bridge: bridge).plainBackButton() }
                    .disabled(busy || dirty)
            }
        } header: {
            Text("Save workouts to Health").font(.subheadline.weight(.medium)).textCase(nil)
        } footer: {
            Text("Only new workouts recorded in NOOP will sync. GPS routes include precise locations. NOOP checks its own workouts and routes to avoid duplicates.")
        }
    }

    private var signals: some View {
        Section {
            rows([.heartRate, .resting, .variability, .sleep, .respiration, .oxygen])
        } header: {
            Text("Save measurements to Health").font(.subheadline.weight(.medium)).textCase(nil)
        } footer: {
            Text("Heart rate uses minute averages. HRV uses five minutes of beat intervals before waking to calculate SDNN. Only supported readings after you opt in are shared.")
        }
    }

    private func rows(_ fields: [HealthFeed]) -> some View {
        ForEach(fields, id: \.self) { field in
            Toggle(isOn: Binding(get: { draft.contains(field) }, set: { selected in
                if selected { draft.insert(field) }
                else {
                    draft.remove(field)
                    if field == .workout { draft.subtract(HealthFeed.additions) }
                }
            })) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(field.title)
                    if bridge.denied.contains(field) {
                        Text("Access needed").font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            .disabled(busy)
            .accessibilityIdentifier("health.\(field.rawValue)")
        }
    }

    private var actions: some View {
        Section {
            if dirty {
                Button("Apply changes") { save(draft) }.disabled(busy)
            } else if active {
                Button("Sync now") {
                    Task {
                        await bridge.refresh(rebuildReview: true)
                        await bridge.exportPending()
                    }
                }
                .disabled(busy || bridge.refreshing || bridge.exporting)
                Button("Review permissions") { save(draft) }.disabled(busy)
            }
            if active {
                Button("Stop syncing", role: .destructive) { confirmStop = true }.disabled(busy)
            }
        }
    }

    private func save(_ fields: Set<HealthFeed>) {
        guard !busy else { return }
        saving = true
        Task {
            await bridge.apply(fields, history: history && !fields.isDisjoint(with: HealthFeed.reads))
            draft = bridge.options.enabled
            history = bridge.options.reviewsHistory
            saving = false
        }
    }
}

private extension View {
    func healthRows() -> some View {
        listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color.black.ignoresSafeArea())
            .environment(\.defaultMinListRowHeight, 51)
            .toolbarBackground(Color.black, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
            .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.52)))
    }
}

private struct ReadingList: View {
    let bridge: HealthBridge
    @State private var daysAgo = 0
    var body: some View {
        let day = bridge.clock.shifted(bridge.clock.start(of: bridge.now()), by: -daysAgo)
        let values = daysAgo == 0 ? bridge.current : bridge.review.days[bridge.clock.key(day)] ?? HealthReadings()
        List {
            if bridge.running && !bridge.options.reads.isEmpty {
                if bridge.options.reviewsHistory {
                    Picker("Day", selection: $daysAgo) {
                        ForEach(0..<14, id: \.self) { offset in
                            Text(bridge.clock.shifted(bridge.clock.start(of: bridge.now()), by: -offset),
                                 format: .dateTime.weekday().month().day()).tag(offset)
                        }
                    }
                }
                if let issue = bridge.readProblem ?? bridge.reviewProblem {
                    Text(issue).font(.footnote).foregroundStyle(.orange)
                }
                Section {
                    ForEach(HealthFeed.allCases.filter(bridge.options.imports.contains), id: \.self) { field in
                        if let row = values.rows[field] {
                            ReadingRow(field: field, row: row)
                        } else {
                            LabeledContent(field.title, value: "Unavailable")
                        }
                    }
                    if bridge.options.reads.contains(.dailyPulse) {
                        PulseReview(bridge: bridge, daysAgo: daysAgo).id(day)
                    }
                } header: {
                    Text(day, format: .dateTime.month(.wide).day().year()).font(.subheadline.weight(.medium)).textCase(nil)
                } footer: {
                    Text("Unavailable can mean no reading, an unsupported source, or limited access. Apple doesn’t reveal which reads you allowed. Check NOOP in Health’s privacy settings, then use Sync now to rebuild the review.")
                }
                Section {
                    Text("Steps, energy, water and caffeine show the largest single-source total. Vitals use the average from the source with the most readings. Other measures show the latest value. The time shown is the latest contribution from that source.")
                    Text("The app and product labels come from Health. They may not identify the original sensor. Previously saved summaries can remain visible after a permission change.")
                } header: { Text("How readings are chosen").font(.subheadline.weight(.medium)).textCase(nil) }.font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Review is off for this WHOOP.")
            }
        }
        .healthRows().navigationTitle("Health readings")
    }
}

private struct ReadingRow: View {
    let field: HealthFeed
    let row: Reading

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            LabeledContent(field == .dailyPulse ? "Average heart rate" : field.title,
                           value: row.value.formatted(.number.precision(.fractionLength(0...1))) + field.suffix)
                .font(.body).foregroundStyle(.primary)
            if let peak = row.peak {
                LabeledContent("Peak heart rate", value: peak.rounded().formatted() + " bpm")
                    .font(.body).foregroundStyle(.primary)
            }
            Text(row.origin.label).textSelection(.enabled)
            HStack {
                Text(row.date, format: .dateTime.month().day().hour().minute())
                if let count = row.count { Text(count == 1 ? "· 1 sample" : "· \(count) samples") }
            }
        }.font(.caption).foregroundStyle(.secondary).padding(.vertical, 5)
    }
}

private struct PulseReview: View {
    let bridge: HealthBridge
    let daysAgo: Int
    @State private var requested = false
    @State private var pulse: Reading?
    @State private var issue: String?

    var body: some View {
        Group {
            if let pulse { ReadingRow(field: .dailyPulse, row: pulse) }
            else if let issue { Text(issue).foregroundStyle(.secondary) }
            else if requested { ProgressView("Reading heart rate…") }
            else { Button("Load average and peak heart rate") { requested = true } }
        }
        .task(id: requested) {
            guard requested else { return }
            do {
                let result = try await bridge.pulse(daysAgo: daysAgo)
                try Task.checkCancellation()
                pulse = result
                if result == nil { issue = "Heart rate unavailable" }
            } catch {
                if !Task.isCancelled { issue = "Couldn’t read this whole day. Try a different date or check access." }
            }
        }
    }
}

private struct SharedWorkoutList: View {
    let bridge: HealthBridge
    @State private var results: [WorkoutComparison]?
    @State private var failed = false

    var body: some View {
        List {
            Section {
                if failed || !bridge.running || !bridge.options.writes.contains(.workout) || bridge.denied.contains(.workout) {
                    Text("Review unavailable. Check workout access and reopen this page.")
                } else if let results {
                    if results.isEmpty { Text("No shared workouts visible. Health access may be limited.") }
                    ForEach(results) { item in
                        LabeledContent { Text(item.status.rawValue) } label: {
                            Text(item.start, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                        }
                    }
                } else { ProgressView("Checking workouts…") }
            } header: { Text("Last 14 days").font(.subheadline.weight(.medium)).textCase(nil) } footer: {
                Text("Compares start and end times for NOOP 3 workouts shared for this WHOOP since you opted in. Routes and calories aren’t compared. Check differences in Health. This review never changes either copy.")
            }
        }
        .healthRows().navigationTitle("Shared workouts")
        .task {
            do { results = try await bridge.compareWorkouts() }
            catch { if !Task.isCancelled { failed = true } }
        }
    }
}
#endif
