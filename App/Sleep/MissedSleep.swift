import SwiftUI
import NOOPLogic
import NOOPMetrics
import NOOPPipeline

/// Manual search and opt-in nap prompts share one review and dismissal flow.
struct MissedSleep: View {
    @Environment(Hub.self) private var hub
    @Environment(\.locale) private var locale
    let session: SourceSession
    let day: Date
    @Binding var edit: NightChange?
    var missingNight = false
    var summaryZone: TimeZone?
    @State private var suggestions: [SleepSuggestion] = []
    @State private var status: String?
    @State private var finding = false
    @State private var busy = false

    @State private var napSetting: Bool?
    @State private var automatic = false

    private var reviewClock: DayClock {
        summaryZone.map { DayClock($0) } ?? hub.clock
    }

    private var offersNaps: Bool {
        !missingNight && !session.store.isIsolated && hub.dashboard.page?.summary?.isReviewedHistory != true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if offersNaps {
                Toggle(isOn: Binding(get: { napSetting == true }, set: { value in
                    Task { await changeSetting(value) }
                })) {
                    Text("Suggest naps").font(.body)
                    Text("Check for long naps when you open Sleep. You choose what to save.")
                        .font(.footnote).foregroundStyle(Palette.soft)
                }
                .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.66)))
                .disabled(napSetting == nil || busy || finding)
                .accessibilityIdentifier("sleep.suggestNaps")
                Hairline()
            }
            if suggestions.isEmpty {
                if missingNight {
                    if summaryZone == nil {
                        MissingNightTitle()
                        Text("Check your WHOOP readings or enter your sleep times. You can review any match before saving.")
                            .font(.subheadline).foregroundStyle(Palette.soft)
                    }
                    FlexibleRow(spacing: 18) {
                        Button { finding = true } label: {
                            Text(finding ? "Checking…" : "Find missed sleep").frame(minHeight: 26)
                        }.buttonStyle(PrimaryStyle(compact: true)).disabled(finding)
                        .accessibilityIdentifier("sleep.find")
                        Button { edit = NightChange(owner: session.token, zone: summaryZone) } label: {
                            Text("Add manually").font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("sleep.manual")
                    }
                } else {
                    Button { finding = true } label: {
                        HStack {
                            Text("Find missed sleep")
                            Spacer()
                            if finding { ReadProgress("Checking sleep", showsTitle: false, size: 16) }
                            else { Image(systemName: "magnifyingglass").font(.subheadline).foregroundStyle(Palette.soft).accessibilityHidden(true) }
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(finding)
                    .accessibilityIdentifier("sleep.find")
                }
            } else {
                Text(automatic ? "Possible nap" : "Possible sleep").font(.body.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
                ForEach(suggestions, id: \.start) { item in
                    if item != suggestions.first { Hairline() }
                    candidate(item)
                }
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(Palette.soft)
                    .accessibilityIdentifier("sleep.find.status")
            }
        }
        .sectionRule(missingNight ? 20 : 12)
        .task(id: napSetting == nil && offersNaps && hub.tab == .sleep) {
            guard napSetting == nil, offersNaps, hub.tab == .sleep else { return }
            do {
                let value = try await session.napPromptsEnabled()
                guard current, !Task.isCancelled else { return }
                napSetting = value
            } catch is CancellationError { }
            catch { status = "Couldn’t read nap settings. Pull down to try again." }
        }
        .task(id: napSetting == true && !finding && suggestions.isEmpty && status == nil && offersNaps && hub.tab == .sleep) {
            guard hub.tab == .sleep, offersNaps, napSetting == true, !finding,
                  suggestions.isEmpty, status == nil else { return }
            do {
                try await Task.sleep(for: .milliseconds(450))
                let found = try await session.napPrompts(on: day, clock: hub.clock)
                guard !Task.isCancelled, current, !finding, napSetting == true, !found.isEmpty else { return }
                automatic = true
                suggestions = found
            } catch is CancellationError { }
            catch { if current && !Task.isCancelled { status = "Couldn’t check for naps. Pull down to try again." } }
        }
        .task(id: finding) {
            guard finding else { return }
            defer { finding = false }
            status = nil
            do {
                let clock = reviewClock
                let selected = clock.start(hub.clock.key(day)) ?? day
                let found = try await session.sleepSuggestions(on: selected, clock: clock, optedIn: true)
                guard current, !Task.isCancelled else { return }
                automatic = false
                suggestions = found
                if found.isEmpty {
                    status = missingNight ? "No sleep found in these readings. Try syncing first or add the times manually." : "No additional sleep found. You can still add a nap or edit sleep times."
                }
            } catch is CancellationError { }
            catch { status = "Couldn’t check these readings. Sync and try again." }
        }
    }

    private var current: Bool { hub.source?.token == session.token && hub.dashboard.day == day }

    private func candidate(_ item: SleepSuggestion) -> some View {
        let times = StageTimes(start: item.start, end: item.end, zone: reviewClock.calendar.timeZone, locale: locale)
        let duration = Language.duration(minutes: item.end.timeIntervalSince(item.start) / 60)
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(times.start) – \(times.end)").font(.title2.monospacedDigit())
            Text("\(duration) window · \(Int(item.averageHR.rounded())) bpm average")
                .font(.subheadline.monospacedDigit())
            Text(item.usesMotion
                 ? "Your heart rate was low and you moved very little. Check the times before saving."
                 : "Your heart rate was low. Without motion data, quiet rest can look like sleep. Check the times before saving.")
                .font(.footnote).foregroundStyle(Palette.soft)
            FlexibleRow(spacing: 18) {
                Button {
                    guard current else { return }
                    edit = NightChange(nap: item.kind == .nap, suggestion: item, owner: session.token, zone: summaryZone)
                } label: {
                    Text(item.kind == .nap ? "Review nap" : "Review sleep").frame(minHeight: 26)
                }.buttonStyle(PrimaryStyle(compact: true)).accessibilityIdentifier("sleep.review")
                Button { Task { await hide(item) } } label: {
                    Text("Dismiss").font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("sleep.dismiss")
            }.disabled(busy)
        }
    }

    private func changeSetting(_ value: Bool) async {
        guard current, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.setNapPrompts(value)
            guard current else { return }
            napSetting = value
            if !value && automatic { suggestions = []; automatic = false }
            status = nil
        } catch { status = "Couldn’t change nap suggestions. Try again." }
    }

    private func hide(_ item: SleepSuggestion) async {
        guard current, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await session.dismissSleepSuggestion(item, clock: reviewClock)
            guard current else { return }
            suggestions.removeAll { $0 == item }
            status = nil
        } catch { status = "Couldn’t dismiss this suggestion. Please try again." }
    }
}
