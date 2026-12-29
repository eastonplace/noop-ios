#if os(iOS)
import Charts
import SwiftUI
import NOOPLogic
import NOOPPipeline

@MainActor
public struct InsightsView: View {
    let session: SourceSession
    let date: Date
    let units: DisplayUnits
    let preferences: Personalization?
    let fitnessOnly: Bool
    let onProfile: (@MainActor () -> Void)?
    let onJournal: (@MainActor () -> Void)?

    public init(session: SourceSession, date: Date, units: DisplayUnits, preferences: Personalization? = nil,
                fitnessOnly: Bool = false, onProfile: (@MainActor () -> Void)? = nil, onJournal: (@MainActor () -> Void)? = nil) {
        self.session = session
        self.date = date
        self.units = units
        self.preferences = preferences
        self.fitnessOnly = fitnessOnly
        self.onProfile = onProfile
        self.onJournal = onJournal
    }

    public var body: some View {
        InsightsContent(session: session, date: date, units: units, preferences: preferences,
                        fitnessOnly: fitnessOnly, onProfile: onProfile, onJournal: onJournal)
            .id("\(ObjectIdentifier(session.store)).\(session.id).\(session.token.generation).\(DayClock().key(date))"
                + ".\(TimeZone.current.identifier).\(preferences?.baselineReset?.timeIntervalSince1970 ?? 0)")
            .navigationTitle(fitnessOnly ? "Fitness age & VO₂ max" : "Insights")
            .navigationBarTitleDisplayMode(.inline)
            .background(Ink.background.ignoresSafeArea())
            .toolbarBackground(Ink.background, for: .navigationBar)
            .preferredColorScheme(.dark)
            .tint(Color.white)
    }
}

private struct InsightsContent: View {
    let session: SourceSession
    let date: Date
    let units: DisplayUnits
    let preferences: Personalization?
    let fitnessOnly: Bool
    let onProfile: (@MainActor () -> Void)?
    let onJournal: (@MainActor () -> Void)?
    @State private var snapshot: InsightSnapshot?
    @State private var fitness: FitnessHistory?
    @State private var failed = false
    @State private var token = UUID()

    var body: some View {
        Group {
            if let fitness {
                FitnessView(history: fitness, units: units, profile: preferences, onProfile: onProfile)
            } else if let data = snapshot {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        WeekExplorer(data: data, units: units)
                        RecoveryExplorer(data: data, units: units)
                        NightlySignals(data: data, units: units)
                        recovery(data)
                        patterns(data)
                        if let onJournal {
                            Button(action: onJournal) {
                                DetailLabel("Journal insights", "Compare days with and without a habit")
                                    .panel()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                }
                .noopRefresh { await load() }
            } else if failed {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Couldn’t load insights").font(.title3.weight(.medium))
                    Text("Check the active WHOOP and try again.").note()
                    Button("Try again") { Task { await load() } }.frame(minHeight: 44)
                }.padding(20)
            } else {
                ProgressView("Reading history").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task { if snapshot == nil && fitness == nil { await load() } }
    }

    private func load() async {
        let request = UUID()
        failed = false
        token = request
        do {
            if fitnessOnly {
                let data = try await FitnessHistory.read(session, through: date, clock: DayClock())
                guard request == token, !Task.isCancelled else { return }
                fitness = data
            } else {
                let data = try await InsightReader.load(session, through: date, clock: DayClock(),
                                                        reset: preferences?.baselineReset)
                guard request == token, !Task.isCancelled else { return }
                snapshot = data
            }
        } catch {
            if request == token, !Task.isCancelled { failed = true; snapshot = nil }
        }
    }

    private func recovery(_ data: InsightSnapshot) -> some View {
        let hrv = data.current.value(.hrv).map { units.value($0, .hrv, units: true) } ?? "Waiting for a full night"
        let need = data.current.value(.sleepNeed)
        let forecast = need.flatMap { data.recovery(after: $0) }.map {
            "\(number($0.lower, 0))–\(number($0.upper, 0))% estimated with \(Language.duration(minutes: need)) of sleep"
        }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 11) {
                if let pattern = data.overnight {
                    PatternRow(pattern: pattern, session: session, units: units, journal: onJournal != nil)
                    Divider()
                }
                NavigationLink {
                    VariationView(data: data, units: units).plainBackButton()
                } label: { DetailLabel("Heart rate variability", hrv) }
                Divider()
                NavigationLink {
                    ForecastView(data: data, units: units).plainBackButton()
                } label: {
                    DetailLabel("Recovery forecast", forecast ?? "Building your baseline")
                }
            }
            .panel()
        }
    }

    private func patterns(_ data: InsightSnapshot) -> some View {
        let age = data.days.last(where: { $0.estimatedAge != nil })?.estimatedAge.map { number($0,0) + " years · latest estimate" }
        let body = data.days.last(where: { $0.value(.weight) != nil })
        let weight = body.map { units.value($0.value(.weight), .weight, units: true)
            + " · " + $0.date.formatted(.dateTime.month(.abbreviated).day().year()) }
        return VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 11) {
                NavigationLink {
                    LoadView(data: data, units: units).plainBackButton()
                } label: {
                    LoadPreview(series: data.trainingSeries, units: units)
                }.accessibilityIdentifier("insights.load")
                Divider()
                NavigationLink {
                    SportRecoveryView(session: session, data: data, units: units).plainBackButton()
                } label: {
                    DetailLabel("Recovery by sport", "Next-day scores and daily strain")
                }
                .accessibilityIdentifier("insights.sports")
                Divider()
                NavigationLink {
                    FitnessView(history: FitnessHistory(days: data.days, clock: data.clock), units: units,
                                profile: preferences, onProfile: onProfile).plainBackButton()
                } label: { DetailLabel("Fitness age", age ?? "Fitness age and VO₂ max inputs") }
                Divider()
                NavigationLink {
                    ClockView(data: data, session: session).plainBackButton()
                } label: { DetailLabel("Body clock", "Compare sleep with your daily rhythm") }
                Divider()
                NavigationLink {
                    BodyView(data: data, session: session, units: units, profile: preferences) { next in
                        snapshot = next
                    }.plainBackButton()
                } label: { DetailLabel("Body measurements", weight ?? "Weight, waist and composition") }
            }
            .panel()
        }
    }
}

struct WeeklyView: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @State var field: Measure
    var body: some View {
        DetailPage(title: "Weekly review") {
            Text("Week ending \(data.current.date, format: .dateTime.month().day().year())").note()
            TrendPanel(field, units: units, days: Array(data.days.suffix(14))).id(field)
            VStack(alignment: .leading, spacing: 14) {
                Text("This week vs. last week").font(.subheadline.weight(.medium))
                ForEach(data.pairs) { pair in
                    Button {
                        field = pair.field
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                if pair.field == field {
                                    Image(systemName: "checkmark").font(.caption.weight(.medium)).accessibilityHidden(true)
                                }
                                Reading(pair.field.label, units.value(pair.mean, pair.field, units: true),
                                        pair.field == field ? Ink.tint(field) : .white)
                            }
                            HStack {
                                Text("\(pair.week.count) days vs. \(pair.prior.count)")
                                Spacer()
                                if let change = pair.change {
                                    if pair.field == .recovery { Text(number(change, 1, signed: true) + " pts") }
                                    else { Text(units.value(change, pair.field, signed: true, units: true)) }
                                }
                            }
                            .font(.caption).foregroundStyle(Ink.muted)
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(pair.field == field ? .isSelected : [])
                    Divider()
                }
                Text("Each week covers seven calendar days ending on the selected day or seven days earlier. Changes need four measured days in both weeks.").note()
            }
            .panel()
            if data.pairs.contains(where: { $0.mean != nil }) {
                ShareLink(item: data.reviewText(units: units)) {
                    Label("Share weekly averages", systemImage: "square.and.arrow.up")
                        .font(.body.weight(.medium)).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
            }
        }
    }
}
#endif
