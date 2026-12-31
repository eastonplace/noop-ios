#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPBluetooth

enum Ink {
    static let canvas = Color.black
    static let track = Color(white: 0.13)
    static let soft = Color(red: 177/255, green: 181/255, blue: 187/255)
    static let pulse = Color(red: 1, green: 35/255, blue: 66/255)
}

extension View {
    func toolsPage(_ title: String) -> some View {
        scrollContentBackground(.hidden).background(Ink.canvas.ignoresSafeArea())
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Ink.canvas, for: .navigationBar)
            .environment(\.defaultMinListRowHeight, 51)
            .tint(Color.white).preferredColorScheme(.dark)
    }

    func toolsNote() -> some View {
        font(.footnote).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
    }
}

struct DiagnosticMessage: View {
    let title, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(Ink.soft).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ToolActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .padding(.vertical, 13).padding(.horizontal, 18)
            .frame(maxWidth: .infinity, minHeight: 48)
            .foregroundStyle(enabled ? Ink.canvas : Ink.soft)
            .background(enabled ? Color.white : Ink.track, in: Capsule())
            .opacity(configuration.isPressed ? 0.72 : 1)
    }
}

@MainActor public struct DeviceToolsView: View {
    @Bindable private var tools: DeviceTools

    private let historyEnabled: Bool

    public init(tools: DeviceTools, historyEnabled: Bool = true) {
        self.tools = tools
        self.historyEnabled = historyEnabled
    }

    public var body: some View {
        List {
            Section {
                LabeledContent(tools.family?.title ?? "WHOOP") {
                    Text(tools.status.rawValue).foregroundStyle(tools.verified ? Color.white : Ink.soft)
                }
                if let level = tools.battery { LabeledContent("Battery", value: "\(level)%") }
                if tools.verified && tools.paused {
                    LabeledContent("Live heart rate", value: "Using history")
                } else if tools.verified {
                    TimelineView(.periodic(from: .now, by: 5)) { context in
                        VStack(spacing: 10) {
                            LabeledContent("Heart rate", value: reading(tools.lastPulse, at: context.date))
                            LabeledContent("Beat intervals", value: reading(tools.lastBeat, at: context.date))
                        }
                    }
                }
                if let date = tools.lastSync {
                    LabeledContent("Last sync") { Text(date, style: .relative) }
                }
            } footer: {
                if tools.verified {
                    Text("These signals come from this connection. Some straps send heart rate without beat intervals.").toolsNote()
                }
            }.listRowBackground(Ink.canvas)

            Section {
                NavigationLink("HRV spot check") { HRVCheckView(tools: tools).plainBackButton() }
                    .accessibilityIdentifier("device.spot")
                NavigationLink("Signal coverage") { SignalCoverageView(tools: tools).plainBackButton() }
                    .accessibilityIdentifier("device.coverage")
                NavigationLink("Bluetooth activity") { RadioActivity(tools: tools).plainBackButton() }
                    .accessibilityIdentifier("device.radio")
                NavigationLink("Connection log") { LogView(tools: tools).plainBackButton() }
                    .accessibilityIdentifier("device.log")
            }.listRowBackground(Ink.canvas)

            if historyEnabled {
                if tools.family != .whoop4 {
                    Section {
                        Toggle("Always Live", isOn: $tools.policy.alwaysLive)
                            .accessibilityIdentifier("device.alwaysLive")
                    } header: {
                        Text("Heart rate · WHOOP 5.0 / MG").font(.subheadline.weight(.medium)).textCase(nil)
                    } footer: {
                        Text(tools.alwaysLive
                             ? "Request live heart rate whenever connected. This may use more battery."
                             : "Automatic. NOOP can pause live readings when history sync is reliable. Open Heart rate or start a workout to go live.")
                            .toolsNote()
                    }.listRowBackground(Ink.canvas)
                }
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Usual interval")
                        ChoiceRow("Usual interval", options: [15, 30, 60], selection: $tools.policy.minutes) { "\($0) min" }
                    }
                    Toggle(isOn: $tools.policy.powerSaving) {
                        Text("Power saving")
                        Text(tools.policy.hourly
                             ? "Sets a 60 min interval at any battery level, even while charging."
                             : "On low battery, NOOP waits at least 45 min between background syncs unless WHOOP is charging.")
                            .toolsNote()
                    }.accessibilityIdentifier("device.saver")
                    if tools.policy.powerSaving {
                        Toggle("Hourly at any charge", isOn: $tools.policy.hourly)
                        if !tools.policy.hourly {
                            NOOPChoice("Low battery", selection: $tools.policy.threshold,
                                       options: Array(stride(from: 10, through: 35, by: 5))) {
                                "\($0)%"
                            }
                        }
                    }
                    LabeledContent("Configured interval") {
                        Text("\(tools.backgroundMinutes) min").font(.body.weight(.medium)).monospacedDigit().foregroundStyle(Color.white)
                    }
                } header: {
                    Text("Background sync").font(.subheadline.weight(.medium)).textCase(nil)
                } footer: {
                    Text("Applies to all straps. iOS can delay sync. Manual sync, live heart rate and alarms stay available.").toolsNote()
                }.listRowBackground(Ink.canvas)
            }
        }
        .listStyle(.plain)
        .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.66)))
        .toolsPage("Power & diagnostics")
    }

    private func reading(_ date: Date?, at now: Date) -> String {
        guard let date, tools.verified else { return "Waiting" }
        return (-1...10).contains(now.timeIntervalSince(date)) ? "Recent" : "No recent signal"
    }
}

private struct LogView: View {
    let tools: DeviceTools
    @State private var clearing = false
    @Environment(\.locale) private var locale

    private var timestamp: Date.FormatStyle {
        let clock = Date.FormatStyle.dateTime.hour().minute().showingTime(in: locale)
        guard let start = tools.log.rows.first?.at, let end = tools.log.rows.last?.at,
              !Calendar.current.isDate(start, inSameDayAs: end) else { return clock }
        return clock.month(.abbreviated).day()
    }

    var body: some View {
        List {
            Section {
                if tools.log.rows.isEmpty {
                    DiagnosticMessage(title: "No connection events yet",
                                      detail: "Connection and sync events for this WHOOP will appear here.")
                        .listRowSeparator(.hidden)
                } else {
                    let format = timestamp
                    ForEach(tools.log.rows.reversed()) { entry in
                        LabeledContent(entry.label.rawValue) {
                            Text(entry.at, format: format).monospacedDigit()
                        }
                    }
                }
            } footer: {
                Text("NOOP keeps up to 64 events in memory for this WHOOP. The log excludes readings and Bluetooth identifiers.").toolsNote()
            }.listRowBackground(Ink.canvas)
            if !tools.log.rows.isEmpty {
                Section {
                    NavigationLink("Review report") {
                        ReportView(report: tools.log.report(family: tools.family, policy: tools.policy)).plainBackButton()
                    }
                    Button("Clear connection log", role: .destructive) { clearing = true }
                }.listRowBackground(Ink.canvas)
            }
        }
        .listStyle(.plain).toolsPage("Connection log")
        .confirmationDialog("Clear the local connection log?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Clear log", role: .destructive) { tools.clearLog() }
        }
    }
}

private struct ReportView: View {
    let report: String
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Only this text is shared. Times start at the first included event. Alarms and taps are omitted.").toolsNote()
                Text(report).font(.subheadline.monospacedDigit()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 16)
                    .overlay(alignment: .bottom) { Divider() }
                ShareLink(item: report) { Label("Share report", systemImage: "square.and.arrow.up") }
                    .buttonStyle(ToolActionStyle())
            }.padding(20)
        }.toolsPage("Connection report")
    }
}
#endif
