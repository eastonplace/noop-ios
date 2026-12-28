import NOOPLogic
import NOOPPipeline
import NOOPStorage
import SwiftUI

struct OriginalCleanup: View {
    let session: SourceSession

    var body: some View {
        NavigationLink {
            OriginalCleanupDetail(session: session).plainBackButton()
        } label: {
            Label { Text("Original library") } icon: { Image(systemName: "lock.doc").foregroundStyle(Palette.ink) }
        }
        .accessibilityIdentifier("settings.originalCleanup")
    }
}

private struct OriginalCleanupDetail: View {
    let session: SourceSession
    @Environment(Hub.self) private var hub
    @Environment(\.scenePhase) private var phase
    @State private var request: UUID?
    @State private var result: OriginalCleanupStatus?
    @State private var failed = false

    private var eligible: Bool {
        phase == .active && hub.ready && !hub.changingSource && !hub.launch.quiet
            && session.store.isIsolated && session.token == hub.source?.token
    }

    var body: some View {
        SettingsList {
            Section {
                Text("Your new recordings are separate. Check what NOOP 2.0.4 recorded about the interrupted deletion.")
                Button {
                    clear()
                    request = UUID()
                } label: {
                    if request == nil { Text("Check Original") }
                    else { ProgressView("Checking…") }
                }
                .disabled(!eligible || request != nil)
                .accessibilityIdentifier("settings.checkOriginal")
            } footer: {
                Text("This check leaves both libraries untouched and never contacts Apple Health.")
            }
            if let result {
                Section {
                    switch result {
                    case .unbound:
                        Text("This iPhone has no verified link to the original library. NOOP can’t check it safely.")
                    case .mismatch:
                        Text("The original library or deletion record no longer matches. Keep both libraries intact and request migration help.")
                    case .pending(let issue):
                        Text(issue.title).font(.body.weight(.medium))
                        if let detail = issue.pendingHealthWork { Text(detail) }
                        Text(issue.guidance)
                    case .recordedComplete:
                        Text("NOOP 2.0.4 recorded cleanup as complete. The original library stays locked. Request migration help before making any changes.")
                    }
                } header: { Text("Last check") }
            } else if failed {
                Text("NOOP couldn’t check the original library. Try again with your iPhone unlocked. If this persists, keep NOOP installed and request migration help.")
            }
        }
        .navigationTitle("Original library")
        .privacySensitive()
        .onChange(of: eligible) { _, enabled in if !enabled { clear() } }
        .onDisappear { clear() }
        .task(id: request) {
            guard let id = request, eligible else { return }
            defer { if request == id { request = nil } }
            do {
                let status = try await session.store.originalCleanupStatus(for: session.token)
                guard !Task.isCancelled, request == id, eligible else { return }
                result = status
            } catch {
                if !Task.isCancelled, request == id, eligible { failed = true }
            }
        }
    }

    private func clear() {
        request = nil
        result = nil
        failed = false
    }
}
