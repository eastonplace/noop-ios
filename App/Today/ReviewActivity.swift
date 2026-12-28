import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import SwiftUI

struct ReviewActivity: View {
    @Environment(Hub.self) private var hub
    @State private var sports: [Date: String] = [:]
    @State private var dismissed = Set<Date>()
    @State private var loaded = false
    @State private var failed = false
    private let choices = ["Running", "Walking", "Cycling", "Hiking", "Swimming", "Strength", "Other"]

    var body: some View {
        let candidates = hub.dashboard.page?.report?.activities.filter { activity in
            !dismissed.contains(activity.start) &&
                !(hub.dashboard.page?.sessions.contains { $0.end > activity.start && $0.start < activity.end } ?? true)
        } ?? []
        SettingsList {
            if !loaded { ProgressView().accessibilityLabel("Loading activities") }
            else if candidates.isEmpty && !failed { Text("No activities waiting for review.").foregroundStyle(.secondary) }
            else {
                ForEach(candidates, id: \.start) { activity in
                    Section {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(activity.start, style: .time) – \(activity.end, style: .time)")
                                .font(.title3).monospacedDigit()
                            Text(Language.duration(minutes: activity.end.timeIntervalSince(activity.start) / 60))
                                .font(.subheadline).foregroundStyle(Palette.soft)
                        }
                        .padding(.vertical, 6)
                        LabeledContent("Average heart rate", value: hub.units.value(activity.averageHR, .heartRate, units: true))
                        Picker("Activity", selection: Binding(get: { sports[activity.start] ?? "Other" },
                                                            set: { sports[activity.start] = $0 })) {
                            ForEach(choices, id: \.self) { Text($0).tag($0) }
                        }
                        Button("Review workout") { review(activity) }.disabled(hub.training.isActive || !hub.training.isReady)
                        Button("Dismiss suggestion", role: .destructive) { Task { await ignore(activity) } }
                    }
                }
            }
            if failed { Text("Couldn’t open this suggestion. Try again after your current session.").foregroundStyle(Palette.orange) }
        }
        .navigationTitle("Detected activities").navigationBarTitleDisplayMode(.inline)
        .task {
            guard let source = hub.source, let key = hub.dashboard.page?.key else {
                failed = true
                loaded = true
                return
            }
            do { dismissed = try await source.load(Set<Date>.self, in: "review", for: key) ?? [] }
            catch { failed = true }
            loaded = true
        }
    }

    func review(_ activity: ActivityCandidate) {
        let title = sports[activity.start] ?? "Other"
        guard !hub.training.isActive else { return }
        hub.panel = nil
        hub.tab = .train
        Task { @MainActor in
            await Task.yield()
            if !hub.training.reviewCandidate(sport: title, start: activity.start, end: activity.end) {
                hub.notice = "Finish the current workout, then review this activity again."
            }
        }
    }
    func ignore(_ activity: ActivityCandidate) async {
        guard let source = hub.source, let key = hub.dashboard.page?.key else { return }
        do {
            let next = dismissed.union([activity.start])
            try await source.save(next, in: "review", for: key)
            dismissed = next
            await hub.reload()
        } catch { failed = true }
    }
}
