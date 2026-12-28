import SwiftUI
import NOOPLogic
import NOOPPipeline
import NOOPStorage

/// Expose review only on a WHOOP history that can attest to the readings.
/// Choosing this link never writes a score.
struct EarlierDaysLink: View {
    @Environment(Hub.self) private var hub
    let session: SourceSession
    var day: Date?

    var body: some View {
        if let cutoff = hub.reviewCutoff, let start = hub.clock.start(cutoff) {
            let latest = hub.clock.shifted(min(start, hub.clock.start(of: .now)), by: -1)
            if (day ?? latest) <= latest, latest.timeIntervalSince1970 >= 604_800 {
                NavigationLink {
                    ReviewEarlierDays(session: session, latest: latest, day: day).plainBackButton()
                } label: {
                    Text(day == nil ? "Review missing scores" : "Review this day")
                        .frame(minHeight: 44)
                }.accessibilityIdentifier("history.review")
            }
        }
    }
}

private struct ReviewEarlierDays: View {
    @Environment(Hub.self) private var hub
    let session: SourceSession
    let latest: Date
    let singleDay: Bool
    @State private var through: Date
    @State private var days: Int
    @State private var preview: HistoryReview?
    @State private var busy = false
    @State private var confirming = false
    @State private var error: String?
    @State private var saved: Int?

    init(session: SourceSession, latest: Date, day: Date?) {
        self.session = session
        self.latest = latest
        singleDay = day != nil
        _through = State(initialValue: day ?? latest)
        _days = State(initialValue: day == nil ? 7 : 1)
    }

    private var active: Bool {
        hub.ready && !hub.changingSource && hub.source?.store === session.store &&
            hub.source?.token == session.token && hub.historyEnabled
    }

    var body: some View {
        SettingsList {
            Section {
                if singleDay {
                    Text(through, format: .dateTime.weekday().month().day().year()).font(.body.weight(.medium))
                } else {
                    ChoiceRow("Period", options: [1, 7], selection: $days) { $0 == 1 ? "One day" : "Seven days" }
                    DatePicker(days == 1 ? "Date" : "Week ending", selection: $through,
                               in: Date(timeIntervalSince1970: 604_800)...latest, displayedComponents: .date)
                }
                if let saved {
                    Label(saved == 1 ? "Saved 1 day" : "Saved \(saved) days", systemImage: "checkmark")
                        .accessibilityIdentifier("history.saved")
                } else if busy {
                    ProgressView(preview == nil ? "Checking readings…" : "Saving estimates…")
                } else if preview == nil {
                    Button("Preview estimates") { Task { await read() } }
                        .accessibilityIdentifier("history.preview")
                }
            } footer: {
                if saved != nil {
                    SettingsHint("Your estimates are in Today and Trends. Your daily baseline is unchanged.")
                } else {
                    SettingsHint("Finish syncing first. NOOP can estimate days from earlier WHOOP readings. Existing scores and edited nights stay as they are.")
                }
            }
            if let error { Text(error).foregroundStyle(Palette.orange) }
            if let preview {
                Section {
                    ForEach(preview.entries) { entry in
                        row(entry)
                    }
                } header: { Text("Preview") } footer: {
                    if preview.readyCount > 0 {
                        SettingsHint("Gaps over 90 seconds don’t count toward coverage and can lower Strain. Calories include resting energy. Saved estimates stay fixed after later syncs.")
                    } else {
                        SettingsHint("There’s nothing to add for this period.")
                    }
                }
                if preview.readyCount > 0 {
                    Button(saveLabel) { confirming = true }.fontWeight(.medium)
                        .accessibilityIdentifier("history.save")
                }
            }
        }
        .disabled(busy || !active)
        .navigationTitle("Missing scores")
        .onChange(of: through) { reset() }
        .onChange(of: days) { reset() }
        .alert("Save these estimates permanently?", isPresented: $confirming) {
            Button("Save estimates") { Task { await save() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only the dates shown with estimates will be filled. They appear in Trends and stay out of your automatic scoring baseline.")
        }
    }

    private var saveLabel: String {
        let count = preview?.readyCount ?? 0
        return count == 1 ? "Save 1 day" : "Save \(count) days"
    }

    private func reset() { preview = nil; error = nil; saved = nil; confirming = false }

    private func row(_ entry: HistoryReview.Entry) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if let date = hub.clock.start(entry.day) {
                Text(date, format: .dateTime.weekday(.abbreviated).month().day()).font(.body.weight(.medium))
            }
            if let summary = entry.summary {
                Text("\(Language.duration(minutes: entry.coverageSeconds / 60)) of pulse data")
                    .font(.footnote).foregroundStyle(Palette.soft)
                FlexibleRow(spacing: 10) {
                    ForEach([Measure.recovery, .strain, .sleep]) { metric in
                        Stat(title: metric.label, value: hub.units.value(summary.read(metric), metric, units: true))
                    }
                }
            } else {
                Group {
                    switch entry.status {
                    case .alreadyScored: Text("Score already saved")
                    case .protectedSleep: Text("Sleep edited or dismissed")
                    case .noPulse: Text("No verified WHOOP readings")
                    case .insufficientCoverage: Text("Too few readings to estimate")
                    case .ready: EmptyView()
                    }
                }.font(.subheadline).foregroundStyle(Palette.soft)
            }
        }.padding(.vertical, 4)
    }

    private func read() async {
        guard active, !busy else { return }
        busy = true
        defer { busy = false }
        reset()
        do {
            let result = try await session.reviewHistory(endingOn: through, days: days, options: hub.options)
            guard active, !Task.isCancelled else { return }
            preview = result
        } catch { self.error = "Couldn’t check this period. Finish syncing and try again." }
    }

    private func save() async {
        guard active, !busy, let preview else { return }
        busy = true
        defer { busy = false }
        do {
            let count = try await session.saveHistory(preview, options: hub.options)
            guard active else { return }
            reset()
            saved = count
            await hub.reload()
        } catch {
            reset()
            self.error = "Couldn’t save this preview. Check the dates and readings again."
        }
    }
}
