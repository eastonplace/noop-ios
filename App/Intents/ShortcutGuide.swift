import AppIntents
import SwiftUI

/// Discovery only. Opening this page never reads a sample or runs an intent.
struct ShortcutGuide: View {
    @Environment(Hub.self) private var hub

    var body: some View {
        SettingsList {
            Section {
                Text("“Read my NOOP summary”")
                Text("“Sync my NOOP strap”")
                if hub.preferences.value.features.journal { Text("“Mark a moment in NOOP”") }
                if hub.preferences.value.showCoach { Text("“Ask NOOP Coach”") }
            } header: { Text("Try saying") } footer: {
                if hub.launch.demo {
                    SettingsHint("Actions need a personal WHOOP history. They’re off in demo mode.")
                } else if hub.needsConnection {
                    SettingsHint("Reconnect your WHOOP before using Shortcuts.")
                } else {
                    SettingsHint("Unlock your iPhone to use NOOP actions. Confirm actions in NOOP.")
                }
            }
            Section {
                action(ExportWHOOPFileIntent.title,
                       "Choose heart rate, HRV or steps for completed 15-minute intervals. Shortcuts receives noop_sync.txt.")
                action(ExportWorkoutRouteIntent.title,
                       "Use GPX or FIT for the latest saved GPS route, with precise locations and available heart rate.")
            } header: { Text("File actions") } footer: {
                SettingsHint("Confirm each export. Check what the next action will save or share. Repeating a range can duplicate entries.")
            }
            Section {
                ShortcutsLink()
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .accessibilityIdentifier("shortcuts.open")
            }
        }
        .navigationTitle("Siri & Shortcuts")
        .accessibilityIdentifier("shortcuts.guide")
    }

    private func action(_ title: LocalizedStringResource, _ summary: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.body.weight(.medium))
            Text(summary).font(.subheadline).foregroundStyle(Palette.soft)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}
