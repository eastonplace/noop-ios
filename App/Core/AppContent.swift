import SwiftUI
import NOOPTraining
import NOOPInsights
import NOOPLogic
import NOOPStorage
import NOOPPipeline
import NOOPBreathe
import NOOPJournal
import NOOPCoach

/// Each tab owns a separate host. Apply the same clock and switch contrast
/// as the main shell without rebuilding navigation or changing scoring dates.
struct DisplayPreferences: ViewModifier {
    @Environment(Hub.self) private var hub
    @Environment(\.locale) private var locale
    func body(content: Content) -> some View {
        content.environment(\.locale, hub.preferences.clockDisplay.locale(locale))
            .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.60)))
    }
}

struct AppContent: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        #if targetEnvironment(simulator)
        if hub.launch.demo, let route = hub.launch.route, route.hasPrefix("widgets-"),
           let page = Int(route.dropFirst(8)) {
            WidgetGallery(initialPage: page)
        } else { mainContent }
        #else
        mainContent
        #endif
    }

    @ViewBuilder private var mainContent: some View {
        @Bindable var hub = hub
        Group {
            if let problem = hub.startupFailure {
                StartupProblem(problem: problem)
            } else if let source = hub.source {
                Shell()
                    .id(source.id + "." + String(source.token.generation))
                    .sheet(item: $hub.panel, onDismiss: dismissed) { panel in
                        NavigationStack { sheet(panel, source: source) }
                            .safeAreaInset(edge: .bottom, spacing: 0) {
                                if panel == .journal, hub.waitingForJournal {
                                    HStack {
                                        Text("Your link will open when you close Journal.").font(.footnote)
                                        Spacer()
                                        Button("Cancel") { hub.cancelJournalLink() }
                                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                                    }.padding(.horizontal).background(Palette.canvas)
                                }
                            }
                            .tint(Palette.ink)
                            .preferredColorScheme(.dark)
                            .presentationDragIndicator(panel == .welcome ? .hidden : .visible)
                            .presentationBackground(Palette.canvas)
                    }
                    .trainingSession(model: hub.training)
                    .environment(\.runStreetMaps, hub.preferences.value.features.runMaps)
                    .disabled(!hub.ready)
                    .onChange(of: hub.canOpenEditorLink) { _, canOpen in
                        if canOpen { hub.resolveEditorLink() }
                    }
                    .onChange(of: hub.needsLiveHeart, initial: true) { _, _ in hub.wrist.radio?.refreshHeartDemand() }
                    .onChange(of: hub.panel) { _, next in if next != nil { hub.alerts.interacted() } }
                    .onChange(of: hub.preferences.value.live) { old, new in
                        if (!old.heart && new.heart) || (!old.lift && new.lift) || (!old.workout && new.workout) {
                            hub.live.restart(enabling: new, from: old)
                        }
                        hub.refreshSurfaces()
                    }
                    .onChange(of: hub.preferences.value.features, initial: true) { _, features in
                        if !features.includes(hub.trend) { hub.trend = .recovery }
                        if !hub.launch.quiet {
                            UIApplication.shared.shortcutItems = IconAction.allCases
                                .filter { hub.preferences.value.allows($0.route) }.map(\.item)
                        }
                    }
                    .onChange(of: hub.preferences.value.showCoach) { _, _ in hub.refreshSurfaces() }
                    .onChange(of: hub.automaticHeartRate) { _, _ in hub.updateLive() }
                    .onChange(of: hub.live.systemEnabled) { _, _ in hub.refreshSurfaces() }
                    .onChange(of: hub.preferences.clockDisplay) { _, _ in hub.refreshSurfaces() }
                    .onChange(of: hub.preferences.value.units) { _, _ in hub.applyProfile(); hub.refreshSurfaces() }
                    .onChange(of: hub.preferences.value.tiles) { _, _ in Task { await hub.reload() } }
            } else {
                ReadProgress("Opening NOOP", showsTitle: false, size: 26)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .alert("NOOP", isPresented: Binding(get: { hub.notice != nil }, set: { if !$0 { hub.notice = nil } })) {
            Button("OK") { hub.notice = nil }
        } message: { Text(hub.notice ?? "") }
    }

    private func dismissed() {
        hub.dismissedPanel()
        hub.applyProfile()
        Task {
            await hub.alerts.refreshPermission()
            await hub.schedule()
        }
    }

    @ViewBuilder private func sheet(_ panel: Panel, source: SourceSession) -> some View {
        switch panel {
        case .welcome: WelcomeView()
        case .settings: SettingsView()
        case .profile: ProfileView().toolbar { CloseButton() }
        case .calendar: DateSelector().presentationDetents([.height(510), .large])
        case .device: DeviceView().toolbar { CloseButton() }
        case .history: ReleasesView().toolbar { CloseButton() }
        case .alarms: AlarmList().toolbar { CloseButton() }
        case .alerts: NotificationsView().toolbar { CloseButton() }
        case .widgets: LiveSettings(focusWidgets: true).toolbar { CloseButton() }
        case .personalize: CustomizeView().toolbar { CloseButton() }
        case .coach:
            CoachView(session: source, date: hub.dashboard.day, training: hub.training, clock: hub.clock,
                      initialQuestion: { CoachShortcutDraft.consume(in: source) },
                      onPrivacyChange: { hub.live.invalidateCoach(); hub.refreshSurfaces() },
                      routeAvailable: { hub.preferences.value.allows($0) }) { route in
                hub.panel = nil
                hub.open(route)
            }
        case .journal:
            JournalView(session: source, date: hub.dashboard.day, clock: hub.clock, units: hub.units,
                        features: hub.preferences.value.features, compare: journalHealthComparison(hub.health, session: source), onEditing: { editing in
                if hub.source?.token == source.token, hub.panel == .journal { hub.journalEditing = editing }
            }) { _ in
                Task { await hub.reload(); await hub.schedule() }
            }.id(hub.journalRevision)
        case .breathe:
            BreatheView(session: source, pulse: { hub.wrist.heart.last }, wristCue: {
                guard hub.wrist.verified && !hub.training.isActive else { return }
                hub.wrist.radio?.buzz()
            })
        case .measure(.trainingLoad) where hub.tab == .today:
            if !hub.changingSource, hub.dashboard.error == nil,
               let series = hub.dashboard.page?.trainingLoad(for: source, through: hub.dashboard.day, clock: hub.clock) {
                TrainingLoadDetail(series: series, units: hub.units)
                    .toolbar {
                        CloseButton()
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("Trends") { hub.open(.trends(.trainingLoad)) }
                                .accessibilityLabel("Explore training load in Trends")
                        }.plainChrome()
                    }
            } else {
                MetricDetails(metric: .trainingLoad).toolbar { CloseButton() }
            }
        case .measure(let metric): MetricDetails(metric: metric).toolbar { CloseButton() }
        case .reviewActivity: ReviewActivity().toolbar { CloseButton() }
        case .share: ShareReport().toolbar { CloseButton() }
        }
    }
}

/// Keep a tab's scroll and navigation state without constructing a hidden
/// system tab bar. Each stack is mounted on its first visit. A source change
/// discards the whole set, including selections and modal state.
private struct Shell: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        @Bindable var hub = hub
        let selection = hub.tab
        let covered = hub.panel != nil || hub.training.isPresented
        VStack(spacing: 0) {
            TabPages(hub: hub, selection: selection, covered: covered)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            TabRow(selected: $hub.tab)
        }
        .accessibilityHidden(covered)
        .allowsHitTesting(!covered)
        .background(Palette.canvas.ignoresSafeArea())
        .background { HourlyStressReader() }
        .tint(Palette.ink)
        .onChange(of: selection) { _, _ in hub.alerts.interacted() }
    }
}

/// A legacy day has no hourly payload. Only read that day's indexed samples
/// if the person is viewing Stress. A live batch can arrive without a new score.
private struct HourlyStressReader: View {
    @Environment(Hub.self) private var hub
    @State private var completed: Request?
    private struct Request: Equatable {
        let token: SourceToken
        let store: ObjectIdentifier
        let revision: Int
        let lastBatch: Date?
    }

    var body: some View {
        let day = hub.dashboard
        if day.needsHourlyStress, hub.ready, hub.foreground, !hub.changingSource, !hub.training.isPresented,
           let session = hub.source, hub.panel == .measure(.stress) ||
            (hub.panel == nil && hub.tab == .trends && hub.trend == .stress) ||
            ((hub.panel == nil || hub.panel == .personalize) && hub.tab == .today && hub.preferences.value.tiles.contains(.stress)) {
            let request = Request(token: session.token, store: ObjectIdentifier(session.store),
                                  revision: day.revision, lastBatch: day.current ? hub.lastRefresh : nil)
            Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                .task(id: request) {
                    guard !Task.isCancelled, completed != request || day.legacyStress == nil,
                          hub.source?.token == request.token,
                          hub.source?.store === session.store, day.revision == request.revision else { return }
                    await day.readHourlyStress(from: session, options: hub.options)
                    if !Task.isCancelled, day.legacyStress != nil, day.revision == request.revision {
                        completed = request
                    }
                }
        }
    }
}

/// A hidden NavigationStack can leave scroll views in the accessibility tree
/// when hidden with SwiftUI opacity alone. Hide each host as a unit so the
/// active page is the only possible touch, keyboard or VoiceOver destination.
private struct TabPages: UIViewControllerRepresentable {
    let hub: Hub
    let selection: SectionTab
    let covered: Bool
    func makeUIViewController(context: Context) -> Pages { Pages() }
    func updateUIViewController(_ pages: Pages, context: Context) {
        pages.show(selection, hub: hub)
        pages.cover(covered)
    }

    final class Pages: UIViewController {
        private var hosts: [SectionTab: UIViewController] = [:]
        private var selected: SectionTab?
        private weak var owner: Hub?

        override func loadView() {
            view = UIView()
            view.backgroundColor = .black
            view.clipsToBounds = true
        }

        func show(_ tab: SectionTab, hub: Hub) {
            owner = hub
            guard selected != tab else { return }
            if let selected, let old = hosts[selected] {
                old.view.endEditing(true)
                old.view.accessibilityElementsHidden = true
                old.view.isHidden = true
            }
            selected = tab
            #if targetEnvironment(simulator)
            if hub.launch.demo && CommandLine.arguments.contains("--evict-tabs") { evictHiddenTabs() }
            #endif
            if let child = hosts[tab] {
                child.view.isHidden = false
                child.view.accessibilityElementsHidden = false
                return
            }
            let host = UIHostingController(rootView: TabContent(tab: tab).environment(hub).tint(Palette.ink))
            addChild(host)
            host.view.backgroundColor = .black
            host.view.frame = view.bounds
            host.view.autoresizingMask = [.flexibleHeight, .flexibleWidth]
            view.addSubview(host.view)
            host.didMove(toParent: self)
            hosts[tab] = host
        }

        func cover(_ covered: Bool) {
            guard let selected, let host = hosts[selected] else { return }
            if host.view.accessibilityElementsHidden != covered {
                host.view.accessibilityElementsHidden = covered
            }
            if view.accessibilityElementsHidden != covered { view.accessibilityElementsHidden = covered }
        }

        override func didReceiveMemoryWarning() {
            super.didReceiveMemoryWarning()
            evictHiddenTabs()
        }

        private func evictHiddenTabs() {
            for tab in SectionTab.allCases where tab != selected {
                guard owner?.protectsDraft(in: tab) != true,
                      let page = hosts.removeValue(forKey: tab) else { continue }
                page.willMove(toParent: nil)
                page.view.removeFromSuperview()
                page.removeFromParent()
            }
        }
    }
}

private struct TabContent: View {
    @Environment(Hub.self) private var hub
    let tab: SectionTab
    private var covered: Bool { hub.panel != nil || hub.training.isPresented }
    var body: some View {
        page.id(hub.rootVersions[tab, default: 0]).modifier(DisplayPreferences())
    }
    @ViewBuilder private var page: some View {
        switch tab {
        case .today: NavigationStack { TodayView().accessibilityHidden(covered) }
        case .sleep: NavigationStack { SleepView().accessibilityHidden(covered) }
        case .trends: NavigationStack { TrendsView().accessibilityHidden(covered) }
        case .train:
            @Bindable var hub = hub
            TrainView(model: hub.training, date: hub.dashboard.day, onDateChange: { hub.select($0) },
                      showPlans: hub.preferences.value.features.trainingPlans,
                      onCoach: hub.optionalAction(.coach),
                      onBreathe: hub.optionalAction(.breathe),
                      onRefresh: {
                          guard hub.tab == .train, hub.panel == nil, !hub.training.isPresented else { return }
                          await hub.refresh()
                      },
                      openDay: $hub.requestedTrainingDay) { day in
                TrainingLoadLink(day: day)
            }.accessibilityHidden(covered)
        }
    }
}

/// The opaque bar stays outside scroll content so it cannot cover a primary action.
private struct TabRow: View {
    @Binding var selected: SectionTab
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        HStack(spacing: 0) {
            ForEach(SectionTab.allCases, id: \.self) { tab in
                let active = selected == tab
                Button { selected = tab } label: {
                    ZStack {
                        face(tab, active: false).opacity(active ? 0 : 1)
                        face(tab, active: true).opacity(active ? 1 : 0)
                    }
                    .padding(.top, 3)
                    .frame(maxWidth: .infinity, minHeight: type.isAccessibilitySize ? 54 : 48)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tab.name)
                .accessibilityAddTraits(active ? .isSelected : [])
                .accessibilityHint("Tab")
            }
        }
        .padding(.horizontal, 5)
        .background(Color(white: 0.035).ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Hairline() }
        .accessibilityElement(children: .contain)
    }

    // The two fixed faces keep the same baseline when selection changes.
    private func face(_ tab: SectionTab, active: Bool) -> some View {
        VStack(spacing: 2) {
            TabDrawing(tab: tab, selected: active).frame(width: 22, height: 22)
            Text(tab.name).font(.caption2.weight(active ? .medium : .regular))
                .lineLimit(1).minimumScaleFactor(0.7).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        .foregroundStyle(active ? Color.white : Color(white: 0.64))
        .accessibilityHidden(true)
    }
}
