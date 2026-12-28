import Foundation

enum HistoryRange: String, CaseIterable {
    case week = "7D"
    case month = "30D"
    case quarter = "90D"
    case year = "1Y"
    case all = "All"

    func lowerBound(end: Date, calendar: Calendar) -> Date {
        switch self {
        case .week: calendar.date(byAdding: .day, value: -7, to: end) ?? .distantPast
        case .month: calendar.date(byAdding: .day, value: -30, to: end) ?? .distantPast
        case .quarter: calendar.date(byAdding: .day, value: -90, to: end) ?? .distantPast
        case .year: calendar.date(byAdding: .year, value: -1, to: end) ?? .distantPast
        case .all: .distantPast
        }
    }
}

/// Only recorded scores and observed zones contribute to these aggregates.
struct HistoryOverview {
    /// Only the distinction between local receipts and paged history is available
    /// in older timelines. Never guess a specific provider from the workout title.
    enum Source: String, CaseIterable {
        case all = "All sources"
        case local = "Logged here"
        case imported = "Imported history"
    }

    struct Sport {
        var count = 0
        var seconds = 0.0
        var meters = 0.0

        func distance(_ units: Units) -> String? {
            guard meters > 0, meters.isFinite else { return nil }
            return units.distance(meters) + " " + units.distanceUnit
        }
    }
    let workouts: ArraySlice<TrainingSummary>
    let availableSports: [String]
    let recoveryCandidates: ArraySlice<TrainingSummary>
    var sports = [String: Sport]()
    var seconds = 0.0
    var meanStrain: Double?
    var zones = Array(repeating: 0.0, count: 6)
    var days = [Date]()
    var energy = [Date: Double]()

    init(index: TrainingIndex, range: HistoryRange, liftOnly: Bool, query: String, now: Date, calendar: Calendar,
         sport: String? = nil, source: Source = .all) {
        let today = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        let start = range.lowerBound(end: end, calendar: calendar)
        let heatStart = calendar.date(byAdding: .day, value: -91, to: end) ?? today
        let records = index.workouts(from: start, before: end)
        var options = Set(records.lazy.map(\.sport))
        if let sport { options.insert(sport) }
        availableSports = options.sorted()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if liftOnly || !text.isEmpty || sport != nil || source != .all {
            workouts = records.filter { row in
                if liftOnly && !row.isLift { return false }
                if let sport, row.sport != sport { return false }
                if source != .all {
                    let origin: Source = index.imported?[row.id] == nil ? .local : .imported
                    if source != origin { return false }
                }
                return text.isEmpty || row.title.localizedCaseInsensitiveContains(text)
                    || row.sport.localizedCaseInsensitiveContains(text)
            }[...]
        } else {
            workouts = records
        }
        let cutoff = HistoryRange.quarter.lowerBound(end: end, calendar: calendar)
        recoveryCandidates = workouts.prefix { $0.start >= cutoff }
        var score = 0.0
        var count = 0
        for workout in workouts {
            seconds += workout.seconds
            sports[workout.sport, default: Sport()].seconds += workout.seconds
            sports[workout.sport, default: Sport()].count += 1
            if workout.meters.isFinite && workout.meters > 0 {
                sports[workout.sport, default: Sport()].meters += workout.meters
            }
            if let value = workout.strain {
                count += 1
                score += value
            }
            if let split = workout.zones, split.count == zones.count {
                for i in zones.indices where (0...31_536_000).contains(split[i]) { zones[i] += split[i] }
            }
            if start <= heatStart, workout.start >= heatStart, let kcal = workout.energyKcal, kcal >= 0 && kcal.isFinite
            {
                energy[calendar.startOfDay(for: workout.start), default: 0] += kcal
            }
        }
        if count > 0 { meanStrain = score / Double(count) }
        if !energy.isEmpty { days = (0..<91).compactMap { calendar.date(byAdding: .day, value: $0, to: heatStart) } }
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct TrainingHistoryView: View {
        var model: TrainingModel
        @State private var search = ""
        @State private var liftOnly = false
        @State private var selectedZone: Int?
        @State private var sport: String?
        @State private var source = HistoryOverview.Source.all
        @Environment(\.dynamicTypeSize) private var type
        @State private var range = HistoryRange.all
        @Environment(\.calendar) private var calendar

        var body: some View {
            let data = HistoryOverview(
                index: model.index, range: range, liftOnly: liftOnly, query: search, now: .now, calendar: calendar,
                sport: sport, source: source)
            List {
                Section {
                    ChoiceRow("Date range", options: HistoryRange.allCases, selection: $range) { $0.rawValue }
                        .listRowSeparator(.hidden)
                    filters(data.availableSports)
                    if !data.workouts.isEmpty {
                        totals(data).padding(.vertical, 4)
                        if data.days.count == 91 { EnergyGrid(data: data) }
                        DisclosureGroup("Activity breakdown") {
                            breakdown(data)
                            if data.zones.contains(where: { $0 > 0 }) {
                                WorkoutZoneDistribution(times: data.zones, maximum: nil, active: 0,
                                                        selection: $selectedZone, compact: true)
                                    .padding(.vertical, 8)
                            }
                        }
                        if !data.recoveryCandidates.isEmpty {
                            NavigationLink {
                                HistoryRecoveryView(model: model, workouts: data.recoveryCandidates).plainBackButton()
                            } label: {
                                Text("Heart rate recovery")
                            }.accessibilityIdentifier("history.recovery")
                        }
                    }
                }.listRowBackground(Ink.canvas)
                Section {
                    ChoiceRow("Show", options: [false, true], selection: $liftOnly) { $0 ? "Lift" : "All workouts" }
                        .listRowSeparator(.hidden)
                    ForEach(data.workouts) { summary in HistoryButton(model: model, summary: summary) }
                    if data.workouts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("No workouts").font(.title3.weight(.medium))
                            Text(model.index.summaries.isEmpty
                                ? "Completed sessions will appear here." : "Try a different filter or date range.")
                                .font(.subheadline).foregroundStyle(Ink.secondary)
                            if !model.index.summaries.isEmpty {
                                Button("Clear filters") {
                                    range = .all
                                    sport = nil
                                    source = .all
                                    liftOnly = false
                                    search = ""
                                }.buttonStyle(.plain).frame(minHeight: 44)
                            }
                        }.padding(.vertical, 14)
                    }
                }.listRowBackground(Ink.canvas)
            }.listStyle(.plain).trainingCanvas()
                .navigationTitle("History")
                .inlineSearch("Search workouts", text: $search, id: "train.history.search")
        }

        private var layout: AnyLayout {
            type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
        }

        private func filters(_ sports: [String]) -> some View {
            layout {
                filter(sport ?? "All sports", id: "sport") {
                    Picker("Sport", selection: $sport) {
                        Text("All sports").tag(String?.none)
                        ForEach(sports, id: \.self) { name in Text(name).tag(Optional(name)) }
                    }
                }
                if !type.isAccessibilitySize { Spacer(minLength: 8) }
                filter(source.rawValue, id: "source") {
                    Picker("Source", selection: $source) {
                        ForEach(HistoryOverview.Source.allCases, id: \.self) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                }
            }
        }

        private func totals(_ data: HistoryOverview) -> some View {
            ReadingRow {
                Reading(data.workouts.count.formatted(), data.workouts.count == 1 ? "Workout" : "Workouts")
                Reading((data.seconds / 60).formatted(.number.precision(.fractionLength(0))), "Minutes")
                Reading(data.meanStrain.map(model.units.strain) ?? "—", "Avg. strain",
                        tint: data.meanStrain == nil ? Ink.secondary : Ink.zones[2])
            }
        }

        private func breakdown(_ data: HistoryOverview) -> some View {
            ForEach(data.sports.keys.sorted(), id: \.self) { name in
                if let sport = data.sports[name] {
                    layout {
                        Text(name).font(.body.weight(.medium))
                        if !type.isAccessibilitySize { Spacer(minLength: 6) }
                        VStack(alignment: type.isAccessibilitySize ? .leading : .trailing, spacing: 3) {
                            let count = sport.count == 1 ? "1 workout" : "\(sport.count) workouts"
                            Text("\(count) · \(Units.clock(sport.seconds))")
                            if let distance = sport.distance(model.units) {
                                Text(distance).foregroundStyle(Ink.secondary)
                            }
                        }.monospacedDigit()
                    }.font(.subheadline).accessibilityElement(children: .combine)
                }
            }
        }

        private func filter<Options: View>(_ name: String, id: String, @ViewBuilder options: () -> Options) -> some View {
            Menu(content: options) {
                HStack(spacing: 5) {
                    Text(name).font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.down").font(.caption2)
                }.frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Filter by " + id)
            .accessibilityValue(name)
            .accessibilityIdentifier("history.filter." + id)
        }
    }

    private struct EnergyGrid: View {
        let data: HistoryOverview
        var body: some View {
            let highest = data.energy.values.max() ?? 0
            VStack(alignment: .leading, spacing: 10) {
                Kicker("Active calories · 13 weeks").accessibilityAddTraits(.isHeader)
                Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                    ForEach(0..<7, id: \.self) { row in
                        GridRow {
                            Text(data.days[row].formatted(.dateTime.weekday(.narrow))).font(.caption2)
                                .foregroundStyle(Ink.secondary).accessibilityHidden(true)
                            ForEach(0..<13, id: \.self) { column in
                                let day = data.days[column * 7 + row]
                                let value = data.energy[day]
                                RoundedRectangle(cornerRadius: 3)
                                    .fill(value.map { Ink.zones[1].opacity(0.23 + 0.77 * $0 / max(1, highest)) }
                                          ?? Color(white: 0.12))
                                    .aspectRatio(1, contentMode: .fit)
                                    .accessibilityLabel(day.formatted(.dateTime.month().day()))
                                    .accessibilityValue(
                                        value.map { "\($0.formatted(.number.precision(.fractionLength(0)))) kcal" }
                                            ?? "No reading")
                            }
                        }
                    }
                }
                HStack {
                    Text(data.days[0].formatted(.dateTime.month().day()))
                    Spacer()
                    Text("Peak \(highest.formatted(.number.precision(.fractionLength(0)))) kcal")
                    Spacer()
                    Text(data.days[90].formatted(.dateTime.month().day()))
                }.font(.caption).foregroundStyle(Ink.secondary)
            }.padding(.vertical, 8)
        }
    }
#endif
