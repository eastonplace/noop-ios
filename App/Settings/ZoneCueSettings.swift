import NOOPLogic
import SwiftUI

struct ZoneCueLink: View {
    @Environment(Hub.self) private var hub

    var body: some View {
        if let device = hub.zoneCues.device {
            NavigationLink {
                ZoneCueSettings(device: device).plainBackButton()
            } label: {
                LabeledContent("Heart rate zone cues", value: hub.zoneCues.enabled.isEmpty ? "Off" : "On")
            }
            .accessibilityIdentifier("notifications.zoneCues")
        }
    }
}

private struct ZoneCueSettings: View {
    @Environment(Hub.self) private var hub
    let device: UUID

    var body: some View {
        SettingsList {
            Section {
                choice(.top, "Enter Zone 5", "Three pulses at 90% of maximum heart rate or above.")
                choice(.recovery, "Return to Zone 1 or Rest", "One pulse when you drop below 60% of maximum heart rate.")
            } header: {
                Text("On this WHOOP")
            } footer: {
                Text("Only during workouts you record in NOOP. Cues use a 10-second median and stay at least 30 seconds apart. Your first reading won’t trigger a cue.")
            }
            Section {
                Text("Cues require a connected strap with confirmed skin contact. They pause during rests, syncs and wake alarms. Missed cues aren’t replayed.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Heart rate zone cues")
        .disabled(hub.needsConnection || hub.changingSource || device != hub.zoneCues.device)
    }

    private func choice(_ cue: ZoneCue, _ title: String, _ hint: String) -> some View {
        Toggle(isOn: Binding(
            get: { hub.zoneCues.device == device && hub.zoneCues.enabled.contains(cue) },
            set: { hub.zoneCues.select(cue, on: $0, device: device) }
        )) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                Text(hint).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel(Text(title))
        .accessibilityHint(Text(hint))
        .accessibilityIdentifier("zoneCues.\(cue.rawValue)")
    }
}
