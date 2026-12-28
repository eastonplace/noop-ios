import NOOPPipeline
import NOOPStorage
import SwiftUI

/// A strap can be out of reach, or have no saved Bluetooth identifier.
struct SavedHistories: ViewModifier {
    @Environment(Hub.self) private var hub
    let session: SourceSession
    @State private var rows: [Row] = []
    @State private var selected: Row?
    @State private var failed = false

    private struct Row: Identifiable {
        let source: Source
        let last: Date?
        var id: String { source.id }
    }

    func body(content: Content) -> some View {
        Group {
            content.task(id: session.token) { await load() }
            if !rows.isEmpty {
                Section {
                    ForEach(rows) { row in
                        Button { selected = row } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(row.source.displayName).font(.body.weight(.medium))
                                    Group {
                                        if let last = row.last {
                                            Text("Last reading \(last, format: .dateTime.month().day().year())")
                                        } else if row.source.peripheralID == nil {
                                            Text("No linked strap")
                                        } else { Text("Saved on this iPhone") }
                                    }.font(.footnote).foregroundStyle(Palette.soft)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption.weight(.medium))
                                    .foregroundStyle(Palette.faint)
                            }.frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("device.savedHistory")
                    }
                } header: { Text("Other histories") } footer: {
                    SettingsHint("Open a saved history offline. Readings from different WHOOP straps stay separate.")
                }
                .disabled(hub.training.isActive || hub.changingSource || !hub.ready)
            } else if failed {
                Button("Try loading other histories again") { Task { await load() } }
            }
        }
        .alert("Open this history offline?", isPresented: Binding(
            get: { selected != nil }, set: { if !$0 { selected = nil } }
        ), presenting: selected) { row in
            Button("Open offline") { Task { await hub.viewHistory(row.source, replacing: session.token) } }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("Opening \(row.source.displayName) stops syncing your current WHOOP. An alarm already on the strap may still ring.")
        }
    }

    private func load() async {
        rows = []
        failed = false
        selected = nil
        do {
            var saved = [Row]()
            for source in try await session.store.sources() where
                source.id != session.id && !source.archived && source.brand.uppercased() == "WHOOP" &&
                (source.kind == "liveBLE" || source.kind == "historyBLE") {
                try Task.checkCancellation()
                let latest = try await session.store.latestSamples(.heartRate, source: source.id)
                saved.append(Row(source: source, last: latest.first?.timestamp))
            }
            try await session.check()
            if hub.source?.token == session.token {
                rows = saved.sorted { ($0.last ?? .distantPast) > ($1.last ?? .distantPast) }
            }
        } catch {
            if !Task.isCancelled, hub.source?.token == session.token { failed = true }
        }
    }
}
