import SwiftUI
import NOOPLogic
import NOOPStorage
import NOOPPipeline

struct WelcomeView: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        GeometryReader { space in
            ScrollView {
                welcome
                    .padding(.horizontal, 24).padding(.vertical, 22)
                    .frame(minHeight: space.size.height, alignment: .topLeading)
            }.customScroll().scrollBounceBehavior(.basedOnSize)
        }.interactiveDismissDisabled()
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            Image("NOOPMark").resizable().scaledToFit().frame(width: 86).accessibilityHidden(true)
            StrapDrawing(height: 196)
            VStack(alignment: .leading, spacing: 12) {
                Text("Welcome to NOOP").font(.largeTitle.weight(.medium)).accessibilityAddTraits(.isHeader)
                Text("Pair your WHOOP 4.0, 5.0 or MG and wear it overnight to start tracking sleep and recovery.")
                Text("Your history stays on this iPhone unless you choose to share it.")
                    .foregroundStyle(Palette.soft)
            }.font(.body)
            Spacer(minLength: 0)
            Text("NOOP estimates fitness scores independently. Results may differ from WHOOP and aren’t medical advice.")
                .font(.footnote).foregroundStyle(Palette.soft)
            VStack(spacing: 10) {
                Button("Connect my WHOOP") { finish(device: true) }.buttonStyle(PrimaryStyle())
                    .accessibilityIdentifier("welcome.connect")
                Button { finish(device: false) } label: {
                    Text("Explore first").font(.body.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(.rect)
                }
                .accessibilityIdentifier("welcome.skip")
            }
        }
    }
    func finish(device: Bool) {
        hub.preferences.value.onboardingComplete = true
        hub.preferences.defaults.set(AppChangelog.currentVersion, forKey: hub.preferences.changelogKey)
        if device { hub.panel = .device } else { dismiss() }
    }
}

struct ReleasesView: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        SettingsList {
            ForEach(AppChangelog.releases.filter { !$0.features.isEmpty }) { release in
                Section {
                    if release.version == AppChangelog.currentVersion {
                        HStack(alignment: .center, spacing: 16) {
                            Image("NOOPMark").resizable().scaledToFit().frame(width: 76).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(release.title).font(.title3.weight(.medium))
                                Text("\(release.version)  ·  \(release.date)").font(.footnote).foregroundStyle(Palette.soft)
                            }
                        }
                        .padding(.vertical, 14)
                        .listRowSeparator(.hidden)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(release.title).font(.title2.weight(.medium)).padding(.vertical, 3)
                    }
                    ForEach(release.features) { item in
                        HStack(alignment: .top, spacing: 13) {
                            if release.version == "3.0.0" || release.version == "3.0.1" {
                                artwork(item).frame(width: 25, height: 24)
                                    .foregroundStyle(Palette.ink).accessibilityHidden(true)
                            } else {
                                Image(systemName: item.symbol).font(.title3).frame(width: 28)
                                    .foregroundStyle(color(item.tint)).accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title).font(.body.weight(.medium))
                                Text(item.detail).font(.subheadline).foregroundStyle(Palette.soft)
                            }
                        }.padding(.vertical, 6).accessibilityElement(children: .combine)
                    }
                } header: {
                    if release.version != AppChangelog.currentVersion {
                        Text("NOOP \(release.version) · \(release.date)")
                    }
                }
            }
        }
        .navigationTitle("What’s new")
        .onAppear { hub.preferences.defaults.set(AppChangelog.currentVersion, forKey: hub.preferences.changelogKey) }
    }
    @ViewBuilder private func artwork(_ item: AppChangelog.Feature) -> some View {
        switch item.symbol {
        case "hand.draw":
            ZStack {
                Circle().stroke(Palette.ink.opacity(0.22), lineWidth: 2)
                Circle().trim(from: 0, to: 0.77)
                    .stroke(Palette.ink, style: .init(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }.frame(width: 19, height: 19)
        case "waveform.path": MeasureMark(metric: .stress)
        case "chart.bar.xaxis": MeasureMark(metric: .strain)
        case "sunrise.fill": TabDrawing(tab: .today, selected: false)
        case "figure.run": TabDrawing(tab: .train, selected: false)
        case "moon.stars.fill": TabDrawing(tab: .sleep, selected: false)
        case "chart.xyaxis.line": TabDrawing(tab: .trends, selected: false)
        case "map": SportArtwork(sport: "Running", dimension: 25)
        case "bell.badge.fill": Image(systemName: "bell").font(.body)
        default: Image(systemName: item.symbol).font(.body)
        }
    }

    private func color(_ tint: AppChangelog.Feature.Tint) -> Color {
        switch tint {
        case .accent, .hrv: Palette.ink
        case .heart: Palette.coral
        case .strain: Palette.blue
        case .stress: Palette.orange
        case .sleep, .journal: Palette.sleep
        }
    }
}

struct AboutView: View {
    @State private var checking = false
    @State private var update: String?
    var body: some View {
        SettingsList {
            Section {
                HStack {
                    Image("NOOPMark").resizable().scaledToFit().frame(width: 88).accessibilityLabel("NOOP")
                    Spacer()
                    Text("\(AppChangelog.currentVersion) (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"))")
                        .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.soft)
                }.padding(.vertical, 14).listRowSeparator(.hidden).accessibilityElement(children: .combine)
                NavigationLink("What’s new") { ReleasesView().plainBackButton() }
                Button("Check for updates") { Task { await check() } }.disabled(checking)
                if let update { Text(update).font(.footnote) }
                if let url = URL(string: "https://github.com/eastonplace/noop-ios/releases") {
                    Link("Releases on GitHub", destination: url)
                }
            }
            Section("Made by") {
                Text("Built by Easton Place · Design and direction")
                source("eastonplace/noop-ios")
            }
            Section("Background formulas built on") {
                source("johnmiddleton12/my-whoop")
                source("b-nnett/goose")
                source("NoopApp/noop")
                source("ryanbr/noop")
            }
            Section {
                NavigationLink("How scores work") {
                    List {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("When a day starts").font(.body.weight(.medium))
                            Text("New strain scores count heart rate from local midnight, alongside the day’s steps and calories. Workouts appear on their start date. Sleep, HRV and recovery use the night ending on your wake date. Earlier scores keep their original calculation.")
                                .font(.subheadline).foregroundStyle(Palette.soft)
                        }.padding(.vertical, 5)
                        ForEach([Measure.recovery, .strain, .sleep, .sleepNeed, .hrv, .stress]) { key in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(key.label).font(.body.weight(.medium))
                                Text(key.note).font(.subheadline).foregroundStyle(Palette.soft)
                            }.padding(.vertical, 5)
                        }
                    }.settingsRows().navigationTitle("How scores work").plainBackButton()
                }
                NavigationLink("Diagnostics") { DiagnosticView().plainBackButton() }
            } footer: {
                SettingsHint("Independent software for your WHOOP strap. NOOP uses its own estimates for personal fitness tracking and is not affiliated with WHOOP.")
            }
        }.navigationTitle("About NOOP")
    }

    @ViewBuilder func source(_ repo: String) -> some View {
        if let url = URL(string: "https://github.com/\(repo)") { Link(repo, destination: url) }
    }

    func check() async {
        struct Release: Decodable { let tag_name: String }
        guard !checking, let url = URL(string: "https://api.github.com/repos/eastonplace/noop-ios/releases/latest") else { return }
        checking = true
        update = nil
        defer { checking = false }
        do {
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (content, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let tag = try JSONDecoder().decode(Release.self, from: content).tag_name
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard version.split(separator: ".").count == 3, version.allSatisfy({ $0.isNumber || $0 == "." })
            else { throw URLError(.cannotParseResponse) }
            update = AppChangelog.currentVersion.compare(version, options: .numeric) == .orderedAscending
                ? "NOOP \(version) is available on GitHub." : "No newer release found."
        } catch { update = "Couldn’t verify the latest release. Check the releases page." }
    }
}

private struct DiagnosticView: View {
    @Environment(Hub.self) private var hub
    @State private var pending: Int?
    var body: some View {
        let summary = UserDefaults.standard.dictionary(forKey: Diagnostics.recordKey) as? [String: Double]
        SettingsList {
            Section("This iPhone") {
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                LabeledContent("WHOOP", value: hub.wrist.state)
                LabeledContent("Background refresh", value: UIApplication.shared.backgroundRefreshStatus == .available ? "Available" : "Restricted")
                LabeledContent("Pending analysis", value: pending.map(String.init) ?? "—")
                LabeledContent("Data protection", value: UIApplication.shared.isProtectedDataAvailable ? "Unlocked" : "Locked")
            }
            Section {
                if let summary, let date = summary["to"] {
                    LabeledContent("Through") { Text(Date(timeIntervalSince1970: date), style: .date) }
                    if let cpu = summary["cpu"] { LabeledContent("CPU time", value: "\(cpu.formatted()) s") }
                    if let peak = summary["memory"] { LabeledContent("Peak memory", value: "\(peak.formatted()) MB") }
                    if let seconds = summary["background"] { LabeledContent("Background", value: "\(seconds.formatted()) s") }
                } else { Text("Waiting for the first iOS performance report.").foregroundStyle(Palette.soft) }
            } header: { Text("MetricKit") } footer: {
                SettingsHint("Only the latest aggregate is stored on this iPhone. NOOP doesn’t send a performance report anywhere.")
            }
        }.navigationTitle("Diagnostics").task {
            if let source = hub.source {
                pending = try? await source.store.pendingReceipts(source: source.id, limit: 2048).count
            }
        }
    }
}
