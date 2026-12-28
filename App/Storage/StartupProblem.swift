import NOOPStorage
import SwiftUI

struct StartupProblem: View {
    @Environment(Hub.self) private var hub
    let problem: String
    @State private var confirming = false
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                EmptyState(title: "Your history is unavailable", detail: problem, symbol: "lock.shield", label: "Check again") {
                    Task { await ApplicationServices.shared.prepare() }
                }
                if let issue = hub.legacyIssue, issue.canStartIsolated {
                    VStack(alignment: .leading, spacing: 10) {
                        if let details = issue.pendingHealthWork {
                            Text(details).foregroundStyle(Palette.soft)
                        }
                        Text("Keep recording separately").font(.body.weight(.medium))
                        Text("If you no longer have NOOP 2.0.4, you can start fresh on this iPhone. Pair your WHOOP again to record live readings.")
                        Text("The separate library can’t sync strap history, use Apple Health, import files or restore backups.")
                            .foregroundStyle(Palette.soft)
                        Button("Start a separate library…") { confirming = true }
                            .font(.body.weight(.medium)).frame(minHeight: 48)
                            .accessibilityIdentifier("upgrade.separate")
                    }
                    .font(.subheadline).sectionRule(18)
                }
                if hub.creatingLibrary { ProgressView("Preparing library…") }
            }.padding(22)
        }
        .disabled(hub.creatingLibrary)
        .confirmationDialog("Use a separate library?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Create empty library") { Task { await hub.startSeparateLibrary() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("NOOP will open the empty library on every launch. Your earlier records stay on this iPhone and cleanup remains pending. You can’t switch back in this version.")
        }
    }
}
