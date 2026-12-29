import SwiftUI
import NOOPLogic
import NOOPPipeline
import NOOPStorage

struct StrapTapPicker: View {
    @Environment(Hub.self) private var hub
    let device: UUID
    @State private var selected = StrapTapAction.off
    private struct Confirmation {
        let source: SourceToken
        let action: StrapTapAction
    }
    @State private var confirmation: Confirmation?

    private var setting: StrapTapSetting { StrapTapSetting(hub.preferences, device: device) }

    var body: some View {
        let token = hub.source?.token
        Section {
            NOOPChoice("Double tap", selection: Binding(get: { selected }, set: { value in
                guard let token, token == hub.source?.token else { return }
                switch value {
                case .moment, .buzz: confirmation = Confirmation(source: token, action: value)
                case .off, .breathe, .sync: choose(value, for: token)
                }
            }), options: [StrapTapAction.off, .buzz, .sync, .breathe, .moment].filter {
                $0.available(in: hub.preferences.value.features) && ($0 != .sync || hub.historyEnabled)
            }) { action in
                switch action {
                case .off: "Off"
                case .buzz: "Buzz back"
                case .sync: "Sync WHOOP"
                case .breathe: "Open Breathe"
                case .moment: "Mark a moment"
                }
            }
            .tint(.white)
            .accessibilityIdentifier("device.doubleTap")
            .disabled(!hub.ready || hub.changingSource || hub.needsConnection || hub.launch.quiet)
        } header: {
            Text("Strap shortcut")
        } footer: {
            SettingsHint("Double-tap while wearing your WHOOP with Today open on your unlocked iPhone. Needs live heart rate. Pauses during workouts, sync and alarms.")
        }
        .onChange(of: token, initial: true) { _, _ in
            confirmation = nil
            let choice = setting.choice?.action ?? .off
            selected = !choice.available(in: hub.preferences.value.features) || (choice == .sync && !hub.historyEnabled) ? .off : choice
        }
        .confirmationDialog(confirmation?.action == .buzz ? "Buzz this WHOOP after each double tap?" :
                                "Save a Journal timestamp with each double tap?",
                            isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }),
                            titleVisibility: .visible, presenting: confirmation) { confirmed in
            Button(confirmed.action == .buzz ? "Enable buzz back" : "Enable Journal moments") {
                choose(confirmed.action, for: confirmed.source)
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirmed in
            if confirmed.action == .buzz {
                Text("Each accepted double tap requests a vibration on this strap. Turn the shortcut off here at any time.")
            } else {
                Text("Each accepted double tap adds its time to the next wake day’s Journal note. Existing text stays in place.")
            }
        }
    }

    private func choose(_ action: StrapTapAction, for token: SourceToken) {
        guard hub.source?.token == token, hub.source?.source.peripheralID == device,
              hub.ready, !hub.needsConnection,
              !hub.changingSource, !hub.launch.quiet else { return }
        setting.select(action)
        selected = setting.choice?.action ?? .off
    }
}
