import NOOPLogic
import SwiftUI

struct PermissionLink: View {
    @Environment(\.openURL) private var openURL
    var body: some View {
        if let address = URL(string: UIApplication.openNotificationSettingsURLString) {
            Button("Open iPhone notification settings") { openURL(address) }
        }
    }
}

struct NotificationsView: View {
    @Environment(Hub.self) private var hub
    @Environment(\.scenePhase) private var phase
    @State private var requesting = false

    var body: some View {
        @Bindable var prefs = hub.preferences
        SettingsList {
            delivery
            choices("Daily", [.morning, .target, .reachedTarget, .windDown, .workout])
            let features = prefs.value.features
            choices("Reminders", [Notice.plan, .journal, .weekly].filter {
                ($0 != .journal || features.journal) && ($0 != .plan || features.trainingPlans)
            })
            choices("WHOOP", [.lowBattery, .batteryFull, .disconnected])
            if hub.alerts.canPrompt { checkIns }
            WindDownTiming(settings: $prefs.value)
            ReminderTiming(alerts: $prefs.value.alerts, features: features)
            Section {
                Toggle("Quiet hours", isOn: $prefs.value.alerts.quiet.enabled)
                if prefs.value.alerts.quiet.enabled {
                    ClockField(title: "From", minute: $prefs.value.alerts.quiet.start)
                    ClockField(title: "To", minute: $prefs.value.alerts.quiet.end)
                    if prefs.value.alerts.quiet.start == prefs.value.alerts.quiet.end {
                        SettingsHint("Choose different times to silence alerts.")
                    }
                }
                Toggle("Pause morning coaching", isOn: $prefs.value.alerts.paused)
                Toggle("Show health details", isOn: $prefs.value.alerts.showDetails)
            } header: { Text("Delivery & privacy") } footer: {
                SettingsHint("Pausing coaching also pauses overnight check-ins. Health details add scores and workout names to notifications.")
            }
            if hub.alerts.allowed && !hub.alerts.upcoming.isEmpty {
                upcoming
            }
            Section {
                ZoneCueLink()
                NavigationLink("Live Activities", destination: LiveSettings().plainBackButton())
            }
        }
        .navigationTitle("Notifications")
        .disabled(hub.needsConnection || hub.changingSource)
        .safeAreaInset(edge: .top) { ReconnectForSharing() }
        .task(id: phase) {
            guard phase == .active, !hub.launch.quiet else { return }
            await hub.alerts.refreshPermission()
            if !Task.isCancelled { await hub.schedule() }
        }
        .onChange(of: prefs.value.alerts) { _, _ in Task { await hub.schedule() } }
        .onChange(of: prefs.value.windDownByWeekday) { _, _ in Task { await hub.schedule() } }
    }

    private var status: String {
        if hub.needsConnection { return "Reconnect WHOOP" }
        if hub.launch.quiet { return "Demo mode" }
        if hub.alerts.permission == .denied { return "Off in Settings" }
        if hub.preferences.value.alerts.enabled.isEmpty && hub.alerts.prompts.empty { return "Off" }
        if !hub.alerts.allowed { return "Needs permission" }
        if hub.alerts.permission == .provisional { return "Quiet delivery" }
        let count = hub.alerts.queued - hub.alerts.backups
        return count > 0 ? "On · \(count) scheduled" : "On"
    }

    private var delivery: some View {
        let prefs = hub.preferences
        let empty = prefs.value.alerts.enabled.isEmpty && hub.alerts.prompts.empty
        return Section {
            LabeledContent("On this iPhone", value: status)
            if !hub.launch.quiet {
                if hub.alerts.permission == .denied || hub.alerts.permission == .provisional {
                    PermissionLink()
                }
                if hub.alerts.permission != .denied && (empty || !hub.alerts.allowed) {
                    Button(empty ? "Enable daily alerts" : "Allow notifications", systemImage: "bell.badge") {
                        request {
                            if empty { prefs.value.alerts.enabled = Notice.essentials }
                        }
                    }.disabled(requesting).accessibilityIdentifier("notifications.enable")
                }
                if !empty {
                    Button("Turn off alerts") {
                        prefs.value.alerts.enabled = []
                        for kind in AlertPrompt.allCases where hub.alerts.prompts.enabled(kind) {
                            hub.alerts.setPrompt(kind, enabled: false)
                        }
                    }.disabled(requesting)
                }
                if let issue = hub.alerts.lastIssue { SettingsHint(issue) }
            }
        } footer: {
            if hub.launch.quiet {
                SettingsHint("Demo mode doesn’t send notifications.")
            } else if empty && hub.alerts.permission != .denied {
                SettingsHint("Daily alerts include your morning summary, strain target, wind-down, workout summaries, low battery and sync problems.")
            } else {
                SettingsHint("Wake alarms are managed separately.")
            }
        }
    }

    private func choices(_ title: String, _ kinds: [Notice]) -> some View {
        Section(title) {
            ForEach(kinds) { kind in
                let prefs = hub.preferences
                let selected = prefs.value.alerts.enabled.contains(kind)
                Toggle(kind.title, isOn: Binding(
                    get: { prefs.value.alerts.enabled.contains(kind) },
                    set: { enabled in
                        if enabled { request { prefs.value.alerts.enabled.insert(kind) } }
                        else { prefs.value.alerts.enabled.remove(kind) }
                    }
                ))
                .disabled(requesting || hub.launch.quiet || (hub.alerts.permission == .denied && !selected))
                .accessibilityIdentifier("notifications.\(kind.rawValue)")
            }
        }
    }

    private var checkIns: some View {
        Section {
            DisclosureGroup("Quiet check-ins") {
                ForEach(AlertPrompt.allCases) { kind in
                    let alerts = hub.alerts
                    Toggle(isOn: Binding(
                        get: { alerts.prompts.enabled(kind) },
                        set: { enabled in
                            if enabled { request { alerts.setPrompt(kind, enabled: true) } }
                            else { alerts.setPrompt(kind, enabled: false) }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.title)
                            switch kind {
                            case .removed: SettingsHint("When your connected strap loses skin contact.")
                            case .returned: SettingsHint("When contact and a live pulse return.")
                            case .movement: SettingsHint("After a sync shows 45 minutes of low movement, 9 AM–5 PM.")
                            case .recharge: SettingsHint("When the past day’s battery drop matches or exceeds the charge left.")
                            case .patterns: SettingsHint("When two nights differ from your usual range. For reflection only.")
                            }
                        }
                    }
                    .disabled(requesting || (alerts.permission == .denied && !alerts.prompts.enabled(kind)))
                    .accessibilityIdentifier("notifications.prompt.\(kind.rawValue)")
                }
                SettingsHint("Silent, with no health details. Applies to this WHOOP. Once per day per check-in, or once per charge cycle. Paused during workouts, quiet hours and around wake alarms.")
            }
        }
    }

    private var upcoming: some View {
        Section("Scheduled on this iPhone") {
            ForEach(hub.alerts.upcoming.prefix(10)) { item in
                LabeledContent(item.title) {
                    switch item.trigger {
                    case .once(let date): Text(date, format: .dateTime.weekday().hour().minute())
                    case .repeating(let day, let minute):
                        let label = day.flatMap { (1...7).contains($0) ? Calendar.current.shortWeekdaySymbols[$0-1] : nil }
                        if let time = DayClock().occurrence(minute, on: Date()) {
                            Text("\(label ?? "Daily") · \(time, style: .time)")
                        }
                    }
                }.font(.subheadline).monospacedDigit()
            }
        }
    }

    private func request(_ granted: @escaping @MainActor () -> Void) {
        guard !requesting, !hub.needsConnection, !hub.changingSource, !hub.launch.quiet else { return }
        if hub.alerts.allowed { granted(); return }
        requesting = true
        let original = hub.source
        Task {
            defer { requesting = false }
            if await hub.alerts.ask(), !hub.needsConnection, !hub.changingSource,
               let original, hub.source?.store === original.store, hub.source?.token == original.token { granted() }
        }
    }
}

private struct WindDownTiming: View {
    @Binding var settings: Personalization
    @State private var expanded = false

    var body: some View {
        let enabled = settings.alerts.enabled.contains(.windDown)
        let count = settings.windDownByWeekday.count
        Section {
            if enabled {
                Stepper(settings.alerts.windDownLead == 0 ? "At bedtime" : "\(settings.alerts.windDownLead) min before bed",
                        value: $settings.alerts.windDownLead, in: 0...120, step: 5)
                usualWake
            }
            DisclosureGroup(isExpanded: $expanded) {
                if !enabled { usualWake }
                ForEach(Array(2...7) + [1], id: \.self) { day in
                    let name = Calendar.current.weekdaySymbols[day - 1]
                    HStack {
                        ClockField(title: name, minute: Binding(
                            get: { Schedule.wakeMinute(settings, weekday: day) },
                            set: { settings.windDownByWeekday[day] = $0 }
                        )).accessibilityIdentifier("windDown.day.\(day)")
                        if settings.windDownByWeekday[day] != nil {
                            Button { settings.windDownByWeekday[day] = nil } label: {
                                Image(systemName: "arrow.counterclockwise").frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }.buttonStyle(.borderless).accessibilityLabel("Reset \(name)")
                        }
                    }
                }
                if count > 0 {
                    Button("Reset all days") { settings.windDownByWeekday.removeAll() }
                        .accessibilityIdentifier("windDown.reset")
                }
            } label: {
                LabeledContent("Wake by day", value: count == 0 ? "Automatic" : "\(count) custom")
            }
        } header: { Text("Wind-down") } footer: {
            if enabled || expanded || count > 0 {
                SettingsHint("Bedtime uses that day’s first alarm or your usual wake time. Custom times take priority here and leave wrist alarms unchanged.")
                if enabled { SettingsHint("Quiet hours can move the reminder earlier.") }
            }
        }
    }

    private var usualWake: some View {
        ClockField(title: "Usual wake time", minute: $settings.alerts.wake)
    }
}

private struct ReminderTiming: View {
    @Binding var alerts: AlertPreferences
    let features: FeatureChoices
    var body: some View {
        if features.trainingPlans && alerts.enabled.contains(.plan) {
            Section {
                Stepper(alerts.planLead == 0 ? "At start time" : "\(alerts.planLead) min before",
                        value: $alerts.planLead, in: 0...120, step: 5)
            } header: { Text("Planned workouts") } footer: {
                SettingsHint("Applies to plans with reminders turned on.")
            }
        }
        if features.journal && alerts.enabled.contains(.journal) {
            Section {
                ClockField(title: "Time", minute: $alerts.journalTime)
                DisclosureGroup {
                    Weekdays(days: $alerts.journalDays)
                } label: {
                    let count = alerts.journalDays.count
                    LabeledContent("Repeat", value: count == 0 || count == 7 ? "Every day" : count == 1 ? "1 day" : "\(count) days")
                }
            } header: { Text("Journal check-in") } footer: {
                if alerts.quiet.contains(alerts.journalTime) {
                    SettingsHint("This time falls in quiet hours. Choose another time to receive the reminder.")
                }
            }
        }
        if alerts.enabled.contains(.weekly) {
            Section {
                NOOPChoice("Day", selection: $alerts.weeklyDay, options: Array(1...7)) { day in
                    Calendar.current.weekdaySymbols[day - 1]
                }
                ClockField(title: "Time", minute: $alerts.weeklyTime)
            } header: { Text("Weekly review") } footer: {
                if alerts.quiet.contains(alerts.weeklyTime) {
                    SettingsHint("This time falls in quiet hours. Choose another time to receive the review.")
                }
            }
        }
    }
}

struct LiveSettings: View {
    @Environment(Hub.self) private var hub
    var focusWidgets = false
    private var demo: Bool { hub.launch.quiet && !hub.launch.previewLive }

    var body: some View {
        @Bindable var preferences = hub.preferences
        SettingsList {
            if focusWidgets { widgets }
            availability
            activities
            if !focusWidgets { widgets }
            Section("WHOOP") {
                Toggle("Interval and rest cues", isOn: $preferences.value.live.wristCues)
                ZoneCueLink()
            }
        }
        .navigationTitle(focusWidgets ? "Widgets" : "Live Activities")
        .disabled(hub.needsConnection || hub.changingSource)
        .safeAreaInset(edge: .top) { ReconnectForSharing() }
    }

    private var availability: some View {
        Section {
            LabeledContent("Status", value: status)
            if !demo && !hub.needsConnection {
                if !hub.live.systemEnabled, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iPhone settings", destination: url)
                } else if hub.live.showing != nil, let update = hub.live.lastUpdate {
                    LabeledContent("Last update") { Text(update, style: .time) }
                } else if canResume {
                    Button("Resume Live Activity") {
                        hub.live.restart()
                        hub.refreshSurfaces()
                    }
                }
                if let issue = hub.live.issue { SettingsHint(issue) }
            }
        }
    }

    private var status: String {
        if demo { return "Demo mode" }
        if hub.needsConnection { return "Reconnect WHOOP" }
        guard hub.live.systemEnabled else { return "Off in Settings" }
        switch hub.live.showing {
        case .heart: return "Heart rate"
        case .lift: return "Lift"
        case .workout: return "Workout"
        case .sync: return "Syncing"
        case nil:
            if canResume { return "Dismissed" }
            return hub.live.activityPolicy?.hasActivity == true ? "Ready" : "Off"
        }
    }

    private var canResume: Bool {
        let live = hub.preferences.value.live
        guard hub.live.systemEnabled, hub.live.showing == nil else { return false }
        switch hub.live.dismissedKind {
        case .heart: return !hub.automaticHeartRate && live.heart && live.details
        case .workout: return live.workout && hub.training.live?.isLift == false
        case .lift: return live.lift && hub.training.live?.isLift == true
        case .sync, nil: return false
        }
    }

    private var activities: some View {
        @Bindable var preferences = hub.preferences
        let policy = preferences.value.live
        let enabling = !policy.hasActivity
        return Section {
            Button {
                var live = preferences.value.live
                live.heart = enabling
                live.workout = enabling
                live.lift = enabling
                live.sync = enabling && hub.historyEnabled
                preferences.value.live = live
            } label: {
                Text(enabling ? "Enable all Live Activities" : "Turn off all Live Activities")
                    .fontWeight(.medium)
            }
            .accessibilityIdentifier(enabling ? "live.enable" : "live.disable")
            .accessibilityHint("Keeps your widget and privacy settings.")
            Toggle(isOn: $preferences.value.live.heart) {
                Text("Heart rate outside workouts")
                if hub.automaticHeartRate {
                    Text("Hidden in Automatic mode.")
                }
            }.accessibilityIdentifier("live.heart")
            Toggle("Workouts", isOn: $preferences.value.live.workout).accessibilityIdentifier("live.workout")
            Toggle("Lift", isOn: $preferences.value.live.lift).accessibilityIdentifier("live.lift")
            if hub.historyEnabled {
                Toggle("Manual sync", isOn: $preferences.value.live.sync).accessibilityIdentifier("live.sync")
            }
            Toggle("Show health details", isOn: $preferences.value.live.details).accessibilityIdentifier("live.details")
            NavigationLink("Preview Live Activities") {
                SurfacePreview(preferences: hub.preferences).plainBackButton()
            }.accessibilityIdentifier("live.preview")
        } header: { Text("Lock Screen & Dynamic Island") } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if enabling {
                    SettingsHint("Enabling activities preserves your privacy and widget settings.")
                }
                if !policy.details {
                    SettingsHint("Health details are off. Heart rate, workout names, distance and exercise details stay hidden.")
                } else if policy.heart && hub.automaticHeartRate {
                    SettingsHint("To show heart rate outside workouts, turn on Always Live in WHOOP → Power & diagnostics.")
                } else if policy.heart {
                    SettingsHint("Open NOOP with a fresh WHOOP reading to start heart rate. Workouts take priority. iOS limits updates.")
                } else if policy.sync && hub.historyEnabled {
                    SettingsHint("Pull down on Today to follow a manual sync.")
                }
            }
        }
    }

    private var widgets: some View {
        @Bindable var prefs = hub.preferences
        let live = prefs.value.live
        return Section {
            Toggle("Share scores with widgets", isOn: $prefs.value.live.widgets)
                .accessibilityIdentifier("widgets.scores")
            Toggle("Include vitals and trends", isOn: $prefs.value.live.widgetVitals)
                .disabled(!live.widgetVitals && (!live.widgets || !live.details))
                .accessibilityIdentifier("widgets.vitals")
            NavigationLink("Preview widgets") {
                SurfacePreview(widgets: true, preferences: hub.preferences).plainBackButton()
            }.accessibilityIdentifier("widgets.preview")
            if let issue = hub.live.widgetPublisher.issue { SettingsHint(issue) }
        } header: { Text(focusWidgets ? "Widget sharing" : "Widgets") } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if demo {
                    SettingsHint("Demo mode doesn’t update widgets.")
                } else if !live.widgets {
                    SettingsHint("Share a snapshot of scores, stress, targets and WHOOP status on this iPhone.")
                }
                if live.widgetVitals && !live.widgets {
                    SettingsHint("Vitals and trends are paused until you turn on sharing.")
                }
                if live.widgets && !live.details {
                    SettingsHint("Vitals, trends and Coach briefs are hidden while Show health details is off.")
                } else if live.widgets {
                    SettingsHint(live.widgetVitals
                        ? "Includes heart rate, HRV, resting heart rate and recent trends."
                        : "Vitals and trends stay private until you include them.")
                    SettingsHint(prefs.value.showCoach
                        ? "Coach briefs need separate permission in Coach privacy."
                        : "For Coach briefs, enable Quick access to Coach in Customize Today, then allow briefs in Coach privacy.")
                }
            }
        }
    }
}

private struct ReconnectForSharing: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        if hub.needsConnection {
            Button {
                hub.panel = .device
            } label: {
                Label("Reconnect WHOOP to enable sharing", systemImage: "link")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 50)
            }.background(Palette.canvas)
        }
    }
}
