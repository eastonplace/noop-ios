import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage
import SwiftUI

private extension DaySummary {
    var savedAsleepMinutes: Double? { read(.sleepMinutes).flatMap { (1...1440).contains($0) ? $0 : nil } }
    var savedSleepScore: Double? { read(.sleep).flatMap { (0...100).contains($0) ? $0 : nil } }
}

extension DayPage {
    /// A saved score or duration does not establish a bedtime, wake time or stage timeline.
    var sleepSummaryWithoutTimes: DaySummary? {
        guard !sleepDismissed, let summary, mainNight == nil else { return nil }
        return summary.savedSleepScore != nil || summary.savedAsleepMinutes != nil ? summary : nil
    }
}

struct SleepView: View {
    @Environment(\.locale) private var locale
    @Environment(Hub.self) private var hub
    @State private var edit: NightChange?
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                DayHeader(tab: .sleep)
                if let page = hub.dashboard.page {
                    let night = page.mainNight
                    let zone = page.summary?.timeZoneID.flatMap { TimeZone(identifier: $0) } ?? hub.clock.calendar.timeZone
                    let times = night.map { StageTimes(start: $0.start, end: $0.end, zone: zone, locale: locale) }
                    if let night, let times {
                        let totals = night.stages.isEmpty ? page.importedSleepTotals : nil
                        NightHeadline(night: night, summary: page.summary, asleep: night.asleepMinutes ?? totals?.asleepMinutes)
                        let request = NightChange.forNight(night, rows: page.nights, zone: zone, owner: hub.source?.token)
                        let stages = StageSummary(night, page: page, clock: hub.clock)
                        StagePanel(summary: stages, times: times, imported: totals,
                                   editButton: NightAction(add: request.original == nil) { edit = request })
                            .sectionRule(12).id(night.start)
                        NightVitals(summary: page.summary)
                        if let source = hub.source {
                            let window = OvernightWindow(session: source, day: hub.dashboard.day,
                                                         localZone: hub.clock.calendar.timeZone, recordedZone: zone,
                                                         night: night, original: request.original)
                            OvernightChart(stages: stages, times: times, session: source, window: window)
                                .id(window)
                        }
                    } else {
                        let saved = page.sleepSummaryWithoutTimes
                        if let saved {
                            NightHeadline(night: nil, summary: saved, asleep: saved.savedAsleepMinutes)
                            Text("Sleep times unavailable").captionLabel().accessibilityIdentifier("sleep.timesMissing")
                            NightVitals(summary: saved)
                        }
                        if let session = eligible {
                            MissedSleep(session: session, day: hub.dashboard.day, edit: $edit, missingNight: true,
                                        summaryZone: saved == nil ? nil : zone)
                                .id(page.key)
                        } else if saved != nil {
                            Button("Add manually") { edit = NightChange(owner: hub.source?.token, zone: zone) }
                                .frame(minHeight: 44).accessibilityIdentifier("sleep.manual")
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                MissingNightTitle()
                                Text("Sync your WHOOP after waking or add your sleep times here.")
                                    .font(.subheadline).foregroundStyle(Palette.soft)
                                Button { edit = NightChange() } label: {
                                    Text("Add sleep").frame(minHeight: 26)
                                }.buttonStyle(PrimaryStyle(compact: true))
                            }.sectionRule(20)
                        }
                    }
                    if !page.days.isEmpty, let session = hub.source {
                        SleepWeekPanel(session: session, page: page).id(page.key)
                    }
                    SleepPlan(day: page).id(page.key)
                    NapList(page: page, edit: $edit).environment(\.timeZone, zone)
                    if night != nil, let session = eligible {
                        MissedSleep(session: session, day: hub.dashboard.day, edit: $edit)
                            .id(hub.dashboard.revision)
                    }
                } else { DayLoading() }
            }.padding(.horizontal, 16).padding(.bottom, 28)
        }
        .customScroll().toolbar(.hidden, for: .navigationBar)
        .pullToUpdate(.sleep).accessibilityIdentifier("sleep.screen")
        .sheet(item: $edit, onDismiss: { hub.sleepEditorPresented = false }) { request in
            NavigationStack { NightEditor(request: request) }
                .onAppear { hub.sleepEditorPresented = true }
                .preferredColorScheme(.dark).tint(Palette.ink)
        }
    }

    private var eligible: SourceSession? {
        guard let session = hub.source, session.source.peripheralID != nil || session.store.legacyUpgrade != nil else { return nil }
        return session
    }
}

struct MissingNightTitle: View {
    var body: some View {
        Text("No sleep recorded").font(.title2).accessibilityAddTraits(.isHeader)
            .accessibilityIdentifier("sleep.none")
    }
}

private struct NightAction: View {
    let add: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(add ? "Add times" : "Edit").font(.subheadline)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
        }.buttonStyle(.plain).foregroundStyle(.white)
            .accessibilityLabel(add ? "Add sleep times" : "Edit sleep")
            .accessibilityIdentifier(add ? "sleep.addTimes" : "sleep.edit")
    }
}

private struct NightHeadline: View {
    @Environment(Hub.self) private var hub
    let night: SleepWindow?
    let summary: DaySummary?
    let asleep: Double?
    private var goal: String? {
        guard let need = summary?.read(.sleepNeed), need > 0 else { return nil }
        guard let asleep else { return "Need · \(Language.duration(minutes: need))" }
        let delta = asleep.rounded() - need.rounded()
        let target = Language.duration(minutes: need)
        if delta == 0 { return "Sleep need met" }
        let difference = Language.duration(minutes: abs(delta))
        return "\(difference) \(delta > 0 ? "above" : "below") your \(target) sleep need"
    }

    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        let label = asleep == nil && night != nil ? "Time in bed" : "Time asleep"
        let minutes = asleep ?? night.map { $0.end.timeIntervalSince($0.start) / 60 }
        let score = summary?.savedSleepScore
        VStack(alignment: .leading, spacing: 7) {
            let layout = type.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 18))
            layout {
                if let minutes {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(label).font(.subheadline).foregroundStyle(Palette.soft)
                        NightDuration(minutes: minutes)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                }
                if night != nil || score != nil {
                    Button { hub.panel = .measure(.sleep) } label: {
                        VStack(alignment: type.isAccessibilitySize ? .leading : .trailing, spacing: 5) {
                            HStack(spacing: 5) {
                                Text("Sleep score").font(.subheadline).foregroundStyle(Palette.soft)
                                Chev()
                            }
                            HStack(alignment: .firstTextBaseline, spacing: 1) {
                                Text(hub.units.value(score, .sleep)).numeric(42, relativeTo: .largeTitle)
                                if score != nil { Text("%").font(.title3) }
                            }.foregroundStyle(Palette.sleep).lineLimit(1).minimumScaleFactor(0.7)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Sleep score")
                    .accessibilityValue(hub.units.value(score, .sleep, units: true))
                    .accessibilityIdentifier("sleep.score")
                }
            }
            if let goal { Text(goal).font(.footnote).foregroundStyle(Palette.soft) }
            if night?.corrected == true {
                Text("Edited times").captionLabel()
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("sleep.overview")
    }
}

struct NightDuration: View {
    let minutes: Double
    var body: some View {
        if minutes.isFinite, (0...100_000).contains(minutes) {
            let rounded = Int(minutes.rounded())
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                if rounded >= 60 {
                    Text("\(rounded / 60)").numeric(42, relativeTo: .largeTitle)
                    Text("h").font(.title2).foregroundStyle(Palette.soft).padding(.trailing, 6)
                }
                Text("\(rounded % 60)").numeric(42, relativeTo: .largeTitle)
                Text("m").font(.title2).foregroundStyle(Palette.soft)
            }.lineLimit(1).minimumScaleFactor(0.64)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Language.duration(minutes: minutes))
        } else {
            Text("—").numeric(42, relativeTo: .largeTitle).accessibilityLabel("Unavailable")
        }
    }
}

private struct NightVitals: View {
    @Environment(Hub.self) private var hub
    let summary: DaySummary?

    private func typical(_ metric: Measure) -> String? {
        let lower = hub.clock.shifted(hub.dashboard.day, by: -7)
        let start = hub.clock.key(max(lower, hub.preferences.value.baselineReset ?? lower))
        guard let page = hub.dashboard.page else { return nil }
        let values = page.days.compactMap { row in
            row.day >= start && row.day < page.key ? row.read(metric) : nil
        }
        guard values.count >= 4 else { return nil }
        return "Avg " + hub.units.value(values.reduce(0, +) / Double(values.count), metric, units: metric == .efficiency)
    }

    var body: some View {
        let keys = [Measure.efficiency, .restingHR, .respiratoryRate]
        if let summary, keys.contains(where: { summary.read($0) != nil }) {
            FlexibleRow {
                ForEach(keys) { key in
                    let title = key == .respiratoryRate ? "Breathing" : key == .efficiency ? "Efficiency" : key.label
                    let value = summary.read(key)
                    let saved = key == .efficiency && summary.fromLegacyStore && value != nil
                    let average = typical(key)
                    Button { hub.panel = .measure(key) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Text(title).font(.caption).foregroundStyle(Palette.soft)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Chev()
                            }
                            Reading(metric: key, value: value, size: 21)
                            if let average { Text(average).captionLabel().monospacedDigit() }
                        }
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityLabel(saved ? "Saved efficiency" : title)
                        .accessibilityValue([hub.units.value(value, key, units: true), average].compactMap { $0 }.joined(separator: ", "))
                }
            }.sectionRule(10)
        }
    }
}

private typealias Phase = StageInterval.Stage

/// Build once for the displayed night. Selection uses binary search and never
/// rebuilds the stage distribution or the seven preceding calendar nights.
private final class StageSummary: Equatable, Sendable {
    static func == (lhs: StageSummary, rhs: StageSummary) -> Bool { lhs === rhs }
    static let phases: [Phase] = [.awake, .rem, .light, .deep]
    struct Segment: Sendable, Equatable {
        let start, end: Date
        let lane: Int
        var phase: Phase { StageSummary.phases[lane] }
        var duration: String { StageSummary.time(end.timeIntervalSince(start)) }
    }
    let start, end: Date
    let duration: TimeInterval
    let segments: [Segment]
    let totals: [Phase: Double]
    let missing: Double
    let shares: SleepStageShares?
    struct Comparison {
        let minutes: Double
        let count: Int
        let nights: [Double?]
    }
    let prior: Comparison?
    let counts: [Phase: Int]

    static func time(_ seconds: Double) -> String {
        seconds > 0 && seconds < 60 ? "\(max(1, Int(seconds.rounded())))s" : Language.duration(minutes: seconds / 60)
    }

    static func percent(_ value: Int?, seconds: Double) -> String {
        guard let value else { return "—" }
        return value == 0 && seconds > 0 ? "<1%" : "\(value)%"
    }

    init(_ night: SleepWindow, page: DayPage, clock: DayClock) {
        start = night.start
        end = night.end
        duration = max(1, end.timeIntervalSince(start))
        var points = [Segment](), seconds = [Phase: Double]()
        var periods = [Phase: Int]()
        var last = night.start
        for interval in night.stages {
            let left = max(last, interval.start), right = min(night.end, interval.end)
            guard right > left, let lane = Self.phases.firstIndex(of: interval.stage) else { continue }
            last = right
            periods[interval.stage, default: 0] += 1
            seconds[interval.stage, default: 0] += right.timeIntervalSince(left)
            points.append(Segment(start: left, end: right, lane: lane))
        }
        counts = periods
        segments = points
        totals = seconds
        let ordered = Self.phases.map { seconds[$0] ?? 0 }
        let gap = duration - ordered.reduce(0, +)
        missing = gap > 0.000001 ? gap : 0
        shares = SleepStageShares(seconds: ordered, duration: duration)
        // Only compare nights with complete stage totals. An absent stage
        // field is not evidence of zero minutes in a historical summary.
        let selected = clock.start(page.key) ?? clock.start(of: night.end)
        let cutoff = clock.key(clock.shifted(selected, by: -7))
        var history = [String: Double]()
        var sum = 0.0, count = 0
        for row in page.days where row.day >= cutoff && row.day < page.key {
            guard let deep = row.deepMin, let rem = row.remMin, let light = row.lightMin,
                  let total = row.totalSleepMin, (1...1440).contains(total),
                  deep >= 0, rem >= 0, light >= 0, abs(total - deep - rem - light) <= 2 else { continue }
            history[row.day] = deep + rem
            sum += deep + rem
            count += 1
        }
        if count >= 3, missing == 0 {
            // Preserve absent days as holes in the comparison, including across clock changes.
            let nights = (-7 ... -1).map { history[clock.key(clock.shifted(selected, by: $0))] }
            prior = Comparison(minutes: sum / Double(count), count: count, nights: nights)
        } else {
            prior = nil
        }
    }

    func index(at date: Date) -> Int? {
        var lo = 0, hi = segments.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if segments[mid].end <= date { lo = mid + 1 } else { hi = mid }
        }
        guard lo < segments.count, segments[lo].start <= date, date < segments[lo].end else { return nil }
        return lo
    }
}

private struct StagePanel: View {
    let summary: StageSummary
    let times: StageTimes
    let imported: ImportedSleepTotals?
    let editButton: NightAction

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !summary.segments.isEmpty {
                StageChart(summary: summary, times: times, editButton: editButton)
                if summary.missing > 0 {
                    let percent = StageSummary.percent(summary.shares?.unstaged, seconds: summary.missing)
                    Text("Unstaged · \(percent) · \(StageSummary.time(summary.missing))")
                        .font(.footnote).foregroundStyle(Palette.soft)
                } else if let prior = summary.prior {
                    let current = ((summary.totals[.deep] ?? 0) + (summary.totals[.rem] ?? 0)) / 60
                    NightComparison(current: current, prior: prior)
                }
            } else {
                HStack(spacing: 8) {
                    Text("\(times.start) – \(times.end)").font(.body.monospacedDigit())
                    Spacer(minLength: 0)
                    editButton
                }
                if let imported {
                    Text("Imported totals · individual stage times unavailable")
                        .font(.footnote).foregroundStyle(Palette.soft)
                    ForEach(StageSummary.phases, id: \.rawValue) { phase in
                        if let minutes = imported.minutes[phase] {
                            LabeledContent(phase.name, value: Language.duration(minutes: minutes))
                                .font(.subheadline.monospacedDigit()).sectionRule(10)
                        }
                    }
                } else {
                    Text(editButton.add ? "No stage timeline in this report." : "Sleep stages need overnight sensor readings. Your logged times are saved.")
                        .font(.subheadline).foregroundStyle(Palette.soft)
                }
            }
        }
    }
}

private struct NightComparison: View {
    let current: Double
    let prior: StageSummary.Comparison

    var body: some View {
        let difference = current.rounded() - prior.minutes.rounded()
        let baseline = prior.count == 7 ? "your 7-night average" : "your average for \(prior.count) of the last 7 nights"
        let delta = Language.duration(minutes: abs(difference))
        FlexibleRow(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Deep + REM · \(Language.duration(minutes: current))").font(.subheadline.weight(.medium))
                Text(difference == 0 ? "Matches \(baseline)" : "\(delta) \(difference > 0 ? "above" : "below") \(baseline)")
                    .font(.footnote).foregroundStyle(Palette.soft)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Canvas { context, size in
                let values = prior.nights + [current]
                let maximum = max(1, values.compactMap { $0 }.max() ?? 0)
                let step = size.width / CGFloat(values.count)
                for (index, value) in values.enumerated() {
                    guard let value else { continue }
                    let height = size.height * value / maximum
                    let bar = CGRect(x: step * (CGFloat(index) + 0.2), y: size.height - height,
                                     width: step * 0.6, height: height)
                    let tint = index == values.count - 1 ? Palette.sleep : Palette.faint.opacity(0.52)
                    context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(tint))
                }
                let y = size.height * (1 - prior.minutes / maximum)
                var average = Path()
                average.move(to: CGPoint(x: 0, y: y))
                average.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(average, with: .color(.white), style: StrokeStyle(lineWidth: 0.8, dash: [2, 2]))
            }.frame(width: 86, height: 32)
            .accessibilityLabel("Average \(Language.duration(minutes: prior.minutes))")
        }.padding(.top, 6).accessibilityElement(children: .combine)
    }
}

struct StageTimes {
    let start, middle, end, label: String
    private let clock, dated: Date.FormatStyle
    private let transition: TimeZone?
    var hourlyTicks: Int { transition == nil ? 4 : 2 }

    init(start from: Date, end to: Date, zone: TimeZone, locale: Locale) {
        let changes = zone.secondsFromGMT(for: from) != zone.secondsFromGMT(for: to)
        let clock = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone).showingTime(in: locale)
        let dated = Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone).showingTime(in: locale)
        self.clock = clock
        self.dated = dated
        transition = changes ? zone : nil
        func stamp(_ date: Date, _ style: Date.FormatStyle) -> String {
            date.formatted(style) + (changes ? " " + (zone.abbreviation(for: date) ?? "") : "")
        }
        start = stamp(from, clock)
        middle = stamp(from.addingTimeInterval(to.timeIntervalSince(from) / 2), clock)
        end = stamp(to, clock)
        label = "Sleep stages from \(stamp(from, dated)) to \(stamp(to, dated))"
    }

    func stamp(_ date: Date, withDate: Bool = false) -> String {
        let suffix = transition?.abbreviation(for: date).map { " " + $0 } ?? ""
        return date.formatted(withDate ? dated : clock) + suffix
    }
}

private struct StageChart: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let summary: StageSummary
    let times: StageTimes
    let editButton: NightAction
    @ScaledMetric(relativeTo: .subheadline) private var laneHeight: CGFloat = 54
    @ScaledMetric(relativeTo: .caption) private var labelWidth: CGFloat = 92
    @ScaledMetric(relativeTo: .subheadline) private var readout: CGFloat = 46
    @State private var selected: Phase?
    @State private var cursor: Date?

    var body: some View {
        let start = times.start, end = times.end
        let index = cursor.flatMap { summary.index(at: $0) }
        let point = index.map { summary.segments[$0] }
        let lane = max(46, laneHeight) * (type.isAccessibilitySize ? 1.35 : 1)
        let height = lane * CGFloat(StageSummary.phases.count)
        VStack(alignment: .leading, spacing: 7) {
            header(point)
            HStack(alignment: .top, spacing: 13) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(StageSummary.phases.indices, id: \.self) { index in
                        stageLabel(index, focus: point?.phase ?? selected)
                            .frame(height: lane)
                    }
                }
                .frame(width: min(labelWidth, 128), height: height, alignment: .leading)
                .sensoryFeedback(.selection, trigger: selected)
                VStack(spacing: 5) {
                    GeometryReader { proxy in
                        let size = proxy.size
                        StageTrace(summary: summary, selected: selected).equatable()
                            .opacity(point == nil ? 1 : 0.4)
                            .overlay(alignment: .topLeading) {
                                if let point {
                                    // A moving finger only changes this one segment, never the full trace.
                                    let lane = size.height / CGFloat(StageSummary.phases.count)
                                    let depth = StageTrace.depth(lane)
                                    let scale = size.width / summary.duration
                                    let width = point.end.timeIntervalSince(point.start) * scale
                                    Rectangle().fill(.white.opacity(0.07))
                                        .frame(width: width, height: size.height)
                                        .overlay(alignment: .top) {
                                            RoundedRectangle(cornerRadius: min(3, width / 3))
                                                .fill(point.phase.color).stroke(.white, lineWidth: 1)
                                                .frame(height: depth)
                                                .offset(y: (CGFloat(point.lane) + 0.5) * lane - depth / 2)
                                        }
                                        .offset(x: point.start.timeIntervalSince(summary.start) * scale)
                                }
                            }
                            .overlay {
                                ChartTouches(tap: { tap in
                                    let next = interval(at: tap, in: size, matchLane: true)
                                    inspect(cursor == next ? nil : next)
                                }, scrub: { start, point in
                                    guard interval(at: start, in: size, matchLane: true) != nil else { return }
                                    let next = interval(at: point, in: size, matchLane: false)
                                    if cursor != next { inspect(next) }
                                })
                            }
                    }.frame(height: height)
                    .contentShape(.accessibility, Rectangle())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(times.label)
                    .accessibilityValue(point.map { "\($0.phase.name), \(times.stamp($0.start, withDate: true)) to \(times.stamp($0.end, withDate: true)), \($0.duration)" }
                        ?? "\(summary.segments.count) intervals")
                    .accessibilityHint("Adjust to inspect each period. Tap the same period or empty space to clear.")
                    .accessibilityAdjustableAction { direction in
                        let step = direction == .increment ? 1 : -1
                        let base = index ?? (step > 0 ? -1 : summary.segments.count)
                        let next = min(max(0, base + step), summary.segments.count - 1)
                        inspect(summary.segments[next].start)
                    }
                    .accessibilityAction(named: "Clear selection") { inspect(nil) }
                    .accessibilityIdentifier("sleep.stages")
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            // Equal-width ends center the midpoint over the actual elapsed half.
                            ZStack(alignment: .leading) { Text(end).hidden(); Text(start) }
                            Spacer(minLength: 0)
                            Text(times.middle)
                            Spacer(minLength: 0)
                            ZStack(alignment: .trailing) { Text(start).hidden(); Text(end) }
                        }
                        HStack { Text(start); Spacer(minLength: 4); Text(end) }.minimumScaleFactor(0.65)
                        VStack { Text(start); Text(end) }
                    }
                    .font(.caption2).foregroundStyle(Palette.soft).monospacedDigit().accessibilityHidden(true)
                }
            }
            .environment(\.layoutDirection, .leftToRight)
        }
        .font(.subheadline)
        .onChange(of: selected.map { summary.totals[$0] != nil } ?? true) { _, valid in
            if !valid { selected = nil }
        }
        .onChange(of: summary.end) { cursor = nil }
        .onChange(of: summary.segments) { cursor = nil }
        .onChange(of: times.label) { cursor = nil }
        .onDisappear { cursor = nil }
        .onChange(of: cursor == nil ? nil : hub.tab) { _, tab in
            if let tab, tab != .sleep { cursor = nil }
        }
    }

    private func header(_ point: StageSummary.Segment?) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if let point {
                    Text("\(point.phase.name) · \(point.duration)")
                    Text("\(times.stamp(point.start)) – \(times.stamp(point.end))")
                        .font(.footnote).foregroundStyle(Palette.soft)
                } else if let selected {
                    let count = summary.counts[selected] ?? 0
                    Text("\(selected.name) · \(StageSummary.time(summary.totals[selected] ?? 0))")
                    Text(count == 1 ? "1 period" : "\(count) periods")
                        .font(.footnote).foregroundStyle(Palette.soft)
                } else {
                    Text("Sleep stages").accessibilityAddTraits(.isHeader)
                    Text("\(StageSummary.time(summary.duration)) in bed")
                        .font(.footnote).foregroundStyle(Palette.soft)
                }
            }
            .font(.body.weight(.medium)).monospacedDigit()
            .lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.72)
            Spacer(minLength: 0)
            if point != nil || selected != nil {
                Button { inspect(nil) } label: {
                    Text("Done").frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Clear selection")
            } else {
                editButton
            }
        }.frame(minHeight: max(44, readout))
    }

    // The stage total is the axis control. Every value uses the full time in bed
    // as its denominator, including awake periods and gaps in a partial night.
    private func stageLabel(_ index: Int, focus: Phase?) -> some View {
        let phase = StageSummary.phases[index]
        let seconds = summary.totals[phase] ?? 0
        let unavailable = seconds == 0 && summary.missing > 0
        let percentage = unavailable ? "—" : StageSummary.percent(summary.shares?.percentages[index], seconds: seconds)
        let time = unavailable ? "—" : StageSummary.time(seconds)
        return Button {
            cursor = nil
            selected = selected == phase ? nil : phase
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(phase.name).font(.subheadline.weight(focus == phase ? .medium : .regular))
                    .foregroundStyle(focus == nil || focus == phase ? Palette.ink : Palette.soft)
                if unavailable {
                    Text("—")
                } else if type.isAccessibilitySize {
                    Text(time)
                    Text(percentage)
                } else {
                    Text("\(time) · \(percentage)")
                }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Palette.soft)
            .lineLimit(1).minimumScaleFactor(0.68)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: selected)
        .disabled(seconds == 0)
        .accessibilityLabel(phase.name)
        .accessibilityValue(unavailable ? "Unrecorded" : "\(time), \(percentage) of time in bed")
        .accessibilityHint(seconds == 0 ? "" : "Highlights this stage on the timeline.")
        .accessibilityAddTraits(selected == phase ? .isSelected : [])
        .accessibilityIdentifier("sleep.stage.\(phase.rawValue)")
    }

    // A phase filter and a single inspected interval are mutually exclusive.
    private func inspect(_ date: Date?) {
        if selected != nil { selected = nil }
        cursor = date
    }

    private func interval(at touch: CGPoint, in size: CGSize, matchLane: Bool) -> Date? {
        guard size.width > 0, touch.x >= 0, touch.x <= size.width else { return nil }
        let time = summary.start.addingTimeInterval(touch.x / size.width * summary.duration)
        guard let index = summary.index(at: min(time, summary.end.addingTimeInterval(-0.001))) else { return nil }
        let segment = summary.segments[index]
        let lane = size.height / CGFloat(StageSummary.phases.count)
        let center = lane * (CGFloat(segment.lane) + 0.5)
        guard !matchLane || abs(touch.y - center) <= min(44, lane) / 2 else { return nil }
        return segment.start
    }
}

private struct StageTrace: View, Equatable {
    static func depth(_ lane: CGFloat) -> CGFloat { min(24, lane * 0.41) }
    let summary: StageSummary
    let selected: Phase?

    var body: some View {
        Canvas { context, size in
            let lane = size.height / CGFloat(StageSummary.phases.count)
            var grid = Path()
            for i in StageSummary.phases.indices {
                let y = (CGFloat(i) + 0.5) * lane
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            context.stroke(grid, with: .color(Palette.divider), style: StrokeStyle(lineWidth: 0.7, dash: [2, 4]))
            // Batch one fill per stage. Preserve the measured width even for
            // brief awakenings, and never bridge a hole in the sensor record.
            let depth = Self.depth(lane)
            var bands = Array(repeating: Path(), count: StageSummary.phases.count)
            var links = Path()
            var previous: StageSummary.Segment?
            for value in summary.segments {
                let start = value.start.timeIntervalSince(summary.start) / summary.duration * size.width
                let end = value.end.timeIntervalSince(summary.start) / summary.duration * size.width
                let y = lane * (CGFloat(value.lane) + 0.5)
                if let previous, previous.end == value.start, previous.lane != value.lane, selected == nil {
                    links.move(to: CGPoint(x: start, y: lane * (CGFloat(previous.lane) + 0.5)))
                    links.addLine(to: CGPoint(x: start, y: y))
                }
                let rect = CGRect(x: start, y: y - depth / 2, width: end - start, height: depth)
                bands[value.lane].addPath(Path(roundedRect: rect, cornerRadius: min(3, rect.width / 3)))
                previous = value
            }
            context.stroke(links, with: .color(Palette.sleep.opacity(0.55)), lineWidth: 1.4)
            for (i, phase) in StageSummary.phases.enumerated() where !bands[i].isEmpty {
                let opacity = selected == nil || selected == phase ? 1.0 : 0.18
                context.fill(bands[i], with: .color(phase.color.opacity(opacity)))
            }
        }
    }
}

extension StageInterval.Stage {
    var name: String {
        switch self {
        case .rem: "REM"
        case .asleep: "Asleep"
        default: rawValue.capitalized
        }
    }
    var color: Color {
        switch self {
        case .awake: Color(hex: 0xEC6972)
        case .rem: Color(hex: 0xA9CAEC)
        case .light: Color(hex: 0x6699DE)
        case .deep: Color(hex: 0x4773BE)
        default: Palette.soft
        }
    }
}

private struct NextAlarm: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        Button { hub.panel = .alarms } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    if let alarm = hub.wake.next {
                        Text("Wake alarm · \(alarm.date, format: .dateTime.weekday(.abbreviated)) \(alarm.date, style: .time)")
                        Text(hub.wake.evidence).font(.footnote).foregroundStyle(Palette.soft)
                    } else {
                        Text("Wake alarms")
                        Text("Set a time on your WHOOP").font(.footnote).foregroundStyle(Palette.soft)
                    }
                }
                Spacer()
                Chev()
            }.font(.body).frame(minHeight: 48).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("sleep.alarms")
    }
}

private struct SleepPlan: View {
    @Environment(\.locale) private var locale
    @Environment(Hub.self) private var hub
    let day: DayPage
    @State private var shift = 0

    private func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.hour().minute().showingTime(in: locale))
    }

    var body: some View {
        let settings = hub.preferences.value
        let current = hub.dashboard.current
        let tonight = current && !hub.needsConnection
            ? day.tonightMinutes(at: .now, clock: hub.clock, goal: settings.sleepGoal) : nil
        let tomorrow = hub.clock.shifted(hub.dashboard.day, by: 1)
        let need = Language.duration(minutes: Double(tonight ?? settings.sleepGoal))
        if current {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Tonight").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Text(need + (tonight == nil ? " goal" : " estimated need")).font(.subheadline).foregroundStyle(Palette.soft)
                }
                if let plan = Schedule.sleepPlan(settings, wakeDay: tomorrow, clock: hub.clock, need: tonight) {
                    let wake = plan.wake.addingTimeInterval(Double(shift * 60))
                    let bed = plan.bedtime.addingTimeInterval(Double(shift * 60))
                    FlexibleRow {
                        VStack(alignment: .leading, spacing: 5) {
                            Label("Bedtime", systemImage: "moon.fill").captionLabel()
                            Text(stamp(bed)).numeric(26).foregroundStyle(Palette.sleep)
                                .lineLimit(1).minimumScaleFactor(0.68).accessibilityIdentifier("sleep.plan.bed")
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        VStack(spacing: 5) {
                            Label("Wake up", systemImage: "sunrise.fill").captionLabel()
                            HStack(spacing: 0) {
                                adjustment(-15, wake: wake, tomorrow: tomorrow)
                                Text(stamp(wake)).numeric(21).lineLimit(1).minimumScaleFactor(0.7)
                                    .accessibilityIdentifier("sleep.plan.wake")
                                adjustment(15, wake: wake, tomorrow: tomorrow)
                            }
                        }.layoutPriority(1)
                    }
                    HStack {
                        Text(shift == 0 ? "Try a wake time to see when to go to bed." : "Preview only. Your alarm hasn’t changed.")
                            .font(.footnote).foregroundStyle(Palette.soft)
                        Spacer(minLength: 0)
                        if shift != 0 {
                            Button("Reset") { shift = 0 }.font(.subheadline).frame(minWidth: 52, minHeight: 44)
                                .accessibilityIdentifier("sleep.plan.reset")
                        }
                    }.frame(minHeight: 44)
                    .onChange(of: plan.wake) { _, _ in shift = 0 }
                }
                Hairline()
                NextAlarm()
            }.sectionRule()
        } else if let need = day.summary?.read(.sleepNeed), (180...840).contains(need) {
            FlexibleRow {
                Stat(title: "Sleep need", value: Language.duration(minutes: need))
                Stat(title: "Time asleep", value: Language.duration(minutes: day.summary?.savedAsleepMinutes))
            }.sectionRule()
        }
    }

    private func adjustment(_ step: Int, wake: Date, tomorrow: Date) -> some View {
        let next = wake.addingTimeInterval(Double(step * 60))
        return Button { shift += step } label: {
            Image(systemName: step < 0 ? "minus" : "plus")
                .font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel(step < 0 ? "Preview waking 15 minutes earlier" : "Preview waking 15 minutes later")
        .accessibilityIdentifier(step < 0 ? "sleep.plan.earlier" : "sleep.plan.later")
        .disabled(!hub.clock.calendar.isDate(next, inSameDayAs: tomorrow))
    }
}

private struct NapList: View {
    @Environment(Hub.self) private var hub
    @Environment(\.timeZone) private var zone
    @Environment(\.locale) private var locale
    let page: DayPage
    @Binding var edit: NightChange?
    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text("Naps").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { edit = NightChange(nap: true) } label: {
                    Text("Add nap").font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            ForEach(page.nights.filter { $0.origin == "nap" }, id: \.start) { nap in
                let start = nap.adjustedStart ?? nap.start
                let times = StageTimes(start: start, end: nap.end, zone: zone, locale: locale)
                Button {
                    edit = NightChange(original: nap, nap: true, owner: hub.source?.token, zone: zone)
                } label: {
                    HStack {
                        FlexibleRow(spacing: 4) {
                            Text("\(times.start) – \(times.end)").frame(maxWidth: .infinity, alignment: .leading)
                            Text(Language.duration(minutes: nap.end.timeIntervalSince(start) / 60))
                                .foregroundStyle(Palette.soft)
                        }.font(.subheadline.monospacedDigit())
                        Chev()
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityIdentifier("sleep.nap")
                .accessibilityHint("Edit nap")
            }
        }.sectionRule(5)
    }
}

/// A revision re-reads both channels. Only the same night can keep its
/// previous plot and inspection while that read is in flight.
struct OvernightWindow: Hashable {
    let store: ObjectIdentifier
    let source: String
    let generation: Int64
    let day, start, end: Date
    let localZone, recordedZone: TimeZone
    let corrected: Bool
    let originalStart: Date?
    let origin: String?
    let edited: Bool?

    init(session: SourceSession, day: Date, localZone: TimeZone, recordedZone: TimeZone,
         night: SleepWindow, original: StoredSleep? = nil) {
        store = ObjectIdentifier(session.store)
        source = session.id
        generation = session.token.generation
        self.day = day
        self.localZone = localZone
        self.recordedZone = recordedZone
        start = night.start
        end = night.end
        corrected = night.corrected
        originalStart = original?.start
        origin = original?.origin
        edited = original?.userEdited
    }
}

private struct OvernightChart: View {
    @Environment(Hub.self) private var hub
    let stages: StageSummary
    let times: StageTimes
    let session: SourceSession
    let window: OvernightWindow
    @State private var cursor: SignalPoint?
    @State private var series: SignalSeries?
    @State private var movement: MovementTrace?
    @State private var pulseLoaded: Int?
    @State private var loaded: Int?
    @State private var failed: Int?

    private func current(_ revision: Int) -> Bool {
        !Task.isCancelled && !hub.changingSource && hub.foreground && hub.tab == .sleep &&
        session.token == hub.source?.token && window.store == hub.source.map({ ObjectIdentifier($0.store) }) &&
        window.day == hub.dashboard.day && window.localZone == hub.clock.calendar.timeZone &&
        hub.dashboard.revision == revision
    }

    // A pulse point is a one-minute mean. Only pair it with a stage when
    // the whole bucket is inside that recorded period, never across a gap.
    private func readingTime(_ date: Date, withDate: Bool) -> String {
        let stamp = times.stamp(date, withDate: withDate)
        guard let i = stages.index(at: date) else { return stamp }
        let period = stages.segments[i]
        guard period.end >= min(stages.end, date.addingTimeInterval(60)) else { return stamp }
        return "\(stamp) · \(period.phase.name)"
    }

    var body: some View {
        let request = hub.dashboard.revision
        VStack(spacing: 0) {
            if hub.changingSource {
                EmptyView()
            } else if failed == request {
                Button("Retry overnight heart rate") { failed = nil }.frame(minHeight: 44).sectionRule()
            } else if loaded != nil || pulseLoaded == request, let series, !series.isEmpty || movement != nil {
                VStack(alignment: .leading, spacing: 12) {
                    if !series.isEmpty {
                        FlexibleRow(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Overnight heart rate").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                                Text(cursor.map { readingTime($0.at, withDate: false) } ?? "Average").font(.footnote.monospacedDigit())
                                    .foregroundStyle(Palette.soft)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Reading(metric: .heartRate, value: cursor?.value ?? series.mean, size: 24)
                        }
                        SignalPlot(metric: .heartRate, data: series, span: stages.start...stages.end, height: 114,
                                   hourly: true, hourlyStamp: { date, spoken in
                                       spoken ? readingTime(date, withDate: true) : times.stamp(date)
                                   }, tickCount: times.hourlyTicks, selection: $cursor)
                    }
                    if let movement {
                        MovementStrip(trace: movement, cursor: cursor?.at, showsTimes: series.isEmpty, times: times)
                    }
                }.sectionRule()
            } else if loaded == nil {
                ReadProgress("Loading overnight readings").font(.footnote)
                    .frame(maxWidth: .infinity, minHeight: 64).sectionRule()
            }
        }
        .onChange(of: times.label) { cursor = nil }
        .background {
            if hub.foreground && !hub.changingSource && loaded != request && failed != request {
                VisibleTask(tab: .sleep, id: request) {
                    do {
                        let samples = try await session.store.buckets(.heartRate, from: stages.start, to: stages.end,
                                                                      interval: 60, source: session.id)
                        try await session.check()
                        guard current(request) else { return }
                        let pulse = PulseOverview(buckets: samples).series
                        // On first load pulse can appear immediately. During refresh,
                        // swap both channels together so movement never blinks out.
                        if loaded == nil {
                            cursor = pulse.retained(cursor)
                            series = pulse
                            pulseLoaded = request
                        }
                        let motion = try? await session.overnightMovement(from: stages.start, to: stages.end)
                        try await session.check()
                        guard current(request) else { return }
                        cursor = pulse.retained(cursor)
                        if series != pulse { series = pulse }
                        if movement?.data != motion { movement = motion.map(MovementTrace.init) }
                        loaded = request
                    } catch {
                        guard current(request) else { return }
                        series = nil
                        movement = nil
                        cursor = nil
                        loaded = nil
                        failed = request
                    }
                }
            }
        }
    }
}
