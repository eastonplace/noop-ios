import SwiftUI
import NOOPJournal
import NOOPInsights
import NOOPLogic
import NOOPPipeline
import NOOPStorage

enum TrendData {
    static let groups: [(title: String, metrics: [Measure])] = [
        ("Overview", [.recovery, .strain, .sleep, .trainingLoad]),
        ("Vitals", [.hrv, .restingHR, .stress, .respiratoryRate, .oxygen, .temperature]),
        ("Sleep", [.sleepMinutes, .sleepNeed, .sleepDebt, .efficiency, .deep, .rem]),
        ("Activity & journal", [.steps, .energy, .weight, .hydration, .caffeine, .mood])
    ]

    static func period(_ days: Int) -> String {
        days == 365 ? "1Y" : days == 180 ? "6M" : "\(days)D"
    }

    private static let journal: Set<Measure> = [.hydration, .mood, .caffeine]

    static func points(for measure: Measure, end: Date, length: Int, clock: DayClock,
                       session: SourceSession) async throws -> SignalSeries {
        let start = clock.shifted(end, by: 1-length)
        if journal.contains(measure) {
            return try await JournalQuestions.series(measure, end: end, length: length, clock: clock, session: session)
        }
        return try await session.series(measure, from: start, until: clock.shifted(end, by: 1), clock: clock)
    }

    /// Read both daily measures from one snapshot. Journal entries use wake
    /// dates and heart rate uses individual samples, so keep their own loaders.
    static func points(for measure: Measure, comparing other: Measure?, end: Date, length: Int,
                       clock: DayClock, session: SourceSession) async throws -> (SignalSeries, SignalSeries?) {
        if let other, measure != .heartRate, other != .heartRate,
           !journal.contains(measure), !journal.contains(other) {
            let start = clock.shifted(end, by: 1 - length)
            let stress = measure == .stress || other == .stress
            let rows: [DaySummary]
            if measure == .trainingLoad || other == .trainingLoad {
                rows = try await session.trainingLoadDays(from: start, through: end, clock: clock, displayStress: stress).days
            } else {
                rows = try await session.store.days(from: clock.key(start), through: clock.key(end),
                                                     source: session.id, displayStress: stress)
            }
            try await session.check()
            return (SourceSession.series(measure, days: rows, clock: clock),
                    SourceSession.series(other, days: rows, clock: clock))
        }
        let primary = try await points(for: measure, end: end, length: length, clock: clock, session: session)
        guard let other else { return (primary, nil) }
        let secondary = try await points(for: other, end: end, length: length, clock: clock, session: session)
        return (primary, secondary)
    }
}

/// Keep animation inside the control. The chart, calendar and any in-flight
/// query update immediately, independent of the underline.
struct TrendRangeTabs<Value: Hashable>: View {
    let values: [Value]
    let selection: Value
    let label: (Value) -> String
    let spoken: (Value) -> String
    let select: (Value) -> Void
    @Namespace private var underline
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(values, id: \.self) { value in
                let active = value == selection
                Button {
                    if !active { select(value) }
                } label: {
                    Text(label(value))
                        .font(.subheadline.weight(active ? .medium : .regular))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                        .foregroundStyle(active ? Color.white : Palette.soft)
                        .padding(.horizontal, 3)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if active {
                                Rectangle().fill(.white).frame(height: 2)
                                    .matchedGeometryEffect(id: "range", in: underline)
                                    .transition(.identity)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(minWidth: 44, maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(spoken(value)))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: selection)
        .accessibilityElement(children: .contain)
    }
}

private struct TrendRowBounds: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = nextValue() ?? value
    }
}

private extension Measure {
    var pickerLabel: String { self == .sleep ? "Sleep score" : label }
}

private enum TrendPicker { case measure, compare }

struct TrendsView: View {
    @Environment(Hub.self) private var hub
    @State private var other: Measure?
    @State private var picker: TrendPicker?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type
    @AccessibilityFocusState private var focus: TrendPicker?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                DayHeader(tab: .trends)
                FlexibleRow(spacing: 6) {
                    HStack(spacing: 1) {
                        Button { picker == .measure ? dismiss() : toggle(.measure) } label: {
                            HStack(spacing: 8) {
                                mark(hub.trend)
                                Text(hub.trend.pickerLabel).lineLimit(type.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.86)
                                Image(systemName: picker == .measure ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.medium)).foregroundStyle(Palette.soft)
                            }
                            .font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(picker == .measure ? "Close menu" : hub.trend.pickerLabel)
                        .accessibilityHint(picker == .measure ? "Return to the chart" : "Choose a measure")
                        .accessibilityIdentifier(picker == .measure ? "trends.dismiss" : "trends.measure").accessibilityFocused($focus, equals: .measure)
                        if picker == nil {
                            Button { hub.panel = .measure(hub.trend) } label: {
                                Image(systemName: "info.circle").font(.subheadline)
                                    .foregroundStyle(Palette.soft).frame(width: 44, height: 44).contentShape(Rectangle())
                            }.accessibilityLabel("About \(hub.trend.label.lowercased())")
                                .accessibilityIdentifier("trends.about")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button { picker == .compare ? dismiss() : toggle(.compare) } label: {
                        HStack(spacing: 6) {
                            if let other {
                                mark(other)
                            } else if picker != .compare {
                                Image(systemName: "plus").font(.footnote)
                            }
                            Text(other?.pickerLabel ?? "Compare")
                                .lineLimit(type.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.86)
                            if other != nil || picker == .compare {
                                Image(systemName: picker == .compare ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.medium)).foregroundStyle(Palette.soft)
                            }
                        }
                        .foregroundStyle(other == nil ? Palette.soft : Palette.ink)
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(picker == .compare ? "Close comparison menu" : "Compare").accessibilityValue(other?.pickerLabel ?? "None")
                    .accessibilityIdentifier(picker == .compare ? "trends.dismiss" : "trends.compare").accessibilityFocused($focus, equals: .compare)
                }
                .buttonStyle(.plain)
                .anchorPreference(key: TrendRowBounds.self, value: .bounds) { $0 }
                VStack(spacing: 0) {
                    TrendRangeTabs(values: [7, 30, 90, 180, 365], selection: hub.trendDays,
                        label: TrendData.period,
                        spoken: { $0 == 365 ? "1 year" : $0 == 180 ? "6 months" : "\($0) days" },
                        select: { hub.trendDays = $0 })
                        .accessibilityIdentifier("trends.range")
                    TrendsGraph(metric: hub.trend, count: hub.trendDays, compare: other)
                }
                .accessibilityHidden(picker != nil)
                TrendShortcuts().accessibilityHidden(picker != nil)
            }.padding(.horizontal, 16).padding(.bottom, 28)
        }
        .customScroll()
        .pullToUpdate(.trends)
        .accessibilityIdentifier("trends.screen")
        .scrollDisabled(picker != nil)
        .overlayPreferenceValue(TrendRowBounds.self) { anchor in
            if let picker, let anchor {
                GeometryReader { proxy in
                    let row = proxy[anchor]
                    let top = min(max(0, row.maxY), max(0, proxy.size.height - 160))
                    dropdown(picker, width: row.width)
                        .frame(width: proxy.size.width, height: max(0, proxy.size.height - top), alignment: .top)
                        .background(Palette.canvas)
                        .offset(y: top)
                }
                .transition(.opacity)
            }
        }
        .onChange(of: picker != nil && (hub.tab != .trends || hub.panel != nil || hub.changingSource)) { _, hidden in
            if hidden { picker = nil }
        }
        .onChange(of: hub.preferences.value.features) { _, features in
            if let other, !features.includes(other) { self.other = nil }
        }
        .onChange(of: hub.trend) { _, new in if other == new { other = nil } }
        .toolbar(.hidden, for: .navigationBar)
    }
    private func toggle(_ target: TrendPicker) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.13)) {
            picker = picker == target ? nil : target
        }
    }

    private func dismiss() {
        guard let picker else { return }
        toggle(picker)
        focus = picker
    }

    private func dropdown(_ target: TrendPicker, width: CGFloat) -> some View {
        let selected = target == .measure ? hub.trend : other
        let dual = type < .xxLarge && width >= 330
        let columns = Array(repeating: GridItem(.flexible(), spacing: 16, alignment: .leading), count: dual ? 2 : 1)
        return ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if target == .compare && other != nil {
                    Button { other = nil; dismiss() } label: {
                        Text("Clear comparison")
                            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.accessibilityIdentifier("trends.clear")
                }
                ForEach(TrendData.groups, id: \.title) { group in
                    Hairline()
                    let title = group.title == "Activity & journal" && !hub.preferences.value.features.journal ? "Activity" : group.title
                    Text(group.title == TrendData.groups.first?.title && target == .compare ? "Compare with" : title)
                        .font(.caption.weight(.medium)).foregroundStyle(Palette.soft).padding(.top, 10)
                        .accessibilityAddTraits(.isHeader)
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 0) {
                        ForEach(group.metrics.filter(hub.preferences.value.features.includes)) { metric in
                            if target == .measure || metric != hub.trend {
                                option(metric, target: target, selected: selected == metric)
                            }
                        }
                    }.padding(.vertical, 3)
                }
            }.padding(.horizontal, 16).padding(.bottom, 10)
        }
        .scrollBounceBehavior(.basedOnSize)
        .buttonStyle(.plain)
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { dismiss() }
    }

    private func mark(_ metric: Measure) -> some View {
        MeasureMark(metric: metric)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .foregroundStyle(metric == .recovery ? Palette.recovery(hub.dashboard.summary?.read(.recovery)) : metric.tint)
    }

    private func option(_ metric: Measure, target: TrendPicker, selected: Bool) -> some View {
        Button {
            if target == .measure {
                if other == metric { other = nil }
                hub.trend = metric
            } else {
                other = metric
            }
            dismiss()
        } label: {
            HStack(spacing: 8) {
                mark(metric)
                Text(metric.pickerLabel).fontWeight(selected ? .medium : .regular)
                    .lineLimit(type.isAccessibilitySize ? nil : 2).minimumScaleFactor(0.86)
                if selected { Image(systemName: "checkmark").font(.footnote.weight(.medium)).accessibilityHidden(true) }
            }
            .font(.body).padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .accessibilityLabel(metric.pickerLabel).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("trends.option.\(metric.rawValue)")
    }
}

struct TrendNotice: View {
    let title: String
    let detail: String
    var retry: (() -> Void)? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true)
            if let retry {
                Button("Try again", action: retry).buttonStyle(PrimaryStyle(compact: true))
                    .frame(minHeight: 44)
            }
        }.sectionRule(22)
    }
}

struct TrendsGraph: View {
    @Environment(Hub.self) private var hub
    let metric: Measure
    let count: Int
    var compare: Measure?
    var showHistory = true
    @State private var fetched: Plot?
    @State private var failed: Query?
    @State private var raw = false

    private struct Plot {
        let query: Query
        let primary: SignalSeries
        let secondary: SignalSeries?
    }

    /// Paint the seven- and thirty-day charts in the first layout. Never
    /// mount a spinner or start a task for data already loaded with Today.
    private func plot(_ key: Query) -> Plot? {
        if fetched?.query == key { return fetched }
        guard let page = hub.dashboard.page,
              let first = page.recentSeries(key.key, endingOn: key.day, length: key.count, clock: hub.clock) else { return nil }
        var second: SignalSeries?
        if let compare = key.compare {
            guard let series = page.recentSeries(compare, endingOn: key.day, length: key.count, clock: hub.clock)
                else { return nil }
            second = series
        }
        return Plot(query: key, primary: first, secondary: second)
    }

    struct Query: Equatable, Sendable {
        let key: Measure
        let compare: Measure?
        let count: Int
        let day: Date
        let revision: Int
        let token: SourceToken?
        let store: ObjectIdentifier?
        let zone: TimeZone

        func canDisplay(whileRefreshing next: Self) -> Bool {
            token != nil && store != nil && token == next.token && store == next.store &&
                day == next.day && zone == next.zone && key == next.key &&
                compare == next.compare && count == next.count
        }
    }

    private var query: Query {
        Query(key: metric, compare: compare, count: count, day: hub.dashboard.day,
              revision: hub.dashboard.revision, token: hub.source?.token,
              store: hub.source.map { ObjectIdentifier($0.store) }, zone: hub.clock.calendar.timeZone)
    }

    var body: some View {
        let key = query
        let day = key.day
        let from = hub.clock.shifted(day, by: 1 - count)
        // A refresh still needs a new read, even when the last plot can stay on screen.
        let current = hub.changingSource ? nil : plot(key)
        let retained = !hub.changingSource && failed != key && fetched?.query.canDisplay(whileRefreshing: key) == true
        let chart = current ?? (retained ? fetched : nil)
        let points = chart?.primary ?? SignalSeries([])
        VStack(alignment: .leading, spacing: 16) {
            if !hub.changingSource, metric == .temperature,
               let summary = hub.dashboard.summary, summary.day == hub.clock.key(day),
               let reading = summary.legacySkinTemperature(units: hub.units) {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Imported wrist temperature", value: reading).font(.body.weight(.medium))
                    Text("\(day, format: .dateTime.month(.abbreviated).day().year()) · Absolute reading. The chart shows changes from baseline only.")
                        .font(.caption).foregroundStyle(Palette.soft)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("trends.importedTemperature")
            }
            if hub.changingSource || (chart == nil && failed != key) {
                ReadProgress("Reading \(metric.label.lowercased()) history")
                    .font(.subheadline).foregroundStyle(Palette.soft)
                    .frame(maxWidth: .infinity, minHeight: 260).sectionRule(0)
            } else if failed == key {
                TrendNotice(title: "Chart unavailable", detail: "Couldn’t load this period.") { failed = nil }
            } else if metric == .stress && points.isEmpty {
                // An upgraded day can have usable hours without a saved daily score.
                // Keep the two scales distinct and never plot an hour as a day.
                if showHistory {
                    if compare == nil && !hub.dashboard.hourlyStress.isEmpty {
                        StressChart(showDate: true)
                        Text("No daily scores were saved for this period. Showing hourly estimates for the selected day.")
                            .font(.footnote).foregroundStyle(Palette.soft)
                    } else {
                        TrendNotice(title: "No daily stress scores", detail: "Try a longer period or choose another end date.")
                    }
                }
            } else if points.isEmpty {
                let title = metric == .temperature ? "No temperature deviations saved" : "No \(metric.label.lowercased()) readings"
                let detail = metric == .temperature ? "The chart needs a saved change from your baseline."
                    : "No values were saved in this range."
                let action = !showHistory ? "Explore other dates in Trends." :
                    count == 365 ? "Choose a different end date." : "Choose a longer period or a different end date."
                TrendNotice(title: title, detail: detail + " " + action)
            } else {
                if metric == .stress && !showHistory {
                    Text("Daily stress").font(.body.weight(.medium)).sectionRule()
                }
                TrendChart(metric: metric, count: count, compare: compare, showHistory: showHistory,
                           points: points, secondary: chart?.secondary, from: from, day: day)
                if let compare, let secondary = chart?.secondary, !secondary.isEmpty {
                    PairedDaysView(first: metric, second: compare, primary: points, secondary: secondary,
                                   from: from, through: day, clock: hub.clock, units: hub.units)
                }
                if showHistory {
                    if compare == nil, current != nil, metric != .heartRate {
                        TrendReviewPanel(query: key, points: points)
                    }
                    CalendarMap(metric: metric, series: points, from: from, through: day, showList: { raw = true })
                        .id(from...day)
                }
            }
        }
        .background {
            if !hub.changingSource && current == nil && failed != key {
                VisibleTask(tab: showHistory ? .trends : nil, id: key) {
                    guard let session = hub.source, session.token == key.token,
                          ObjectIdentifier(session.store) == key.store else { return }
                    do {
                        let (points, next) = try await TrendData.points(for: key.key, comparing: key.compare,
                            end: key.day, length: key.count, clock: DayClock(key.zone), session: session)
                        try Task.checkCancellation()
                        guard !hub.changingSource, query == key, hub.source?.store === session.store else { return }
                        fetched = Plot(query: key, primary: points, secondary: next)
                    } catch {
                        guard !Task.isCancelled, !hub.changingSource, query == key else { return }
                        fetched = nil
                        failed = key
                    }
                }
            }
        }
        .onChange(of: key) { previous, next in
            failed = nil
            if !previous.canDisplay(whileRefreshing: next) { raw = false }
        }
        .onChange(of: points.isEmpty) { _, empty in if empty { raw = false } }
        .sheet(isPresented: $raw) {
            NavigationStack {
                SettingsList {
                    ForEach(points.points.reversed(), id: \.at) { p in
                        LabeledContent {
                            Text(hub.units.value(p.value, metric, units: true))
                                .monospacedDigit().foregroundStyle(metric.color(for: p.value))
                        } label: {
                            Text(p.at, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day().year())
                        }
                    }
                }
                .navigationTitle(metric.label).toolbar { CloseButton() }
            }.preferredColorScheme(.dark)
        }
    }
}

/// Scrubbing should never invalidate the calendar or restart a history query.
private struct TrendChart: View {
    @Environment(Hub.self) private var hub
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let metric: Measure
    let count: Int
    let compare: Measure?
    let showHistory: Bool
    let points: SignalSeries
    let secondary: SignalSeries?
    let from, day: Date
    @State private var cursor: SignalPoint?

    var body: some View {
        let focus = points.retained(cursor) ?? points.last
        let units = hub.units
        let color = metric.color(for: focus?.value)
        let other = secondary?.reading(on: focus?.at ?? day, calendar: hub.clock.calendar)
        let lineColor = metric.color(for: points.last?.value)
        let paired = compare.flatMap { key in secondary.map { (key, $0) } }
        let showBars = hub.preferences.value.useBars || (metric == .stress && !showHistory)
        return VStack(alignment: .leading, spacing: 14) {
            FlexibleRow(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    if let date = focus?.at {
                        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).month(.abbreviated).day()
                        Text(date, format: hub.clock.calendar.isDate(date, equalTo: .now, toGranularity: .year)
                             ? style : style.year()).captionLabel()
                    } else {
                        Text("Latest").captionLabel()
                    }
                    if compare == nil { Reading(metric: metric, value: focus?.value, size: 38) }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if cursor != nil {
                        Button { cursor = nil } label: {
                            Text("Latest").font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                        }
                            .accessibilityIdentifier("trends.latest")
                    } else if let delta = delta(focus, points: points) {
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(delta.amount).font(.subheadline.weight(.medium)).foregroundStyle(color).monospacedDigit()
                            Text(delta.context).captionLabel()
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if showHistory {
                        Button { hub.preferences.value.useBars.toggle() } label: {
                            Image(systemName: showBars ? "chart.xyaxis.line" : "chart.bar")
                                .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: showBars)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .accessibilityLabel(showBars ? "Show line" : "Show bars")
                        .accessibilityIdentifier("trends.style").tint(Palette.soft)
                    }
                }
            }
            if let compare {
                FlexibleRow {
                    comparedValue(metric, point: focus, tint: lineColor, dashed: false)
                    comparedValue(compare, point: other, tint: SignalPlot.comparisonTint(compare, over: lineColor), dashed: true)
                }
            }
            SignalPlot(metric: metric, data: points, span: from...day, range: scale(for: points, bars: showBars),
                       compare: paired, height: showHistory ? 174 : 140, bars: showBars, tickCount: 4, selection: $cursor)
            if compare != nil {
                Text(secondary?.isEmpty == true ? "No comparison values in this range." :
                    "Each measure has its own scale. Drag to compare the same day.")
                    .captionLabel()
                SurfaceTitle("\(metric.pickerLabel) · \(count) days").sectionRule(12)
            }
            FlexibleRow {
                Stat(title: "Low", value: units.value(points.low, metric, units: true))
                Stat(title: "Average", value: units.value(points.mean, metric, units: true))
                Stat(title: "High", value: units.value(points.high, metric, units: true))
            }
            if points.points.count < count {
                Text("\(points.points.count) of \(count) days with readings").captionLabel()
            }
        }
        .padding(.top, showHistory ? 14 : 0)
        .overlay(alignment: .top) { if showHistory { Hairline() } }
    }

    private func comparedValue(_ field: Measure, point: SignalPoint?, tint: Color, dashed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Path { path in
                    path.move(to: .zero)
                    path.addLine(to: CGPoint(x: 21, y: 0))
                }
                .stroke(tint, style: .init(lineWidth: 1.75, lineCap: .round, dash: dashed ? [4, 4] : []))
                .frame(width: 21, height: 1).accessibilityHidden(true)
                Text(field.pickerLabel).captionLabel()
            }
            if let point {
                Reading(metric: field, value: point.value, size: 27)
            } else {
                Text("No reading").font(.subheadline).foregroundStyle(Palette.soft)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func scale(for series: SignalSeries, bars: Bool) -> ClosedRange<Double>? {
        if metric == .stress, let low = series.low, let high = series.high, low >= 0, high <= 3 { return 0...3 }
        guard bars, let low = series.low, let high = series.high else { return nil }
        let bottom = min(0, low * 1.08)
        return bottom...max(bottom == 0 ? 1 : 0, high * 1.08)
    }

    private func delta(_ point: SignalPoint?, points: SignalSeries) -> (amount: String, context: String)? {
        guard let mean = points.mean, let point, points.points.count > 1 else { return nil }
        let difference = point.value - mean
        let units = hub.units
        let precision = units.precision(for: metric)
        let halfUnit = 0.5 / pow(10.0, Double(precision))
        let period = TrendData.period(count)
        let context = compare == nil ? period : "\(period) \(metric.pickerLabel)"
        if abs(units.converted(difference, metric)) < halfUnit { return ("At average", context) }
        let score = metric.unit == "%" || metric == .strain || metric == .trainingLoad
        var label = units.value(difference, metric, signed: true, units: !score)
        if score { label += " pts" }
        return (label, "vs \(context) avg")
    }
}

private struct CalendarMap: View {
    @Environment(Hub.self) private var hub
    @Environment(\.calendar) private var local
    @Environment(\.locale) private var locale
    let metric: Measure
    let series: SignalSeries
    let from: Date
    let through: Date
    let showList: () -> Void
    @State private var page = 0

    // At local midnight, Foundation's day ordinal can jump across a DST change.
    // Number the local date in GMT, but keep readings and taps in the source zone.
    private static let gmt: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private func civilID(_ date: Date, in calendar: Calendar) -> Int {
        let fields = calendar.dateComponents([.year, .month, .day], from: date)
        guard let day = Self.gmt.date(from: fields) else { return 0 }
        return Self.gmt.ordinality(of: .day, in: .era, for: day) ?? 0
    }

    var body: some View {
        let clock = hub.clock
        let calendar = clock.calendar
        let slice = CalendarSlice(from: self.from, through: self.through, page: page, clock: clock)
        let from = slice.start, through = slice.end
        let first = civilID(from, in: calendar)
        let last = max(first, civilID(through, in: calendar))
        let prefix = (calendar.component(.weekday, from: from) - local.firstWeekday + 7) % 7
        let labels = local.veryShortWeekdaySymbols
        let spoken = Date.FormatStyle(date: .complete, time: .omitted, locale: locale,
                                      calendar: calendar, timeZone: calendar.timeZone)
        let short = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        VStack(alignment: .leading, spacing: 12) {
            FlexibleRow(spacing: 5) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Calendar").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Text("\(from, format: short) – \(through, format: short)").captionLabel()
                        .accessibilityIdentifier("trends.calendar.interval")
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 4) {
                    if slice.earlier || slice.offset > 0 {
                        Button { page = slice.offset + 1 } label: {
                            Image(systemName: "chevron.left").font(.subheadline).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.disabled(!slice.earlier).accessibilityLabel("Earlier dates").accessibilityIdentifier("trends.calendar.previous")
                        Button { page = slice.offset - 1 } label: {
                            Image(systemName: "chevron.right").font(.subheadline).frame(width: 44, height: 44).contentShape(Rectangle())
                        }.disabled(slice.offset == 0).accessibilityLabel("Later dates").accessibilityIdentifier("trends.calendar.next")
                    }
                    Button(action: showList) {
                        Image(systemName: "list.bullet").frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("List readings for selected range")
                    .accessibilityIdentifier("trends.readings")
                }
            }
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        Text(labels[(column + local.firstWeekday - 1) % 7]).captionLabel()
                            .frame(minWidth: 44, maxWidth: .infinity)
                    }
                }
                .accessibilityHidden(true) // Every date announces its full weekday.
                // The visible range is capped at 35 dates. A lazy grid removed
                // offscreen dates from VoiceOver until the user scrolled.
                let weeks = (prefix + last - first + 7) / 7
                VStack(spacing: 2) {
                    ForEach(0..<weeks, id: \.self) { row in
                        let weekStart = first - prefix + 7 * row
                        HStack(spacing: 0) {
                            ForEach(weekStart..<(weekStart + 7), id: \.self) { day in
                                if day >= first && day <= last {
                                    CalendarDayCell(metric: metric, series: series, clock: clock, spoken: spoken,
                                                    through: through, offset: day - last, index: day - first)
                                } else {
                                    Color.clear.frame(height: 1).accessibilityHidden(true)
                                }
                            }
                        }
                    }
                }
            }
        }.sectionRule()
    }
}

private struct CalendarDayCell: View {
    @Environment(Hub.self) private var hub
    let metric: Measure
    let series: SignalSeries
    let clock: DayClock
    let spoken: Date.FormatStyle
    let through: Date
    let offset: Int
    let index: Int

    var body: some View {
        let calendar = clock.calendar
        let date = offset == 0 ? through : clock.shifted(through, by: offset)
        let value = series.reading(on: date, calendar: calendar)?.value
        let band = metric == .recovery ? RecoveryBand(value) : nil
        let selected = calendar.isDate(date, inSameDayAs: hub.dashboard.day)
        let amount = value == nil ? "No reading" : hub.units.value(value, metric, units: true)
        let description = amount + (band.map { ", \($0.rawValue) recovery" } ?? "")
        Button {
            hub.select(date)
            hub.tab = metric == .sleep || metric.isDuration ? .sleep : .today
        } label: {
            VStack(spacing: 2) {
                Text("\(calendar.component(.day, from: date))")
                    .font(.subheadline.weight(selected ? .medium : .regular))
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
                    .foregroundStyle(selected ? Palette.canvas : value == nil ? Palette.faint : Palette.ink)
                    .frame(width: 30, height: 30)
                    .background(selected ? .white : .clear, in: Circle())
                if metric == .recovery {
                    // Match the displayed score. Zero has an empty track, missing days have none.
                    let percent = RecoveryBand.percent(value) ?? 0
                    Capsule().fill(Palette.raised)
                        .frame(width: 26, height: 4)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Palette.recovery(value))
                                .frame(width: 26 * CGFloat(percent) / 100, height: 4)
                        }
                        .opacity(band == nil ? 0 : 1)
                } else {
                    Capsule().fill(Palette.raised)
                        .frame(width: 24, height: 3)
                        .overlay(alignment: .leading) {
                            Capsule().fill(metric.tint).frame(width: max(2, 24 * fraction(for: value)))
                        }
                        .opacity(value == nil ? 0 : 1)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("\(date, format: spoken), \(description)"))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint("Opens this day")
        .accessibilityIdentifier("calendar.day.\(index)")
    }

    private func fraction(for value: Double?) -> CGFloat {
        guard let value, let low = series.low, let high = series.high else { return 0 }
        if metric == .sleep { return min(1, max(0, value / 100)) }
        if metric == .strain { return min(1, max(0, value / 21)) }
        return high == low ? 1 : (value - low) / (high - low)
    }
}

private struct TrendShortcuts: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type

    /// A preview of the same seven calendar slots as Insights, from the existing page.
    private var recoveryWeek: [Double?] {
        let date = hub.dashboard.day
        guard !hub.changingSource, let series = hub.dashboard.page?.recentSeries(
            .recovery, endingOn: date, length: 7, clock: hub.clock
        ) else { return [] }
        return (-6...0).map { offset in
            let day = hub.clock.shifted(date, by: offset)
            guard let score = series.reading(on: day, calendar: hub.clock.calendar)?.value,
                  (0...100).contains(score) else { return nil }
            return score
        }
    }

    private var insightsLabel: some View {
        let week = recoveryWeek
        let measured = week.compactMap { $0 }
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Insights").font(.headline)
                if measured.count >= 4 {
                    let mean = measured.reduce(0, +) / Double(measured.count)
                    Text("\(hub.units.value(mean, .recovery, units: true)) avg recovery · 7 days").captionLabel()
                } else {
                    Text("Weekly comparisons and recovery patterns").captionLabel()
                }
            }
            Spacer(minLength: 0)
            if !type.isAccessibilitySize && measured.count >= 4 {
                HStack(alignment: .bottom, spacing: 5) {
                    ForEach(week.indices, id: \.self) { index in
                        let score = week[index]
                        RoundedRectangle(cornerRadius: 1.5).fill(index == week.indices.last ? Palette.ink : NOOPInk.comparison)
                            .frame(width: 6, height: max(2, (score ?? 0) * 0.35))
                    }
                }.accessibilityHidden(true)
            }
            Chev()
        }.frame(minHeight: 64).contentShape(Rectangle())
    }

    var body: some View {
        VStack(spacing: 8) {
            if let session = hub.source {
                NavigationLink {
                    InsightsView(session: session, date: hub.dashboard.day, units: hub.units,
                                 preferences: hub.preferences.value, onProfile: { hub.panel = .profile },
                                 onJournal: hub.optionalAction(.journal(nil))).plainBackButton()
                } label: {
                    insightsLabel
                }.buttonStyle(.plain).accessibilityIdentifier("trends.insights")
                Divider()
                NavigationLink {
                    InsightsView(session: session, date: hub.dashboard.day, units: hub.units,
                                 preferences: hub.preferences.value, fitnessOnly: true,
                                 onProfile: { hub.panel = .profile }).plainBackButton()
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Fitness age & VO₂ max").font(.headline)
                            Text("90-day charts and estimate inputs").captionLabel()
                        }
                        Spacer()
                        Chev()
                    }.frame(minHeight: 64).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("trends.fitness")
            }
        }.font(.body).sectionRule(6)
    }
}

struct SignalExplorerLink: View {
    var tab: SectionTab?
    var body: some View {
        NavigationLink { SignalExplorer(tab: tab) } label: {
            HStack {
                Text("Explore sensor readings")
                Spacer()
                Chev()
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("signals.open")
    }
}

/// Keep the analysis outside the chart's cursor state. Scrubbing must not
/// rebuild the date pairs, and collapsed rows never perform a calculation.
private struct PairedDaysView: View {
    let first, second: Measure
    let primary, secondary: SignalSeries
    let from, through: Date
    let clock: DayClock
    let units: DisplayUnits
    @State private var expanded = false
    @State private var timing = PairedTrend.Timing.sameDay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { expanded.toggle() }
            } label: {
                HStack {
                    Text("Same-day and next-day patterns").font(.subheadline.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.down").font(.caption.weight(.medium)).foregroundStyle(Palette.soft)
                        .rotationEffect(.degrees(expanded ? 180 : 0))
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Same-day and next-day patterns")
            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("trends.pairs")
            if expanded {
                TrendRangeTabs(values: [.sameDay, .nextDay], selection: timing,
                               label: { $0 == .sameDay ? "Same day" : "Next day" },
                               spoken: { $0 == .sameDay ? "Compare on the same day" : "Compare on the next day" },
                               select: { timing = $0 })
                detail(PairedTrend(primary, secondary, timing: timing, from: from, through: through, clock: clock))
            }
        }
    }

    @ViewBuilder private func detail(_ result: PairedTrend) -> some View {
        let when = timing == .sameDay ? "the same day" : "the following day"
        Text("\(first.label) paired with \(second.label) on \(when) · \(result.count) pairs")
            .font(.subheadline).accessibilityIdentifier("trends.pairs.summary")
        if let r = result.correlation {
            let coefficient = r.formatted(.number.precision(.fractionLength(2)))
            LabeledContent("Correlation", value: coefficient)
                .font(.body.weight(.medium)).monospacedDigit()
            VStack(spacing: 2) {
                Canvas { context, size in
                    let width = max(0, size.width - 10)
                    let y = size.height / 2
                    let center = size.width / 2
                    let x = center + width * r / 2
                    context.fill(Path(CGRect(x: 5, y: y, width: width, height: 1)), with: .color(Palette.raised))
                    context.fill(Path(CGRect(x: center, y: y - 6, width: 1, height: 12)), with: .color(Palette.soft))
                    context.fill(Path(CGRect(x: min(center, x), y: y - 1, width: abs(x - center), height: 2)), with: .color(Palette.ink))
                    context.fill(Path(ellipseIn: CGRect(x: x - 4, y: y - 4, width: 8, height: 8)), with: .color(Palette.ink))
                }.frame(height: 16)
                HStack { Text("−1"); Spacer(); Text("0"); Spacer(); Text("+1") }.captionLabel()
            }
            .accessibilityHidden(true)
            if let split = result.split {
                let median = units.value(split.median, first, units: true)
                Text("Average \(second.label) by \(first.label) · median \(median)")
                    .font(.caption).foregroundStyle(Palette.soft)
                LabeledContent("Below median (\(split.belowCount))",
                               value: units.value(split.belowMean, second, units: true))
                LabeledContent("At or above (\(split.upperCount))",
                               value: units.value(split.upperMean, second, units: true))
            }
            Text("Near +1 means they move together, −1 in opposite directions. Small samples can mislead. This doesn’t show cause.")
                .font(.caption).foregroundStyle(Palette.soft)
        } else {
            Text(result.count < 3 ? "Choose a wider range. At least three pairs with both readings are needed."
                 : "Both measures need to vary across paired days.")
                .font(.subheadline).foregroundStyle(Palette.soft)
        }
    }
}
