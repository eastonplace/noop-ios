import SwiftUI
import NOOPLogic
import NOOPBluetooth
import NOOPDeviceTools
import NOOPTraining
import NOOPStorage
import NOOPPipeline

struct DeviceView: View {
    @Environment(\.locale) private var locale
    @Environment(Hub.self) private var hub
    private enum Intent { case broadcast, buzz }
    private struct Request {
        let intent: Intent
        let owner: SourceToken
        let device: UUID
        let radio: StrapClient
    }
    @State private var request: Request?
    private struct Candidate: Identifiable {
        var id: UUID { device.id }
        let device: StrapDevice
        let source: SourceToken
    }
    @State private var confirming: Candidate?
    @State private var reviewing: Candidate?

    private func alarmAtRisk(_ target: Candidate) -> Bool {
        hub.wrist.paired && hub.source?.token == target.source &&
        hub.source?.source.peripheralID != target.id &&
        (hub.wake.next != nil || hub.wake.awaitingClear || hub.wake.confirmed != nil)
    }

    var body: some View {
        let wrist = hub.wrist
        SettingsList {
            if wrist.paired { currentDevice }
            if !wrist.paired { pairing }
            if wrist.paired || hub.canLinkHistory || hub.dashboard.data?.measured != nil {
                Section {
                    NavigationLink("Power & diagnostics") { DeviceToolsView(tools: wrist.tools, historyEnabled: hub.historyEnabled).plainBackButton() }
                        .accessibilityIdentifier("device.power")
                }
                if wrist.verified {
                    Section {
                        Text(wrist.radio?.broadcastStatus.detail ?? "Broadcast status unknown")
                            .font(.footnote).foregroundStyle(Palette.soft)
                        Button("Start broadcasting heart rate") { confirm(.broadcast) }
                        Button("Stop broadcasting") { wrist.radio?.setBroadcast(false) }
                        Button("Buzz my WHOOP") { confirm(.buzz) }
                    } header: { Text("Wrist controls") } footer: {
                        SettingsHint("Check the receiving device to confirm it can read your heart rate.")
                    }
                }
                if let device = hub.source?.source.peripheralID { StrapTapPicker(device: device).id(device) }
            }
            if wrist.paired { pairing }
        }
        .navigationTitle("WHOOP")
        .onDisappear { wrist.stopSearch() }
        .onChange(of: hub.source?.token) { confirming = nil; request = nil; reviewing = nil }
        .sheet(item: $reviewing) { target in
            NavigationStack {
                if hub.source?.token == target.source && !hub.changingSource {
                    AlarmList(reviewOwner: target.source).toolbar { CloseButton() }
                }
            }
            .preferredColorScheme(.dark)
        }
        .onChange(of: wrist.verified) { if !wrist.verified { request = nil } }
        .onChange(of: hub.training.isActive) { _, active in
            if active { wrist.stopSearch(); confirming = nil; reviewing = nil }
        }
        .confirmationDialog(request?.intent == .broadcast ? "Let nearby equipment read your heart rate?" : "Buzz this WHOOP now?",
            isPresented: Binding(get: { request != nil }, set: { if !$0 { request = nil } }),
            titleVisibility: .visible, presenting: request) { choice in
            Button(choice.intent == .broadcast ? "Start broadcasting" : "Buzz once") {
                guard !hub.changingSource, !hub.needsConnection, hub.source?.token == choice.owner,
                      hub.wrist.verified, hub.wrist.radio === choice.radio,
                      choice.radio.activeID == choice.device else { return }
                switch choice.intent {
                case .broadcast: choice.radio.setBroadcast(true)
                case .buzz: choice.radio.buzz()
                }
            }
        }
        .confirmationDialog("Connect to this WHOOP?",
            isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }),
            titleVisibility: .visible, presenting: confirming) { candidate in
            if alarmAtRisk(candidate) {
                Button("Review wake alarms") { reviewing = candidate }
            }
            if hub.canLinkHistory {
                Button("Link to current history") { choose(candidate, link: true) }
                Button("Use separate history") { choose(candidate) }
            } else {
                Button("Connect to \(candidate.device.name)") { choose(candidate) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { candidate in
            if alarmAtRisk(candidate) {
                Text("Your current WHOOP may still ring after you switch. Review its alarms first or connect anyway.")
            } else if wrist.paired {
                Text("New readings will use this WHOOP’s history. Your current history will stay on this iPhone.")
            } else { Text("Use this strap for new readings, workouts and alarms.") }
        }
    }

    private func confirm(_ intent: Intent) {
        guard let source = hub.source, let device = source.source.peripheralID, let radio = hub.wrist.radio,
              hub.wrist.verified, radio.activeID == device, !hub.changingSource, !hub.needsConnection else { return }
        request = Request(intent: intent, owner: source.token, device: device, radio: radio)
    }

    private func choose(_ candidate: Candidate, link: Bool = false) {
        Task {
            guard hub.source?.token == candidate.source, !hub.launch.quiet, !hub.changingSource,
                  hub.wrist.radio?.search.devices.contains(where: { $0.id == candidate.device.id }) == true else { return }
            await hub.choose(candidate.device, linkCurrent: link)
        }
    }

    @ViewBuilder private var pairing: some View {
        if let session = hub.source { nearby.modifier(SavedHistories(session: session)) }
        else { nearby }
    }

    private var nearby: some View {
        let wrist = hub.wrist
        let search = wrist.radio?.search
        let current = hub.source?.source.peripheralID
        let results = search?.devices.filter { $0.id != current } ?? []
        let paired = wrist.paired
        let active = search?.active == true
        let retry = search?.phase == .stopped || search?.phase == .finished
        let disabled = hub.training.isActive || hub.launch.quiet || hub.changingSource || search == nil
        return Section {
            VStack(alignment: .leading, spacing: 14) {
                if !paired {
                    StrapDrawing(height: 140)
                    Text("Pair your WHOOP").font(.title.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Text("Keep your WHOOP near your iPhone. Put the strap in pairing mode and look for a flashing blue light.")
                        .foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true)
                }
                if active {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text(search?.phase == .waiting ? "Waiting for Bluetooth" : "Searching nearby…")
                        Spacer(minLength: 4)
                        Button { wrist.radio?.stopScanning() } label: {
                            Text("Stop").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.borderless)
                            .accessibilityLabel("Stop searching").accessibilityIdentifier("device.stopScan")
                    }
                } else if paired {
                    Button { wrist.find() } label: {
                        Text(retry ? "Search again" : "Find another WHOOP")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.borderless).disabled(disabled).accessibilityIdentifier("device.scan")
                } else {
                    Button(retry ? "Search again" : "Find my WHOOP") { wrist.find() }
                        .buttonStyle(PrimaryStyle()).disabled(disabled).accessibilityIdentifier("device.scan")
                }
                if let hint = searchHint(search, empty: results.isEmpty) {
                    Text(hint).font(.footnote).foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.vertical, paired ? 4 : 16)
            ForEach(results) { device in
                Button {
                    if let source = hub.source?.token { confirming = Candidate(device: device, source: source) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(device.name).font(.body.weight(.medium))
                            Text(device.family.title + (device.rssi.map { " · \($0) dBm" } ?? ""))
                                .font(.caption).foregroundStyle(Palette.soft)
                        }
                        Spacer()
                        Text("Connect").font(.subheadline.weight(.medium))
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(disabled)
            }
        } header: {
            if paired { Text("Switch WHOOP") }
        }
    }

    private func searchHint(_ search: StrapSearch?, empty: Bool) -> String? {
        let wrist = hub.wrist
        if hub.launch.quiet { return "Bluetooth is off for sample data." }
        if hub.training.isActive { return "Finish your workout before changing WHOOP." }
        if hub.changingSource { return "Switching WHOOP…" }
        if case .unavailable(let reason) = wrist.status { return wrist.paired && wrist.issue == reason ? nil : reason }
        if search == nil { return "Bluetooth isn’t ready. Close this screen and try again." }
        if !wrist.paired, let issue = wrist.issue { return issue }
        if search?.phase == .stopped { return "Search stopped." }
        if search?.phase == .finished && empty {
            let title = wrist.paired ? "No other WHOOP found." : "No WHOOP found."
            return title + " Check the battery and restart pairing mode, then search again."
        }
        if !empty { return "Choose your strap to confirm the connection." }
        if wrist.paired { return "Keep the other strap nearby in pairing mode. Each WHOOP keeps its own history." }
        if hub.preferences.isolated { return "Only new readings go into this library. Earlier history and Apple Health stay separate." }
        if hub.canLinkHistory { return "Choose whether to link the strap to this history after it appears." }
        return search?.active == true ? nil : "Allow Bluetooth when prompted, then choose your strap."
    }

    private var currentDevice: some View {
        let wrist = hub.wrist
        return Section {
            FlexibleRow(spacing: 18) {
                StrapDrawing(height: 98).frame(width: 98)
                VStack(alignment: .leading, spacing: 5) {
                    Text(wrist.name).font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 8) {
                        if wrist.busy && wrist.status != .scanning {
                            SyncIndicator(active: true) { Color.clear.frame(width: 16, height: 16) }
                                .accessibilityHidden(true)
                        }
                        Text(wrist.status == .scanning ? "Disconnected" : wrist.state).font(.subheadline)
                    }.foregroundStyle(Palette.soft)
                    if let date = wrist.syncAt ?? hub.dashboard.data?.measured {
                        Text((wrist.syncAt == nil ? "Last reading " : "Last sync ") + stamp(date))
                            .font(.footnote).foregroundStyle(Palette.soft)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }.padding(.vertical, 12).listRowSeparator(.hidden)
            if let issue = wrist.issue { Text(issue).font(.callout).foregroundStyle(Palette.orange) }
            if let battery = wrist.battery {
                if let session = hub.source, session.supportsBatteryUse {
                    NavigationLink {
                        BatteryUseView(session: session).plainBackButton()
                    } label: {
                        batteryRow(wrist, last: battery)
                    }
                    .accessibilityHint("Review battery use over the past week")
                    .accessibilityIdentifier("device.batteryUse")
                } else {
                    batteryRow(wrist, last: battery)
                }
            }
            if let transfer = hub.manualSync, hub.historyEnabled {
                LabeledContent("Syncing", value: transfer.progress)
                    .accessibilityIdentifier("device.syncProgress")
            }
            if wrist.verified {
                if let signalIssue = wrist.signalIssue {
                    Text(signalIssue).font(.callout).foregroundStyle(Palette.orange)
                    Button(wrist.signalRetryPending ? "Requesting…" : "Request heart rate") {
                        wrist.retrySignal()
                    }.disabled(wrist.signalRetryPending).accessibilityIdentifier("device.retrySignal")
                }
                if hub.historyEnabled && hub.manualSync == nil {
                    if case .syncing = wrist.status {
                        Text("Syncing history")
                    } else {
                        if let reason = wrist.syncIssue {
                            Text(reason).font(.callout).foregroundStyle(Palette.orange)
                                .accessibilityIdentifier("device.syncIssue")
                        }
                        Button(wrist.syncIssue == nil ? "Sync now" : "Try sync again") { hub.syncNow() }
                            .accessibilityIdentifier("device.sync")
                    }
                }
                Button("Refresh battery") { wrist.radio?.refreshBattery() }
            }
            if !hub.launch.quiet {
                if wrist.verified || (hub.preferences.value.autoConnect && !hub.needsConnection) {
                    Button(wrist.verified ? "Disconnect" : "Stop reconnecting") {
                        hub.disconnectWrist()
                    }.disabled(hub.training.isActive || hub.changingSource)
                }
                if !wrist.verified && !wrist.busy {
                    Button(hub.reconnectRequest == nil ? "Reconnect" : "Reconnecting…") { hub.requestReconnect() }
                        .disabled(hub.changingSource || hub.reconnectRequest != nil)
                }
            }
        } footer: {
            if hub.preferences.isolated {
                SettingsHint("This library records live readings only. History sync and Apple Health are off to protect your earlier data.")
            } else if hub.needsConnection {
                SettingsHint("This history is offline. Choose Reconnect to enable this strap again.")
            } else if wrist.connected && !hub.launch.quiet {
                SettingsHint("Disconnecting keeps this WHOOP and its history on your iPhone.")
            }
        }
    }

    private func stamp(_ date: Date) -> String {
        let time = Date.FormatStyle.dateTime.hour().minute().showingTime(in: locale)
        return date.formatted(Calendar.current.isDateInToday(date) ? time : time.month().day())
    }

    private func batteryRow(_ wrist: Wrist, last: Int) -> some View {
        FreshBattery(wrist: wrist) { reading in
            FlexibleRow(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(reading == nil ? "Last battery level" : "Battery").font(.body)
                    if let when = wrist.batteryAt {
                        Text("Checked " + stamp(when)).font(.footnote).foregroundStyle(Palette.soft)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 9) {
                    ChargeLevel(level: last).frame(width: 39, height: 18)
                        .foregroundStyle(reading != nil && last <= 15 ? Palette.orange : Palette.ink)
                    Text("\(last)%").font(.title3.monospacedDigit())
                }.foregroundStyle(reading == nil ? Palette.soft : Palette.ink)
            }.padding(.vertical, 7).accessibilityElement(children: .combine)
        }
    }
}

struct AlarmList: View {
    let reviewOwner: SourceToken?
    @Environment(\.locale) private var locale
    @Environment(Hub.self) private var hub
    @State private var item: WakeSchedule?
    @State private var deleting: WakeSchedule?

    init(reviewOwner: SourceToken? = nil) {
        self.reviewOwner = reviewOwner
    }

    var body: some View {
        let preferences = hub.preferences.value
        SettingsList {
            Section {
                nextAlarm
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if reviewOwner != nil {
                        if canReview, preferences.alarms.contains(where: \.enabled) {
                            Text("Turning off all alarms sends a clear request to your current WHOOP. They’ll stay off after switching.")
                            if preferences.phoneBackup {
                                Text("Turning off an alarm also stops scheduling its iPhone backup.")
                            }
                        }
                        if !canReview {
                            Text("Reconnect your current WHOOP before switching. While disconnected, it may still ring.")
                        } else if hub.wrist.status.verifiedDevice?.family == .whoop5 {
                            Text("NOOP can’t verify that a WHOOP 5 or MG alarm is off. It may still ring.")
                        } else if hub.wake.awaitingClear {
                            Text("Until you see “Wrist alarm cleared”, your WHOOP may still ring.")
                        }
                        Text("Close and select the other WHOOP again to connect.")
                    } else {
                        if hub.wake.awaitingClear {
                            Text("Your WHOOP may still ring until it confirms the alarm is cleared.")
                                .foregroundStyle(Palette.orange)
                        }
                        Text("WHOOP stores one alarm at a time. Keep Bluetooth on so NOOP can set the next one.")
                    }
                }.font(.footnote).foregroundStyle(Palette.soft)
            }
            if reviewOwner != nil {
                ForEach(preferences.alarms) { alarm in
                    Toggle(isOn: enabled(alarm)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(time(alarm.minutes)).monospacedDigit()
                            Text(weekdays(alarm.weekdays)).font(.footnote).foregroundStyle(Palette.soft)
                        }
                    }
                    .disabled(!canReview)
                }
            } else {
                scheduleControls
            }
        }
        .navigationTitle("Wake alarms")
        .sheet(item: $item) { entry in NavigationStack { AlarmEditor(entry: entry, save: save) }.preferredColorScheme(.dark) }
        .confirmationDialog("Delete this alarm?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { entry in
            Button("Delete alarm", role: .destructive) {
                apply { $0.removeAll { $0.id == entry.id } }
            }
        }
    }

    private var nextAlarm: some View {
        let next = hub.wake.next
        let verified = next.map { $0.date == hub.wake.confirmed } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            if let next {
                Text("Next alarm · \(next.date, format: .dateTime.weekday(.wide).month(.abbreviated).day())")
                    .font(.subheadline).foregroundStyle(Palette.soft)
                Text(next.date.formatted(.dateTime.hour().minute().showingTime(in: locale)))
                    .numeric(42, relativeTo: .largeTitle).lineLimit(1).minimumScaleFactor(0.7)
            }
            HStack(spacing: 6) {
                if verified {
                    Image(systemName: "checkmark").font(.footnote).accessibilityHidden(true)
                }
                Text(hub.wake.evidence)
            }
            .font(next == nil ? .title3 : .subheadline)
            .foregroundStyle(verified || next == nil ? Palette.ink : Palette.soft)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var canReview: Bool {
        guard let reviewOwner, let source = hub.source, source.token == reviewOwner,
              let id = source.source.peripheralID, !hub.changingSource, !hub.needsConnection,
              !hub.training.isActive, hub.wrist.verified else { return false }
        return hub.wrist.radio?.activeID == id
    }

    private func enabled(_ alarm: WakeSchedule) -> Binding<Bool> {
        Binding(get: { alarm.enabled }, set: { value in
            if reviewOwner != nil {
                guard canReview, hub.preferences.value.alarms.contains(alarm) else { return }
            }
            var updated = alarm
            updated.enabled = value
            save(updated)
        })
    }

    @ViewBuilder private var scheduleControls: some View {
        let preferences = hub.preferences.value
        Section("Alarms") {
            ForEach(preferences.alarms) { alarm in
                HStack(spacing: 14) {
                    Button {
                        item = alarm
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(time(alarm.minutes)).numeric(24).lineLimit(1).minimumScaleFactor(0.7)
                                    .foregroundStyle(alarm.enabled ? Palette.ink : Palette.soft)
                                Chev()
                            }
                            Text("\(weekdays(alarm.weekdays)) · \(alarm.mode.label)")
                                .font(.footnote).foregroundStyle(Palette.soft)
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("alarm.edit")
                    Toggle("Alarm at \(time(alarm.minutes))", isOn: enabled(alarm)).labelsHidden()
                }.padding(.vertical, 6)
                    .swipeActions { Button("Delete", role: .destructive) { deleting = alarm } }
            }
            Button("Add alarm") { item = WakeSchedule() }
                .disabled(preferences.alarms.count >= 5)
                .accessibilityIdentifier("alarm.add")
        }
        Section {
            Toggle("iPhone notification backup", isOn: Binding(get: { preferences.phoneBackup }, set: { value in
                Task {
                    if value { hub.preferences.value.phoneBackup = await hub.alerts.ask() }
                    else { hub.preferences.value.phoneBackup = false }
                    await hub.schedule()
                }
            }))
            if preferences.phoneBackup {
                LabeledContent("On iPhone", value: hub.alerts.allowed ? "\(hub.alerts.backups) scheduled" : "Permission needed")
            }
            if hub.alerts.permission == .denied { PermissionLink() }
        } footer: {
            Text("Focus, silent mode or notification settings can silence this backup. Set a Clock alarm for important wake-ups.")
                .font(.footnote).foregroundStyle(Palette.soft)
        }
    }

    func time(_ minutes: Int) -> String {
        hub.clock.occurrence(minutes, on: Date())?.formatted(.dateTime.hour().minute().showingTime(in: locale)) ?? "—"
    }
    func weekdays(_ days: Set<Int>) -> String {
        if days.isEmpty || days.count == 7 { return "Every day" }
        if days == Set(2...6) { return "Weekdays" }
        if days == [1, 7] { return "Weekends" }
        let labels = hub.clock.calendar.shortWeekdaySymbols
        return Weekdays.order.filter(days.contains).map { labels[$0 - 1] }.joined(separator: ", ")
    }
    func save(_ alarm: WakeSchedule) {
        guard alarm.valid else { return }
        apply { alarms in
            if let index = alarms.firstIndex(where: { $0.id == alarm.id }) { alarms[index] = alarm }
            else if alarms.count < 5 { alarms.append(alarm) }
        }
    }
    func apply(_ edit: (inout [WakeSchedule]) -> Void) {
        let wasEnabled = hub.preferences.value.alarms.contains { $0.enabled }
        edit(&hub.preferences.value.alarms)
        hub.wake.edited(wasEnabled: wasEnabled)
        Task { await hub.schedule() }
    }
}

private struct AlarmEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var entry: WakeSchedule
    let save: (WakeSchedule) -> Void
    private var everyDay: Bool { entry.weekdays.isEmpty || entry.weekdays.count == 7 }

    var body: some View {
        SettingsList {
            Section {
                ClockField(title: "Wake by", minute: $entry.minutes)
                Toggle("Enabled", isOn: $entry.enabled)
            }
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Repeat").accessibilityAddTraits(.isHeader)
                        Spacer()
                        Button { entry.weekdays.removeAll() } label: {
                            HStack(spacing: 5) {
                                if everyDay { Image(systemName: "checkmark").accessibilityHidden(true) }
                                Text(everyDay ? "Every day" : "Select all")
                            }
                            .font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(everyDay)
                        .accessibilityAddTraits(everyDay ? .isSelected : [])
                        .accessibilityIdentifier("alarm.everyDay")
                    }
                    Weekdays(days: $entry.weekdays)
                }.padding(.bottom, 8)
            }
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Mode").accessibilityAddTraits(.isHeader)
                    ChoiceRow("Mode", options: WakeSchedule.Mode.allCases, selection: $entry.mode) { $0.label }
                    Text(modeDetail).font(.footnote).foregroundStyle(Palette.soft)
                }.padding(.vertical, 10)
            }
        }
        .navigationTitle("Wake alarm").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CloseButton()
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save(entry); dismiss() }.accessibilityIdentifier("alarm.save")
            }.plainChrome()
        }
    }

    private var modeDetail: String {
        switch entry.mode {
        case .exactTime:
            "Request a wrist alarm at the time you chose."
        case .sleepGoal:
            "If recent readings show you met your sleep goal, WHOOP can buzz up to 30 minutes early. The exact alarm stays set."
        case .inTheGreen:
            "WHOOP can buzz up to 30 minutes early if your lower Recovery estimate reaches 67%. This needs a personal baseline and current readings. The exact alarm stays set."
        }
    }
}

struct Weekdays: View {
    static let order = Array(2...7) + [1]
    @Binding var days: Set<Int>
    @ScaledMetric(relativeTo: .footnote) private var diameter: CGFloat = 38
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    // Both wake alarms and Journal store an empty set as daily. Show the
    // effective days and commit a single change, even for a live reminder.
    private var activeDays: Set<Int> { days.isEmpty ? Set(Self.order) : days }

    private func toggle(_ day: Int) {
        var updated = activeDays
        if updated.contains(day) {
            guard updated.count > 1 else { return }
            updated.remove(day)
        } else {
            updated.insert(day)
        }
        days = updated
    }

    var body: some View {
        var calendar = Calendar.current
        calendar.locale = locale
        let side = max(44, diameter + 5)
        return VStack(alignment: .leading, spacing: 8) {
            ViewThatFits(in: .horizontal) {
                if !type.isAccessibilitySize {
                    HStack(spacing: 0) { buttons(calendar, side: side) }
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: side), spacing: 0)], spacing: 4) {
                    buttons(calendar, side: side)
                }
            }
            if days.count == 1 {
                Text("Select another day before removing this one.")
                    .font(.footnote).foregroundStyle(Palette.soft)
            }
        }.accessibilityElement(children: .contain)
    }

    private func buttons(_ calendar: Calendar, side: CGFloat) -> some View {
        ForEach(Self.order, id: \.self) { day in
            let selected = activeDays.contains(day)
            Button { toggle(day) } label: {
                Text(calendar.shortWeekdaySymbols[day - 1]).font(.footnote.weight(.medium))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(selected ? Palette.canvas : Palette.soft)
                    .frame(width: diameter, height: diameter)
                    .background(Circle().fill(selected ? Palette.ink : Palette.canvas))
                    .overlay(Circle().strokeBorder(Palette.divider, lineWidth: 1))
                    .frame(minWidth: side, maxWidth: .infinity, minHeight: side)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(selected && days.count == 1)
            .accessibilityLabel(calendar.weekdaySymbols[day - 1])
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("weekday.\(day)")
        }
    }
}

struct ClockField: View {
    let title: String
    @Binding var minute: Int
    var body: some View {
        DatePicker(title, selection: Binding(get: {
            DayClock().occurrence(minute, on: Date()) ?? Date()
        }, set: { minute = DayClock().minute($0) }), displayedComponents: .hourAndMinute)
    }
}
