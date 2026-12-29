import NOOPLogic
import SwiftUI

struct FeatureSettings: View {
    @Environment(Hub.self) private var hub

    var body: some View {
        @Bindable var prefs = hub.preferences
        SettingsList {
            Section {
                feature("Training plans", "calendar", "plans", isOn: $prefs.value.features.trainingPlans)
                feature("NOOP Coach", "bubble.left.and.text.bubble.right", "coach", isOn: $prefs.value.showCoach)
                feature("Guided breathing", "wind", "breathe", isOn: $prefs.value.features.breathe)
            } header: {
                Text("Daily tools")
            } footer: {
                SettingsHint("Hiding plans pauses workout reminders. Sleep still shows your overnight breathing rate.")
            }
            Section {
                feature("Journal", "book.closed", "journal", isOn: $prefs.value.features.journal)
                tracker("Hydration", "drop", .hydration)
                tracker("Caffeine", "cup.and.saucer", .caffeine)
                tracker("Mood", "face.smiling", .mood)
            } header: {
                Text("Daily log")
            } footer: {
                SettingsHint("Choosing a tracker adds Journal to Today. Turning it off keeps your entries.")
            }
            Section {
                feature("Run map previews", "map", "runMaps", isOn: $prefs.value.features.runMaps)
            } header: {
                Text("Workouts")
            } footer: {
                SettingsHint("Show streets on saved runs. Turn off to load Apple Maps only when you tap a route. Shared receipts omit the route.")
            }
        }
        .navigationTitle("Features")
        .accessibilityIdentifier("features.screen")
        .onChange(of: prefs.value.features) { _, _ in
            Task { await hub.schedule() }
        }
    }

    private func tracker(_ title: String, _ symbol: String, _ metric: Measure) -> some View {
        feature(title, symbol, metric.rawValue, isOn: Binding(
            get: { hub.preferences.value.features.includes(metric) },
            set: { hub.preferences.value.features.setTracking(metric, enabled: $0) }
        ))
    }

    private func feature(_ title: String, _ symbol: String, _ id: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.body)
                    .frame(width: 24).foregroundStyle(isOn.wrappedValue ? Palette.ink : Palette.soft)
                    .accessibilityHidden(true)
                Text(title)
            }.frame(minHeight: 41)
        }.accessibilityIdentifier("features." + id)
    }
}
