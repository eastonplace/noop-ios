import NOOPLogic
import NOOPPipeline
import NOOPStorage
import SwiftUI

struct CycleSettings: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    let session: SourceSession
    @State private var history: CycleHistory?
    @State private var editing: String?
    @State private var selected = Date()
    @State private var busy = false
    @State private var problem = false
    @State private var clear = false
    @State private var remove = false

    private var current: Bool { hub.source?.token == session.token }
    private var key: String { hub.clock.key(selected) }
    private var copies: String {
        history?.hasEarlierCopy == true
            ? "The original archive and existing backups keep their copies."
            : "Existing backups keep their copies."
    }

    var body: some View {
        ScrollViewReader { scroll in
            list.onChange(of: editing) { _, day in
                if day != nil { scroll.scrollTo("cycle.start", anchor: .top) }
            }
        }
    }

    private var list: some View {
        SettingsList {
            if current && scene == .active {
                if problem {
                    Section {
                        Text("Couldn’t update this history. Reload to check the saved dates.")
                        Button("Reload") { Task { await load() } }
                    }
                } else if let history {
                    if history.enabled { tracker(history) }
                    else {
                        Section {
                            Label("Private period log", systemImage: "lock")
                                .font(.body.weight(.medium))
                            Text("Record period starts and see the days between them. Dates stay with this WHOOP history and are included in NOOP backups.")
                            Text("Enable to review any earlier dates for this history. Only continue if it’s yours.")
                                .font(.subheadline).foregroundStyle(Palette.soft)
                            Button("Enable and review") { apply(.enable, to: history) }
                                .accessibilityIdentifier("cycle.enable")
                        } footer: {
                            SettingsHint("No reminders or predictions. Your scores stay the same.")
                        }
                    }
                } else { ProgressView("Opening log…") }
            }
        }
        .disabled(busy)
        .navigationTitle("Cycle tracking")
        .privacySensitive()
        .task { await load() }
        .onChange(of: hub.source?.token) { _, _ in history = nil; dismiss() }
        .confirmationDialog("Delete all period starts from this history?", isPresented: $clear,
                            titleVisibility: .visible) {
            Button("Delete all dates", role: .destructive) {
                if let history { apply(.clear, to: history) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(copies) }
        .confirmationDialog("Delete the start recorded on " + (editing.map(label) ?? "this date") + "?", isPresented: $remove,
                            titleVisibility: .visible) {
            Button("Delete date", role: .destructive) {
                if let history, let editing { apply(.remove(editing), to: history) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(copies) }
    }

    @ViewBuilder private func tracker(_ log: CycleHistory) -> some View {
        Section {
            DatePicker("Start date", selection: $selected, in: ...Date(), displayedComponents: .date)
                .environment(\.timeZone, hub.clock.calendar.timeZone)
                .id("cycle.start")
            let duplicate = log.starts.contains(key) && key != editing
            Button(duplicate ? "Already logged" : editing == nil ? "Log period start" : "Save date") {
                apply(editing.map { .edit($0, key) } ?? .add(key), to: log)
            }.disabled(duplicate || key == editing)
                .accessibilityIdentifier("cycle.save")
            if editing != nil {
                Button("Cancel edit") { reset() }
                Button("Delete this date", role: .destructive) { remove = true }
            }
        } header: {
            Text(editing.map { "Editing " + label($0) } ?? "Period start")
        } footer: {
            if log.starts.isEmpty { SettingsHint("No period starts recorded.") }
        }
        if !log.starts.isEmpty {
            Section {
                ForEach(log.starts.indices.reversed(), id: \.self) { index in
                    let day = log.starts[index]
                    Button {
                        editing = day
                        selected = hub.clock.start(day) ?? Date()
                    } label: {
                        FlexibleRow {
                            Text(label(day))
                            Spacer()
                            if let days = log.interval(endingAt: index, clock: hub.clock) {
                                Text(days == 1 ? "1 day" : "\(days) days")
                                    .monospacedDigit().foregroundStyle(Palette.soft)
                            }
                            Image(systemName: editing == day ? "checkmark" : "pencil")
                                .font(.footnote).foregroundStyle(Palette.soft).accessibilityHidden(true)
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityHint("Edit or delete this date")
                }
            } header: { Text("Recorded starts") }
              footer: { SettingsHint("Intervals count calendar days since the previous logged start. Missing entries can make them longer.") }
        }
        Section {
            Button("Turn off cycle tracking") { apply(.disable, to: log) }
            if !log.starts.isEmpty {
                Button("Delete all dates", role: .destructive) { clear = true }
                    .accessibilityIdentifier("cycle.clear")
            }
        } footer: {
            SettingsHint("Turning off hides your log without deleting it. Dates are included in NOOP backups.")
        }
    }

    private func label(_ day: String) -> String {
        let format = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: hub.clock.calendar.timeZone)
        return hub.clock.start(day)?.formatted(format) ?? day
    }

    private func reset() { editing = nil; selected = Date() }

    private func apply(_ change: CycleHistory.Change, to log: CycleHistory) {
        guard current, !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let next = try await session.applyCycleChange(change, reviewing: log, clock: hub.clock)
                guard current else { return }
                history = next
                reset()
            } catch { problem = true }
        }
    }

    private func load() async {
        guard current, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let next = try await session.cycleLog()
            guard current, !Task.isCancelled else { return }
            history = next
            reset()
            problem = false
        } catch is CancellationError { }
        catch { problem = true }
    }
}
