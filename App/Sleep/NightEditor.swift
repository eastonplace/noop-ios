import SwiftUI
import NOOPPipeline
import NOOPStorage
import NOOPLogic
import NOOPMetrics

struct NightChange: Identifiable {
    let id = UUID()
    var original: StoredSleep? = nil
    var nap = false
    var suggestion: SleepSuggestion?
    var owner: SourceToken?
    var zone: TimeZone?
    var report: SleepWindow?
    var recordedStages: [StageInterval] = []

    // A generated report can have a window but no replaceable storage row.
    static func forNight(_ night: SleepWindow, rows: [StoredSleep], zone: TimeZone, owner: SourceToken?) -> Self {
        let original = rows.first {
            $0.origin != "nap" && ($0.adjustedStart ?? $0.start) == night.start && $0.end == night.end
        }
        return Self(original: original, owner: owner, zone: zone, report: original == nil ? night : nil,
                    recordedStages: original == nil ? [] : night.stages)
    }

    var initialStart: Date? { original?.adjustedStart ?? original?.start ?? report?.start ?? suggestion?.start }
    var initialEnd: Date? { original?.end ?? report?.end ?? suggestion?.end }

    var maxHours: Int { nap ? 6 : 18 }

    func allows(duration: TimeInterval) -> Bool {
        (60...Double(maxHours * 3600)).contains(duration)
    }

    func wakeDay(current: DayClock, selected: Date) -> (clock: DayClock, day: Date) {
        let clock = zone.map { DayClock($0) } ?? current
        if let wake = original?.end ?? report?.end { return (clock, clock.start(of: wake)) }
        // A summary without timestamps still owns a local calendar date.
        return (clock, zone == nil ? selected : clock.start(current.key(selected)) ?? selected)
    }
}

struct NightEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @Environment(Hub.self) private var hub
    let request: NightChange
    @State private var start = Date()
    @State private var end = Date()
    @State private var problem: String?
    @State private var confirm = false
    @State private var saving = false
    @State private var active: SourceSession?
    @State private var day = Date()
    @State private var clock = DayClock()
    private var length: TimeInterval { end.timeIntervalSince(start) }
    private var category: String { request.nap ? "nap" : "sleep" }

    private var intervalProblem: String? {
        guard end <= Date(), request.allows(duration: length) else {
            return "Choose at least one minute and at most \(request.maxHours) hours, ending by now."
        }
        guard clock.key(end) == clock.key(day) else {
            return "Choose a wake time on \(day.formatted(Date.FormatStyle(date: .long, time: .omitted, timeZone: clock.calendar.timeZone)))."
        }
        return nil
    }

    private var window: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(request.nap ? "Nap duration" : "Time in bed").font(.subheadline).foregroundStyle(Palette.soft)
            NightDuration(minutes: length / 60)
            if intervalProblem == nil, let from = request.initialStart, let to = request.initialEnd, from < to,
               request.recordedStages.contains(where: { $0.stage != .unknown && $0.stage != .asleep }) {
                RecordedStages(intervals: request.recordedStages, saved: from...to, draft: start...end)
                    .padding(.top, 6)
            }
            if let from = request.initialStart, let to = request.initialEnd, start != from || end != to {
                let times = StageTimes(start: from, end: to, zone: clock.calendar.timeZone, locale: locale)
                let source = request.original != nil ? "Saved" : request.suggestion != nil ? "Suggested" : "Reported"
                Text("\(source) · \(times.start) – \(times.end)")
                    .font(.footnote.monospacedDigit()).foregroundStyle(Palette.soft)
            }
        }.padding(.vertical, 8).accessibilityElement(children: .combine)
    }

    @ViewBuilder private func picker(_ label: String, _ selection: Binding<Date>) -> some View {
        let field = DatePicker(label, selection: selection, in: ...Date())
        if type >= .xxLarge {
            VStack(alignment: .leading, spacing: 8) {
                Text(label).accessibilityHidden(true)
                field.labelsHidden()
            }
        } else {
            field
        }
    }

    var body: some View {
        SettingsList {
            Section {
                window
                if let suggestion = request.suggestion {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(suggestion.usesMotion ? "Heart rate and motion" : "Heart rate only")
                        Text("Confirm your times before saving. Quiet rest can look like sleep.")
                            .font(.subheadline).foregroundStyle(Palette.soft)
                    }.padding(.vertical, 4)
                }
                picker("Asleep", $start)
                picker("Awake", $end)
                if let message = problem ?? (active == nil ? nil : intervalProblem) {
                    Text(message).font(.subheadline).foregroundStyle(Palette.orange)
                }
            } footer: {
                VStack(alignment: .leading, spacing: 5) {
                    if let zone = request.zone, zone != hub.clock.calendar.timeZone {
                        Text("Times shown in \(zone.localizedName(for: .generic, locale: .current) ?? zone.identifier).")
                    }
                    if request.report != nil {
                        Text("Saving adds these times from your report as a manual sleep entry.")
                    } else if request.original != nil {
                        Text("Sleep is logged on the day you wake up. Editing the times leaves your original readings unchanged.")
                    } else {
                        Text("Sleep is logged on the day you wake up.")
                    }
                }.font(.footnote).foregroundStyle(Palette.soft)
            }
            if request.original != nil {
                Section {
                    Button("Remove \(category)", role: .destructive) { confirm = true }
                }
            }
        }
        .onChange(of: start) { problem = nil }
        .onChange(of: end) { problem = nil }
        .environment(\.timeZone, request.zone ?? clock.calendar.timeZone)
        .navigationTitle((request.original == nil ? "Add " : "Edit ") + category)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            CloseButton()
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await commit() } }.disabled(saving)
                    .accessibilityIdentifier("sleep.edit.save")
            }.plainChrome()
        }
        .confirmationDialog("Remove this \(category) from your timeline?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove \(category)", role: .destructive) { Task { await commit(remove: true) } }
        }
        .onAppear {
            guard active == nil else { return }
            if let owner = request.owner, owner != hub.source?.token { dismiss(); return }
            active = hub.source
            let context = request.wakeDay(current: hub.clock, selected: hub.dashboard.day)
            clock = context.clock
            day = context.day
            let fallback = clock.occurrence(request.nap ? 860 : hub.preferences.value.alerts.wake, on: day) ?? day
            end = request.initialEnd ?? min(Date(), fallback)
            start = request.initialStart ?? end.addingTimeInterval(request.nap ? -1800 : -28_800)
        }
    }

    func commit(remove: Bool = false) async {
        guard !saving, let active, active.token == hub.source?.token else { return }
        saving = true
        defer { saving = false }
        do {
            let key = clock.key(day)
            if remove, let old = request.original {
                try await active.store.deleteSleep(start: old.start, for: active.token, dismissDay: request.nap ? nil : key,
                                                   wake: old.end, expecting: old)
            } else {
                if let intervalProblem { problem = intervalProblem; return }
                var value = request.original ?? StoredSleep(start: start, end: end)
                value.userEdited = true
                value.end = end
                value.adjustedStart = start == value.start ? nil : start
                if request.original == nil || ["manual", "nap"].contains(value.origin) {
                    let manual = SleepWindow(start: start, end: end, isNap: request.nap, corrected: true,
                                             stages: [.init(start: start, end: end, stage: .asleep)], asleepMinutes: length / 60)
                    value.stagesJSON = try manual.stored().stagesJSON
                    value.origin = request.nap ? "nap" : "manual"
                }
                value.efficiency = value.window()?.asleepMinutes.map { min(1, $0 * 60 / length) }
                try await active.saveSleep(value, replacing: request.original, clock: clock)
            }
            guard hub.source?.token == active.token else { return }
            await hub.rescore(.correction, reload: true)
            dismiss()
        } catch StorageError.concurrentChange {
            problem = "A recording already uses that start time or has changed. Reopen Sleep and check its times."
        } catch StorageError.protectedRecord {
            problem = "These times overlap an existing recording. Adjust its times first."
        } catch {
            problem = "Couldn’t save your change. Your original recording is safe."
        }
    }
}

/// Keep the saved night on the same time axis as the proposed edit.
/// A newly included span has no color unless there is recorded evidence.
private struct RecordedStages: View {
    let intervals: [StageInterval]
    let saved, draft: ClosedRange<Date>

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Recorded stages").font(.caption).foregroundStyle(Palette.soft)
            Canvas { context, size in
                guard size.width > 2 else { return }
                let first = min(saved.lowerBound, draft.lowerBound)
                let last = max(saved.upperBound, draft.upperBound)
                let scale = (size.width - 2) / last.timeIntervalSince(first)
                func x(_ at: Date) -> CGFloat { 1 + at.timeIntervalSince(first) * scale }
                let left = x(draft.lowerBound), right = x(draft.upperBound)
                let track = CGRect(x: 1, y: 4, width: size.width - 2, height: size.height - 8)
                context.fill(Path(track), with: .color(Palette.raised))
                for sample in intervals where sample.stage != .unknown && sample.stage != .asleep {
                    let from = x(max(saved.lowerBound, sample.start))
                    let to = x(min(saved.upperBound, sample.end))
                    guard to > from else { continue }
                    let band = CGRect(x: from, y: track.minY, width: to - from, height: track.height)
                    context.fill(Path(band), with: .color(sample.stage.color))
                }
                for edge in [left, right] {
                    let tick = CGRect(x: edge - 0.75, y: 0, width: 1.5, height: size.height)
                    context.fill(Path(tick), with: .color(.white))
                }
                for outside in [CGRect(x: 0, y: 0, width: left - 1, height: size.height),
                                CGRect(x: right + 1, y: 0, width: size.width - right - 1, height: size.height)] {
                    context.fill(Path(outside), with: .color(.black.opacity(0.68)))
                }
            }.frame(height: 23)
        }
        .accessibilityLabel("Recorded stages relative to the selected times")
    }
}
