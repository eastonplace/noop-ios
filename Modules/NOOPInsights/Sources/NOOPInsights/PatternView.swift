#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPPipeline

/// Optional Today placement. No Journal lookup until the reader opens the row.
public struct OvernightPatternLink: View {
    let page: DayPage
    let session: SourceSession
    let units: DisplayUnits
    let reset: Date?
    let clock: DayClock

    public init(page: DayPage, session: SourceSession, units: DisplayUnits, reset: Date? = nil, clock: DayClock = .init()) {
        self.page = page
        self.session = session
        self.units = units
        self.reset = reset
        self.clock = clock
    }

    public var body: some View {
        if !page.sleepDismissed, page.summary?.sourceID == session.id, page.key == clock.key(Date()) {
            TodayPattern(link: self)
                .id("\(ObjectIdentifier(session.store)).\(session.id).\(session.token.generation).\(page.key)"
                    + ".\(clock.calendar.timeZone.identifier).\(reset?.timeIntervalSince1970 ?? 0)")
        }
    }
}

private struct TodayPattern: View {
    let link: OvernightPatternLink
    @State private var result: OvernightPattern?

    var body: some View {
        VStack(spacing: 0) {
            if let result, result.showOnToday {
                PatternRow(pattern: result, session: link.session, units: link.units)
            }
        }
        .task(id: link.page.days) {
            result = nil
            guard let date = link.clock.start(link.page.key) else { return }
            let rows = link.page.days.filter { $0.sourceID == link.session.id }
            let next = try? await OvernightPattern.load(link.session, scopedRows: rows, date: date,
                                                        clock: link.clock, reset: link.reset)
            guard !Task.isCancelled else { return }
            result = next
        }
    }
}

private extension OvernightPattern {
    var headline: String {
        if signals.filter({ $0.latest != nil && $0.previous != nil }).count < 2 { return "Waiting for two consecutive nights" }
        if comparable < 2 {
            if signals.contains(where: \.stale) { return "Waiting for fresh baseline readings" }
            return "Building your baseline"
        }
        if shifted == 0 { return "No shift across \(comparable) signals" }
        return signals.filter(\.shifted).map { signal in
            switch signal.id {
            case .hrv: "Lower HRV"
            case .restingHR: "Higher resting HR"
            case .respiratoryRate: "Faster breathing"
            default: "Higher skin temperature"
            }
        }.joined(separator: " · ")
    }
}

struct PatternRow: View {
    let pattern: OvernightPattern
    let session: SourceSession
    let units: DisplayUnits
    var journal = false

    var body: some View {
        NavigationLink {
            PatternDetail(pattern: pattern, session: session, units: units, journal: journal).plainBackButton()
        } label: {
            DetailLabel("Overnight patterns", pattern.headline)
        }
        .buttonStyle(.plain)
    }
}

private struct PatternDetail: View {
    let pattern: OvernightPattern
    let session: SourceSession
    let units: DisplayUnits
    let journal: Bool
    @State private var context: [String]?
    @State private var failed = false

    var body: some View {
        DetailPage(title: "Overnight patterns") {
            VStack(alignment: .leading, spacing: 8) {
                Text(pattern.date.formatted(date: .complete, time: .omitted)).note()
                Text(pattern.headline).font(.title2.weight(.medium))
                if pattern.comparable > 0 {
                    Text("\(pattern.comparable) of 4 signals compared").font(.subheadline.weight(.medium))
                }
                Text(guidance).note()
            }
            Divider()
            if journal && pattern.shifted > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    if let context {
                        Text(context.isEmpty ? "No matching Journal answers" : "Journal · " + context.joined(separator: " · "))
                            .font(.subheadline.weight(.medium))
                    } else if failed {
                        Text("Journal unavailable for this comparison.").note()
                    } else {
                        ProgressView("Checking these two nights")
                    }
                }
                .task {
                    do { context = try await pattern.journal(session) }
                    catch { if !Task.isCancelled { failed = true } }
                }
                Divider()
            }
            ForEach(pattern.signals) { signal in
                VStack(alignment: .leading, spacing: 10) {
                    let label = signal.id == .temperature ? "Skin temperature change" : signal.id.label
                    Reading(label, units.value(signal.latest, signal.id, units: true), Ink.tint(signal.id))
                    if signal.shifted {
                        Text(signal.id == .hrv ? "Shifted below the limit" : "Shifted above the limit")
                            .font(.subheadline.weight(.medium))
                    }
                    if signal.comparable, let center = signal.center, let limit = signal.boundary {
                        VStack(spacing: 5) {
                            comparison("Prior night", signal.previous, signal.id)
                            comparison("2-night average", signal.mean, signal.id)
                            comparison("\(signal.count)-night median", center, signal.id)
                            comparison(signal.id == .hrv ? "Shift below" : "Shift above", limit, signal.id)
                        }.font(.footnote).foregroundStyle(Ink.muted)
                    } else {
                        Text(missing(signal)).note().monospacedDigit()
                    }
                }
                .accessibilityElement(children: .combine)
                Divider()
            }
            DisclosureGroup("How the comparison works") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("The latest reading and two-night average must both cross the limit. A combined shift takes two signals, including resting HR or HRV.")
                    Text("Each signal needs 14 of 28 earlier nights, including a reading in the last 14 days. We leave a one-night gap before the two shown. Only sleep records of 3 to 16 hours count. Dismissed nights are skipped.")
                    Text("Limits sit two spreads from your median. Spread is 1.4826 times the median absolute deviation. The minimums are about 2.5 bpm, 6.3 ms, 0.63 breaths/min and \(units.value(0.3, .temperature, units: true)). Skin temperature change must also exceed \(units.value(0.6, .temperature, units: true)).")
                    if journal {
                        Text("Journal context uses yes answers about alcohol, stress, sauna, feeling unwell, late workouts and travel. Missing answers leave gaps. A match can’t establish a cause.")
                    }
                    Text("The Health monitor uses a separate 30-night range. This comparison leaves your scores unchanged.")
                }
                .note().padding(.top, 10)
            }
        }
    }

    private var guidance: String {
        if pattern.comparable < 2 { return "Check sleep times and sync your WHOOP. Each signal needs 14 earlier nights." }
        if pattern.corroborated { return "Check your sleep times and recent routines. The readings show a change but can’t tell you why." }
        if pattern.shifted > 0 { return "The readings fall short of a combined shift. Compare again after another night." }
        return "Each reading is checked against your own earlier nights."
    }

    private func comparison(_ title: String, _ value: Double?, _ field: Measure) -> some View {
        LabeledContent(title) {
            Text(units.value(value, field, units: true)).monospacedDigit().foregroundStyle(Ink.muted)
        }
    }

    private func missing(_ signal: OvernightPattern.Signal) -> String {
        if signal.latest == nil { return "No usable reading for the selected night" }
        if signal.previous == nil { return "Missing the prior night" }
        if signal.stale { return "Baseline older than 14 days" }
        return "\(signal.count) of 14 prior readings"
    }
}
#endif
