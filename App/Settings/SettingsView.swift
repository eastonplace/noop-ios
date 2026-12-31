import NOOPHealth
import NOOPImport
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import NOOPPipeline
import NOOPTraining
import PhotosUI
import SwiftUI

private enum Setting: String, CaseIterable {
    case profile = "Your profile"
    case whoop = "WHOOP"
    case notifications = "Notifications"
    case live = "Live Activities"
    case alarms = "Wake alarms"
    case shortcuts = "Siri & Shortcuts"
    case features = "Features"
    case today = "Customize Today"
    case health = "Apple Health"
    case strava = "Strava"
    case data = "Data & backups"
    case calibration = "Calibration"
    case changes = "What’s new"
    case about = "About NOOP"

    var symbol: String {
        switch self {
        case .profile: "person"
        case .whoop: "sensor"
        case .notifications: "bell"
        case .live: "waveform.path.ecg.rectangle"
        case .alarms: "alarm"
        case .shortcuts: "square.stack.3d.up"
        case .features: "switch.2"
        case .today: "rectangle.3.group"
        case .health: "heart"
        case .strava: "figure.run"
        case .data: "externaldrive"
        case .calibration: "slider.horizontal.3"
        case .changes: "gift"
        case .about: "info.circle"
        }
    }

    var row: some View {
        HStack(spacing: 13) {
            Image(systemName: symbol).font(.body.weight(.regular)).frame(width: 24)
                .foregroundStyle(Palette.soft).accessibilityHidden(true)
            Text(rawValue)
        }
    }

    var keywords: String {
        switch self {
        case .profile: "personal details goals units height weight age sex cycle period menstrual tracking heart rate sleep clock time 12 hour 24 hour"
        case .whoop: "devices Bluetooth sync connection battery strap"
        case .notifications: "alerts quiet hours wind down"
        case .live: "widgets heart rate workout lock screen cues broadcast"
        case .alarms: "sleep smart"
        case .shortcuts: "voice actions automation sync strap buzz journal moment Coach export readings route GPX FIT noop_sync.txt"
        case .features: "optional training plans coach journal water hydration caffeine drinks coffee mood check in breathe breathing guided run routes offline GPS Apple Maps streets"
        case .today: "tiles recovery order steps stress"
        case .health: "permissions HealthKit routes GPS"
        case .strava: "connect sharing auto post upload run running treadmill heart rate GPS routes FIT privacy client ID secret authorize"
        case .data: "privacy restore export import CSV FIT history original library cleanup"
        case .calibration: "baselines stress steps scoring recalibrate review missing scores earlier days history"
        case .changes: "recent updates change release"
        case .about: "source credits how scores work updates diagnostics"
        }
    }

    static func matches(_ text: String, profile: String, hasSource: Bool) -> Set<Setting> {
        let terms = text.split { !$0.isLetter && !$0.isNumber }
        return Set(allCases.filter { item in
            guard hasSource || item != .data else { return false }
            guard !terms.isEmpty else { return true }
            let index = item.rawValue + " " + item.keywords + (item == .profile ? " " + profile : "")
            return terms.allSatisfy { index.localizedStandardContains(String($0)) }
        })
    }
}

struct SettingsView: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let visible = Setting.matches(search, profile: hub.preferences.value.title, hasSource: hub.source != nil)
        SettingsList {
            if visible.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    Text("No matching settings").font(.body.weight(.medium))
                    Text("Try a name like Sleep, Strava or Units.").font(.subheadline).foregroundStyle(Palette.soft)
                }.padding(.vertical, 14)
            }
            if visible.contains(.profile) || visible.contains(.whoop) {
                Section {
                    if visible.contains(.profile) {
                        NavigationLink { ProfileView().plainBackButton() } label: {
                            HStack(spacing: 14) {
                                Portrait(diameter: 47)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hub.preferences.value.title.isEmpty ? "Your profile" : hub.preferences.value.title)
                                        .font(.title3.weight(.medium))
                                    Text("Personal details, goals and units").captionLabel()
                                }
                            }.padding(.vertical, 8)
                        }.accessibilityIdentifier("settings.profile")
                    }
                    if visible.contains(.whoop) {
                        NavigationLink { DeviceView().plainBackButton() } label: {
                            HStack(spacing: 14) {
                                StrapDrawing(height: 47).frame(width: 47)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(hub.wrist.paired ? hub.wrist.name : Setting.whoop.rawValue).font(.body.weight(.medium))
                                    Text(hub.wrist.state).captionLabel()
                                }
                                Spacer(minLength: 0)
                                FreshBattery(wrist: hub.wrist) { level, power in
                                    if let level {
                                        HStack(spacing: 6) {
                                            StrapGauge(level: level, charging: power.chargingAt != nil)
                                            Text("\(level)%").font(.subheadline.monospacedDigit())
                                        }.foregroundStyle(Palette.soft).fixedSize()
                                            .accessibilityElement(children: .combine)
                                            .accessibilityLabel("Battery \(level) percent" + (power.chargingAt == nil ? "" : ", charging"))
                                    }
                                }
                            }.padding(.vertical, 6)
                        }.accessibilityIdentifier("settings.whoop.manageDevices")
                    }
                }
            }
            group("Daily use", [.today, .features, .alarms, .notifications, .live], visible) {
                if visible.contains(.features) {
                    NavigationLink { FeatureSettings().plainBackButton() } label: { Setting.features.row }
                        .accessibilityIdentifier("settings.features")
                }
                if visible.contains(.today) {
                    NavigationLink { CustomizeView().plainBackButton() } label: { Setting.today.row }
                        .accessibilityIdentifier("settings.today")
                }
                if visible.contains(.alarms) {
                    NavigationLink { AlarmList().plainBackButton() } label: {
                        LabeledContent {
                            if let next = hub.wake.next {
                                Text(next.date, format: .dateTime.weekday().hour().minute()).font(.subheadline.monospacedDigit())
                            } else { Text("Off").font(.subheadline) }
                        } label: { Setting.alarms.row }
                    }.accessibilityIdentifier("settings.alarms")
                }
                if visible.contains(.notifications) {
                    NavigationLink { NotificationsView().plainBackButton() } label: { Setting.notifications.row }
                        .accessibilityIdentifier("settings.notifications")
                }
                if visible.contains(.live) {
                    NavigationLink { LiveSettings().plainBackButton() } label: { Setting.live.row }
                        .accessibilityIdentifier("settings.live")
                }
            }
            group("Connections", [.health, .strava, .shortcuts], visible) {
                if visible.contains(.health) { healthLink }
                if visible.contains(.strava) {
                    NavigationLink { StravaSettings().plainBackButton() } label: {
                        LabeledContent {
                            Text(stravaStatus).font(.subheadline)
                        } label: { Setting.strava.row }
                    }.accessibilityIdentifier("settings.strava")
                }
                if visible.contains(.shortcuts) {
                    NavigationLink { ShortcutGuide().plainBackButton() } label: { Setting.shortcuts.row }
                        .accessibilityIdentifier("settings.shortcuts")
                }
            }
            group("History & scores", [.data, .calibration], visible) {
                if visible.contains(.data) { dataLink }
                if visible.contains(.calibration) {
                    NavigationLink { CalibrationView().plainBackButton() } label: { Setting.calibration.row }
                        .accessibilityIdentifier("settings.calibration")
                }
            }
            if visible.contains(.changes) || visible.contains(.about) {
                Section {
                    if visible.contains(.changes) {
                        NavigationLink { ReleasesView().plainBackButton() } label: {
                            LabeledContent { Text(AppChangelog.currentVersion).font(.subheadline) } label: { Setting.changes.row }
                        }.accessibilityIdentifier("settings.row.recentUpdates")
                    }
                    if visible.contains(.about) {
                        NavigationLink { AboutView().plainBackButton() } label: { Setting.about.row }
                            .accessibilityIdentifier("settings.about")
                    }
                } header: { if search.isEmpty { Text("NOOP") } }
            }
            if hub.preferences.saveFailed {
                Text("Some preferences couldn’t be read. Previous settings are still on this iPhone.")
                    .font(.footnote).foregroundStyle(Palette.orange)
            }
        }
        .accessibilityIdentifier("settings.root")
        .navigationTitle("Settings")
        .inlineSearch("Search settings", text: $search, id: "settings.search")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }.font(.subheadline.weight(.medium)).accessibilityIdentifier("settings.done")
            }.plainChrome()
        }
    }

    @ViewBuilder private func group<Rows: View>(_ title: String, _ members: Set<Setting>,
                                               _ visible: Set<Setting>, @ViewBuilder rows: () -> Rows) -> some View {
        if !visible.isDisjoint(with: members) {
            Section { rows() } header: { if search.isEmpty { Text(title) } }
        }
    }

    private var stravaStatus: String {
        let link = hub.strava
        if link.differentOwner { return "Other WHOOP" }
        if link.reconnectNeeded { return "Sign in" }
        if link.connected { return "Connected" }
        return link.available ? "Connect" : ""
    }

    @ViewBuilder private var healthLink: some View {
        if let session = hub.source, let health = hub.health {
            NavigationLink { HealthSettingsView(session: session, bridge: health).plainBackButton() } label: {
                Setting.health.row
            }.accessibilityIdentifier("settings.health")
        } else {
            LabeledContent {
                Text(hub.preferences.isolated ? "Separate library" : hub.launch.quiet ? "Off in preview" : "Reconnect to enable")
                    .font(.subheadline)
            } label: { Setting.health.row }
        }
    }

    @ViewBuilder private var dataLink: some View {
        if let session = hub.source {
            NavigationLink {
                DataManagementView(session: session, isTraining: {
                    session.token != hub.source?.token || hub.changingSource || !hub.training.canRefreshHistory
                }, canReturnToOriginal: {
                    session.token == hub.source?.token && !hub.changingSource && hub.training.canLeaveFailedRestore
                }, onChange: {
                    Task {
                        guard session.token == hub.source?.token, !hub.changingSource else { return }
                        let refreshed = await hub.training.refreshHistory()
                        guard session.token == hub.source?.token, !hub.changingSource else { return }
                        if !refreshed { hub.notice = "Open Train again to refresh the workout history." }
                        await hub.rescore(.manual, reload: true)
                    }
                }).task { if hub.training.restoring { await hub.training.restore() } }.plainBackButton()
            } label: { Setting.data.row }
            .accessibilityIdentifier("settings.data")
            if session.store.isIsolated && !hub.launch.quiet { OriginalCleanup(session: session) }
        }
    }
}

struct ProfileView: View {
    @Environment(Hub.self) private var hub
    @State private var image: PhotosPickerItem?
    @State private var imageFailure = false
    @FocusState private var editing: Bool
    var body: some View {
        @Bindable var prefs = hub.preferences
        let metric = prefs.value.units.metric
        let hasPhoto = prefs.avatar != nil
        SettingsList {
            Section {
                FlexibleRow(spacing: 18) {
                    PhotosPicker(selection: $image, matching: .images) {
                        VStack(spacing: 6) {
                            Portrait(diameter: 56)
                            Text(hasPhoto ? "Edit photo" : "Add photo").font(.footnote)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select profile picture")
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Name").captionLabel().accessibilityHidden(true)
                        TextField("Name", text: $prefs.value.title).font(.title3.weight(.medium))
                            .textContentType(.givenName).focused($editing)
                            .frame(minHeight: 44)
                    }
                }.padding(.vertical, 10)
                if prefs.avatar != nil {
                    Button("Remove picture", role: .destructive) { prefs.avatar = nil; image = nil }
                }
                if imageFailure { Text("Couldn’t load that photo.").font(.caption) }
                if prefs.value.birthday == nil {
                    if let age = prefs.value.age { LabeledContent("Age", value: "\(age)") }
                    Button("Set birthday") {
                        prefs.value.birthday = Calendar.current.date(byAdding: .year, value: -(prefs.value.age ?? 25), to: Date())
                    }
                } else {
                    DatePicker("Birthday", selection: Binding(get: { prefs.value.birthday ?? Date() },
                               set: { prefs.value.birthday = $0; prefs.value.age = nil }), in: ...Date(), displayedComponents: .date)
                    Button("Clear birthday", role: .destructive) { prefs.value.birthday = nil; prefs.value.age = nil }
                }
                NOOPChoice("Sex", selection: $prefs.value.sex, options: ["unspecified", "female", "male", "nonbinary"]) {
                    $0 == "unspecified" ? "Not set" : $0.capitalized
                }
                number("Weight", metric ? "kg" : "lb", stored: $prefs.value.weight, factor: metric ? 1 : 2.20462262185)
                number("Height", metric ? "cm" : "in", stored: $prefs.value.height, factor: metric ? 1 : 1/2.54)
                number("Waist", metric ? "cm" : "in", stored: $prefs.value.waist, factor: metric ? 1 : 1/2.54)
                HStack {
                    Text("Max heart rate")
                    Spacer()
                    TextField("Max heart rate", value: $prefs.value.hrMax, format: .number.grouping(.never), prompt: Text("Auto").foregroundColor(Palette.faint))
                        .multilineTextAlignment(.trailing).keyboardType(.numberPad).focused($editing).frame(width: 76)
                        .accessibilityLabel("Max heart rate, beats per minute")
                        .accessibilityIdentifier("profile.maxHeartRate")
                    Text("bpm").foregroundStyle(.secondary)
                }
                if let maxHR = prefs.value.hrMax, !(80...240).contains(maxHR) {
                    Text("Use 80–240 bpm or clear the field to estimate automatically.").font(.footnote).foregroundStyle(Palette.orange)
                }
            } footer: { SettingsHint("NOOP uses these details to estimate heart rate zones, effort and energy. Missing details can limit estimates.") }
            if let session = hub.source, session.supportsCycleLog {
                Section {
                    NavigationLink("Cycle tracking") { CycleSettings(session: session).plainBackButton() }
                        .accessibilityIdentifier("profile.cycle")
                }
            }
            Section("Daily goals") {
                Stepper("Sleep · \(Language.duration(minutes: Double(prefs.value.sleepGoal)))",
                        value: $prefs.value.sleepGoal, in: 240...720, step: 15)
                Stepper("Steps · \(prefs.value.stepGoal)", value: $prefs.value.stepGoal, in: 500...50_000, step: 500)
            }
            Section("Units") {
                NOOPChoice("Clock", selection: $prefs.clockDisplay, options: ClockDisplay.allCases) { display in
                    switch display {
                    case .system: "System"
                    case .twelveHour: "12-hour"
                    case .twentyFourHour: "24-hour"
                    }
                }.accessibilityIdentifier("profile.clock")
                NOOPChoice("Measurements", selection: $prefs.value.units.metric, options: [true, false]) {
                    $0 ? "Metric" : "Imperial"
                }
                NOOPChoice("Temperature", selection: $prefs.value.units.fahrenheit, options: [false, true]) {
                    $0 ? "Fahrenheit" : "Celsius"
                }
                NOOPChoice("Strain", selection: $prefs.value.units.strain100, options: [false, true]) {
                    $0 ? "0–100" : "0–21"
                }
            }
        }
        .navigationTitle("Profile")
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if editing {
                HStack {
                    Spacer()
                    Button("Done") { editing = false }
                        .font(.body.weight(.medium)).frame(minWidth: 52, minHeight: 44)
                        .accessibilityIdentifier("profile.done")
                }
                .padding(.horizontal, 16).background(Palette.canvas)
                .overlay(alignment: .top) { Divider() }
            }
        }
        .task(id: image) {
            guard let image else { return }
            imageFailure = false
            if let data = try? await image.loadTransferable(type: Data.self),
               let value = await Self.thumbnail(data), !Task.isCancelled { prefs.avatar = value }
            else if !Task.isCancelled { imageFailure = true }
        }
        .onDisappear {
            hub.applyProfile()
        }
    }

    func number(_ title: String, _ unit: String, stored: Binding<Double?>, factor: Double) -> some View {
        let value = Binding<Double?>(get: { stored.wrappedValue.map { $0 * factor } },
                                     set: { stored.wrappedValue = $0.map { $0 / factor } })
        return HStack {
            Text(title)
            Spacer()
            TextField(title, value: value, format: .number.precision(.fractionLength(0...1)), prompt: Text("—").foregroundColor(Palette.faint))
                .monospacedDigit().multilineTextAlignment(.trailing).keyboardType(.decimalPad).focused($editing)
                .accessibilityLabel("\(title), \(unit)")
                .frame(maxWidth: 120)
            Text(unit).foregroundStyle(.secondary).accessibilityHidden(true)
        }
    }

    nonisolated static func thumbnail(_ data: Data) async -> Data? {
        await Preferences.thumbnail(data)?.jpegData(compressionQuality: 0.82)
    }
}

struct CustomizeView: View {
    @Environment(Hub.self) private var hub
    static let available: [Measure] = [.hrv, .restingHR, .stress, .steps, .respiratoryRate, .oxygen, .temperature,
                                       .energy, .sleepMinutes, .sleepNeed, .sleepDebt, .deep, .rem, .weight, .trainingLoad]
    var body: some View {
        @Bindable var prefs = hub.preferences
        let shown = prefs.value.tiles
        let available = Self.available.filter { !shown.contains($0) }
        SettingsList {
            if shown.isEmpty {
                Text("Choose a metric below to show it on Today. The first two readings appear above heart rate.")
                    .font(.subheadline).foregroundStyle(Palette.soft)
            } else {
                VStack(alignment: .leading, spacing: 15) {
                    if let data = hub.dashboard.data {
                        if !hub.dashboard.current {
                            Text(hub.dashboard.day, format: .dateTime.month().day().year())
                                .environment(\.timeZone, hub.clock.calendar.timeZone)
                                .font(.footnote).foregroundStyle(Palette.soft)
                        }
                        TopReadings(data: data, preview: true)
                    }
                    Text("The first two readings appear above heart rate. Drag to change their order.")
                        .font(.footnote).foregroundStyle(Palette.soft)
                }
                .padding(.vertical, 8)
                .listRowSeparator(.hidden)
                Section("Shown on Today") {
                    ForEach(shown) { metric in
                        FlexibleRow(spacing: 4) {
                            Text(metric.label)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityValue(shown.prefix(2).contains(metric) ? "At the top" : "")
                                .accessibilityIdentifier("customize.\(metric.rawValue)")
                            Button {
                                prefs.value.tiles.removeAll { $0 == metric }
                            } label: {
                                Text("Remove").font(.footnote).foregroundStyle(Palette.soft)
                                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(metric.label)")
                            .padding(.trailing, 8)
                        }
                        .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                    }
                    .onMove { source, destination in prefs.value.tiles.move(fromOffsets: source, toOffset: destination) }
                }
            }
            if !available.isEmpty {
                Section("Add a metric") {
                    ForEach(available) { metric in
                        Button { prefs.value.tiles.append(metric) } label: {
                            HStack {
                                Text(metric.label)
                                Spacer()
                                Text("Add").font(.footnote).foregroundStyle(Palette.soft)
                            }
                            .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add \(metric.label)")
                        .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                    }
                }
            }
            Section {
                Button("Restore default order") { prefs.value.tiles = Personalization.defaultTiles }
            }
        }.navigationTitle("Customize Today").environment(\.editMode, .constant(.active))
    }
}

private struct CalibrationView: View {
    @Environment(Hub.self) private var hub
    @State private var reset = false
    var body: some View {
        @Bindable var prefs = hub.preferences
        SettingsList {
            Section {
                Toggle("Personal stress baseline", isOn: $prefs.value.personalStress)
            } footer: {
                SettingsHint("Use your recent nights to put daytime heart rate in context. Past stress scores stay the same.")
            }
            if hub.historyEnabled, let session = hub.source {
                EarlierDaysLink(session: session)
            }
            Section {
                Stepper("Ticks per step · \(prefs.value.ticksPerStep, specifier: "%.2f")", value: $prefs.value.ticksPerStep, in: 0.5...30, step: 0.05)
                Button("Restore step scale") { prefs.value.ticksPerStep = 1 }
            } header: { Text("Walking") } footer: { SettingsHint("Adjust this only after comparing the strap’s count with a walk you counted yourself.") }
            Section {
                if let date = prefs.value.baselineReset { LabeledContent("Since", value: date.formatted(date: .abbreviated, time: .omitted)) }
                Button("Start a new baseline") { reset = true }
                if prefs.value.baselineReset != nil { Button("Use all prior nights") { prefs.value.baselineReset = nil } }
            } header: { Text("Recovery") } footer: { SettingsHint("Past readings and scores stay in your history. A new baseline can take several nights.") }
        }.navigationTitle("Calibration")
        .confirmationDialog("Use new readings for your baseline?", isPresented: $reset, titleVisibility: .visible) {
            Button("Start today") { prefs.value.baselineReset = hub.clock.start(of: Date()) }
        }
    }
}
