#if os(iOS)
import SwiftUI
import NOOPLogic

@MainActor public struct HRVCheckView: View {
    private let tools: DeviceTools
    @Environment(\.scenePhase) private var phase
    @State private var removing: CheckResult?
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.locale) private var locale

    public init(tools: DeviceTools) { self.tools = tools }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let result = tools.result {
                    measurement(result)
                } else if tools.running {
                    timer
                } else {
                    DiagnosticMessage(title: tools.verified ? "Check at rest" : "Connect your WHOOP",
                                      detail: tools.verified
                                      ? "Sit comfortably and breathe normally. Keep this screen open for one minute."
                                      : "A live check needs beat intervals from your strap. Some straps send heart rate alone.")
                    action("Start 60-second check") { tools.begin() }
                        .disabled(!tools.verified || phase != .active)
                        .accessibilityIdentifier("device.check.start")
                }
                if let message = tools.problem {
                    Text(message).font(.subheadline).foregroundStyle(.orange)
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("About this check").font(.subheadline.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Text("RMSSD describes how much the time between beats varies. Compare checks with similar posture and breathing.").toolsNote()
                    Text("A spot check leaves Recovery and overnight HRV unchanged.").toolsNote()
                }
                if !tools.running { previous }
            }.padding(20)
        }
        .toolsPage("HRV spot check")
        .task(id: tools.bound) { await tools.history(.load) }
        .task(id: tools.running) {
            while tools.running, !Task.isCancelled {
                tools.tick()
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
        .onChange(of: phase) { _, value in
            if value != .active, tools.running { tools.cancel("Interrupted. Keep this screen open during a check.") }
        }
        .onDisappear { tools.cancel() }
        .alert("Delete saved check?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { check in
            Button("Delete", role: .destructive) { Task { await tools.history(.delete(check)) } }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var timer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Time remaining").toolsNote()
            Text("\(tools.remaining)s").font(.largeTitle).monospacedDigit()
                .accessibilityLabel("\(tools.remaining) seconds remaining")
            ProgressView(value: Double(SpotCheck.seconds - tools.remaining), total: Double(SpotCheck.seconds))
                .tint(.white).accessibilityHidden(true)
            // The live buffer includes gap markers. Only a completed check
            // supplies a count of accepted intervals.
            Text(tools.count > 0 ? "Beat intervals detected" : "Waiting for beat intervals")
                .font(.subheadline.weight(.medium))
            Text("Keep still and breathe normally. Stay on this screen.").toolsNote()
            Button("Cancel check", role: .destructive) { tools.cancel() }
                .frame(minHeight: 44)
        }
    }

    private func measurement(_ result: CheckResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Beat variability · RMSSD").toolsNote()
            Text("\(result.rmssd.formatted(.number.precision(.fractionLength(1)))) ms")
                .font(.largeTitle).monospacedDigit()
            LabeledContent("Beat intervals", value: result.intervals.formatted())
            LabeledContent("Average heart rate", value: result.meanRate.formatted(.number.precision(.fractionLength(0))) + " bpm")
            if tools.savedCurrent {
                Text("Saved").font(.subheadline.weight(.medium))
            } else {
                action("Save on iPhone") { Task { await tools.history(.save) } }
            }
            Button("New check") { tools.cancel() }.frame(minHeight: 44).disabled(tools.busy)
        }
    }

    @ViewBuilder private var previous: some View {
        if !tools.saved.isEmpty {
            let stamp = Date.FormatStyle.dateTime.month().day().year().hour().minute().showingTime(in: locale)
            Divider()
            Text("Saved checks").font(.subheadline.weight(.medium)).accessibilityAddTraits(.isHeader)
            VStack(spacing: 12) {
                ForEach(tools.saved) { row in
                    HStack(spacing: 6) {
                        let layout = type.isAccessibilitySize
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout(spacing: 8))
                        layout {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(row.date, format: stamp)
                                    .font(.subheadline)
                                Text("\(row.intervals) intervals").font(.caption).foregroundStyle(Ink.soft)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text("\(row.rmssd.formatted(.number.precision(.fractionLength(1)))) ms")
                                .font(.body.weight(.medium)).monospacedDigit()
                        }.accessibilityElement(children: .combine)
                        NOOPMenu("Check options") {
                            NOOPOption("Delete check", role: .destructive) { removing = row }
                        } label: { Image(systemName: "ellipsis").frame(width: 44, height: 44) }
                            .accessibilityLabel("Check options")
                            .accessibilityValue(Text(row.date, format: stamp))
                    }
                }
                if tools.more {
                    Button("Show older checks") { Task { await tools.history(.older) } }.frame(minHeight: 44)
                }
            }.disabled(tools.busy)
        }
    }

    private func action(_ label: String, run: @escaping () -> Void) -> some View {
        Button(label, action: run).buttonStyle(ToolActionStyle()).disabled(tools.busy)
    }
}
#endif
