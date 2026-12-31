#if os(iOS)
import SwiftUI
import NOOPBluetooth
import NOOPLogic

/// Capture counters on demand. Opening or refreshing this page sends nothing to WHOOP.
struct RadioActivity: View {
    let tools: DeviceTools
    @State private var reading: StrapWorkload?
    @State private var clearing = false

    var body: some View {
        List {
            if let s = reading {
                Section {
                    LabeledContent("Time measured", value: duration(s.elapsedSeconds))
                    time("Connected", seconds: s.connectedSeconds, total: s.elapsedSeconds, color: .white)
                    time("Live heart rate", seconds: s.streamingSeconds, total: s.elapsedSeconds, color: Ink.pulse)
                    time("Syncing history", seconds: s.syncingSeconds, total: s.elapsedSeconds, color: Ink.soft)
                    LabeledContent("Connection attempts", value: s.connectionAttempts.formatted())
                    LabeledContent("Verified links", value: s.verifiedLinks.formatted())
                    if s.linkFailures > 0 { LabeledContent("Link failures", value: s.linkFailures.formatted()) }
                } header: {
                    Text("Connection").font(.subheadline.weight(.medium)).textCase(nil)
                } footer: {
                    Text("Live time counts readings up to three seconds apart. Streaming and sync can overlap. Refresh reads totals on this iPhone.").toolsNote()
                }.listRowBackground(Ink.canvas)

                Section {
                    // A sync that began before a reset can finish after it.
                    LabeledContent("Syncs started", value: s.syncStarts.formatted())
                    LabeledContent("Completed syncs", value: s.syncCompletions.formatted())
                    if s.syncFailures > 0 { LabeledContent("Interrupted", value: s.syncFailures.formatted()) }
                    LabeledContent("Blocks acknowledged", value: s.acknowledgedBlocks.formatted())
                    LabeledContent("History samples", value: s.historicalSamples.formatted())
                    LabeledContent("Live samples", value: s.liveSamples.formatted())
                } header: { Text("History and live data").font(.subheadline.weight(.medium)).textCase(nil) }.listRowBackground(Ink.canvas)

                Section {
                    LabeledContent("Command attempts", value: s.writes.formatted())
                    LabeledContent("Live stream requests", value: s.realtimeRequests.formatted())
                    LabeledContent("Sync prompts", value: s.syncPrompts.formatted())
                    LabeledContent("Standard HR updates", value: s.standardValues.formatted())
                    LabeledContent("Standard battery reads", value: s.batteryReads.formatted())
                    LabeledContent("Outgoing", value: bytes(s.writtenBytes))
                    LabeledContent("Incoming", value: bytes(s.receivedBytes))
                    LabeledContent("Values received", value: s.receivedValues.formatted())
                } header: {
                    Text("Bluetooth traffic").font(.subheadline.weight(.medium)).textCase(nil)
                } footer: {
                    Text("These counts measure Bluetooth traffic. Battery use varies with your strap, signal and workouts.").toolsNote()
                }.listRowBackground(Ink.canvas)

                Section {
                    Button("Reset counts", role: .destructive) { clearing = true }
                } footer: {
                    Text("Restarting the app, switching WHOOP or disconnecting manually clears these in-memory counts.").toolsNote()
                }.listRowBackground(Ink.canvas)
            } else {
                DiagnosticMessage(title: "Connect your WHOOP",
                                  detail: "Once connected, you can check connection time, syncs and Bluetooth traffic on this iPhone.")
                    .listRowBackground(Ink.canvas)
                    .listRowSeparator(.hidden)
            }
        }
        .monospacedDigit().listStyle(.plain).toolsPage("Bluetooth activity")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { reading = tools.workload() } label: { PlainBarIcon("arrow.clockwise", label: "Refresh") }
                    .buttonStyle(.plain).accessibilityIdentifier("device.radio.refresh")
            }.plainChrome()
        }
        .onChange(of: tools.bound, initial: true) { _, _ in
            clearing = false
            reading = tools.workload()
        }
        .confirmationDialog("Reset Bluetooth counts?", isPresented: $clearing, titleVisibility: .visible) {
            Button("Reset counts", role: .destructive) { reading = tools.workload(reset: true) }
        } message: {
            Text("History and sync settings stay unchanged.")
        }
    }

    private func time(_ title: String, seconds: Int, total: Int, color: Color) -> some View {
        VStack(spacing: 8) {
            LabeledContent(title, value: duration(seconds))
            if total > 0 {
                ProgressView(value: Double(seconds), total: Double(total)).tint(color).accessibilityHidden(true)
            }
        }.padding(.vertical, 5)
    }

    private func duration(_ seconds: Int) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }

    private func bytes(_ count: Int) -> String {
        Int64(count).formatted(.byteCount(style: .file))
    }
}
#endif
