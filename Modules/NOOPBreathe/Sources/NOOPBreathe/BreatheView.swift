#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPPipeline

@MainActor
public struct BreatheView: View {
    @State private var model: BreathSession
    @State private var history = false
    @State private var ending = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    public init(session: SourceSession, pulse: @escaping @MainActor () -> SignalPoint?,
                wristCue: @escaping @MainActor () -> Void) {
        _model = State(initialValue: BreathSession(session: session, pulse: pulse, wristCue: wristCue))
    }

    public var body: some View {
        ZStack {
            Color.black
                .ignoresSafeArea()
            if let plan = model.plan {
                ActiveBreath(model: model, plan: plan)
            } else if let record = model.result {
                ScrollView {
                    BreathAnalysisView(record: record)
                    Button("New session") { model.result = nil }
                        .buttonStyle(StartStyle())
                        .padding()
                }
            } else if model.saving {
                ProgressView("Saving session")
            } else {
                SetupView(model: model)
            }
        }
        .navigationTitle(model.result == nil ? "Breathe" : "Session summary")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(model.plan == nil ? "Done" : "End") {
                    if model.plan == nil { dismiss() }
                    else { model.pause(); ending = true }
                }
            }.plainChrome()
            if model.plan == nil {
                ToolbarItem(placement: .primaryAction) {
                    Button("History") { history = true }
                }.plainChrome()
            }
        }
        .confirmationDialog("End this session?", isPresented: $ending) {
            Button("End and save") { model.finish() }
            Button("Keep paused", role: .cancel) { }
        }
        .sheet(isPresented: $history) {
            NavigationStack {
                BreathHistory(model: model)
                    .navigationTitle("Breathing history")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Done") { history = false } }.plainChrome()
                    }
            }
            .preferredColorScheme(.dark)
            .tint(.white)
        }
        .safeAreaInset(edge: .top) {
            if let error = model.error {
                HStack {
                    Text(error).font(.subheadline)
                    Spacer()
                    Button { model.error = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                    }.accessibilityLabel("Dismiss")
                }
                .padding()
                .background(Color.black).overlay(alignment: .bottom) { Divider() }
                .padding(.horizontal)
            }
        }
        .tint(.white)
        .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.65)))
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(model.plan != nil)
        .task { await model.load() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.pause() }
        }
        .onDisappear { model.pause(); model.clearTasks() }
    }
}

private struct StartStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(.black)
            .background(Color.white.opacity(configuration.isPressed ? 0.72 : 1), in: Capsule())
    }
}

private struct SetupView: View {
    @Bindable var model: BreathSession
    @State private var choosing = false
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ChoiceRow("Session", options: Mode.allCases, selection: $model.mode) { $0.rawValue }
                switch model.mode {
                case .breathe:
                    Button { choosing = true } label: {
                        VStack(alignment: .leading, spacing: 14) {
                            let heading = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                : AnyLayout(HStackLayout())
                            heading {
                                HStack {
                                    Text(model.rhythm.id).font(.title2.weight(.medium))
                                    Image(systemName: "chevron.down").font(.footnote).foregroundStyle(.secondary)
                                        .accessibilityHidden(true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                PulseLabel(pulse: model.pulse)
                            }
                            if model.rhythm.phases.isEmpty {
                                Text(model.rhythm.cadence).font(.subheadline).foregroundStyle(.secondary)
                            } else {
                                RhythmTrace(rhythm: model.rhythm, expanded: true).frame(height: 116)
                                Text(phaseLabels).font(.subheadline.monospacedDigit())
                                    .foregroundStyle(Color(white: 0.78))
                                    .multilineTextAlignment(.center)
                                    .frame(maxWidth: .infinity)
                            }
                        }
                        .padding(.top, 12).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Choose breathing pattern")
                    Divider()
                    DurationControl(minutes: $model.minutes)
                    Divider()
                case .sweep:
                    calibration
                case .calm:
                    calm
                }
                if model.mode != .calm, let prior = model.prior {
                    VStack(alignment: .leading, spacing: 5) {
                        Divider()
                        Text("\(prior.pace.formatted()) breaths/min").font(.body.weight(.medium)).monospacedDigit()
                        Text("Saved in NOOP 2 on \(prior.date.formatted(date: .abbreviated, time: .omitted))")
                            .font(.subheadline).foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button { Task { await model.review(prior, use: true) } } label: {
                                Text("Use saved pace").fontWeight(.medium).frame(minHeight: 44)
                            }
                            .accessibilityHint("Saves this pace for this history and selects it for your next session.")
                            Button { Task { await model.review(prior, use: false) } } label: {
                                Text("Dismiss").frame(minHeight: 44)
                            }
                            .accessibilityHint("Hides this offer permanently.")
                        }
                    }
                    .disabled(model.reviewing)
                    .accessibilityIdentifier("breathe.priorPace")
                }
                if model.mode != .breathe {
                    PulseLabel(pulse: model.pulse, calm: model.mode == .calm)
                }
                cues
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await model.start() }
            } label: {
                Text(startTitle)
            }
            .buttonStyle(StartStyle())
            .padding(.horizontal)
            .padding(.vertical, 10)
            .background(Color.black)
        }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                RhythmPicker(model: model)
                    .navigationTitle("Breathing pattern")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { choosing = false } }.plainChrome()
                    }
            }
            .preferredColorScheme(.dark)
            .tint(.white)
        }
    }

    private var phaseLabels: String {
        model.rhythm.phases.map { phase in
            let seconds = phase.seconds.formatted(.number.precision(.fractionLength(0...1)))
            return "\(phase.title)\u{00A0}\(seconds)\u{00A0}s"
        }.joined(separator: "   ·   ")
    }

    private var startTitle: String {
        switch model.mode {
        case .breathe: model.minutes == 0 ? "Start open session" : "Start \(model.minutes) min"
        case .sweep: model.full ? "Start 12 min" : "Start 6 min"
        case .calm: "Start 3 min"
        }
    }

    private var calibration: some View {
        VStack(alignment: .leading, spacing: 17) {
            Text("Find your pace").font(.title2.weight(.medium))
            Text("Follow each pace for two minutes. NOOP compares how much your heart rate varies with each breath.")
            ChoiceRow("Calibration", options: [false, true], selection: $model.full) { $0 ? "Full · 12 min" : "Quick · 6 min" }
            let paces = Plan(mode: .sweep, full: model.full).paces
            VStack(alignment: .leading, spacing: 8) {
                Text("Breaths per minute").font(.caption).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: type >= .xxLarge ? 3 : paces.count)) {
                    ForEach(paces, id: \.self) { pace in
                        VStack {
                            Text(pace.formatted()).font(.title3.monospacedDigit())
                            Color(white: 0.50).frame(height: 2)
                        }
                    }
                }
            }
            Text("Wear your WHOOP for beat intervals. At least three paces need a steady signal to save a result.")
                .foregroundStyle(.secondary).font(.subheadline)
            if let lock = model.locked {
                Divider()
                Button {
                    model.rhythm = .personal(lock.pace)
                    model.minutes = 10
                    model.mode = .breathe
                } label: {
                    Text("Use \(lock.pace.formatted()) breaths/min").frame(minHeight: 44)
                }
                Text(lock.date, style: .date).font(.caption).foregroundStyle(.secondary)
            }
        }
        .breathPanel()
    }

    private var calm: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Follow the pulse").font(.title2.weight(.medium))
            Text("Watch the ring pulse a little slower than your current heart rate. Breathe at your own pace.")
            Text("This three-minute exercise uses a live WHOOP reading from 61 to 120 bpm. It ends early if the reading leaves that range or stops updating.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .breathPanel()
    }

    @ViewBuilder private var cues: some View {
        if model.mode == .breathe && model.rhythm.phases.isEmpty {
            Text("This pattern uses a quiet timer without movement or prompts.").foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Toggle("iPhone haptics", isOn: $model.vibration).frame(minHeight: 44)
                Divider()
                Toggle("Sound cues", isOn: $model.audio).frame(minHeight: 44)
                if model.mode != .calm {
                    Divider()
                    Toggle("WHOOP on inhale", isOn: $model.wrist).frame(minHeight: 44)
                    Text("Uses the wrist motor for this session only. The iPhone stays awake while pacing.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct RhythmPicker: View {
    @Bindable var model: BreathSession
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        List {
            if let lock = model.locked {
                Section {
                    choice(.personal(lock.pace))
                } header: {
                    Text("Resonance · \(lock.pace.formatted()) breaths/min").font(.subheadline.weight(.medium)).textCase(nil).monospacedDigit()
                }
            }
            Section {
                ForEach(Rhythm.catalog.filter { !$0.phases.isEmpty }) { choice($0) }
            } header: { Text("Paced").font(.subheadline.weight(.medium)).textCase(nil) }
            Section {
                ForEach(Rhythm.catalog.filter { $0.phases.isEmpty }) { choice($0) }
            } header: { Text("Quiet timers").font(.subheadline.weight(.medium)).textCase(nil) }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.black)
    }

    private func choice(_ rhythm: Rhythm) -> some View {
        Button {
            model.rhythm = rhythm
            model.minutes = rhythm.minutes
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(rhythm.id).font(.body.weight(.medium))
                    Text(rhythm.cadence).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if !type.isAccessibilitySize {
                    RhythmTrace(rhythm: rhythm).frame(width: 76, height: 28)
                }
                Image(systemName: "checkmark").font(.subheadline).foregroundStyle(Color.white)
                    .opacity(model.rhythm == rhythm ? 1 : 0).accessibilityHidden(true)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .listRowBackground(Color.black)
        .accessibilityAddTraits(model.rhythm == rhythm ? .isSelected : [])
        .foregroundStyle(.primary)
    }
}

private struct ActiveBreath: View {
    let model: BreathSession
    let plan: Plan
    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    let elapsed = model.time.seconds()
                    let position = plan.position(elapsed)
                    if let step = position.step, let pace = position.pace {
                        Text("\(step) of \(plan.paces.count) · \(pace.formatted()) breaths/min")
                    } else {
                        Text(plan.title)
                    }
                    Text(durationString(plan.limit.map { ceil($0 - elapsed) } ?? elapsed))
                        .font(.largeTitle)
                        .monospacedDigit()
                }
                PacedOrb(plan: plan, time: model.time, tempo: model.tempo, tick: model.tick)
                HStack {
                    PulseLabel(pulse: model.pulse, calm: plan.mode == .calm)
                    if let hrv = model.liveHRV {
                        Text("HRV \(Int(hrv.rounded())) ms").font(.subheadline).monospacedDigit()
                    }
                }
            }
            .padding()
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                if model.time.paused { model.resume() } else { model.pause() }
            } label: {
                Text(model.time.paused ? "Resume" : "Pause")
            }
            .buttonStyle(StartStyle())
            .padding()
        }
    }
}

extension View {
    func breathPanel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 14)
            .overlay(alignment: .bottom) { Color(white: 0.22).frame(height: 0.5) }
    }
}
#endif
