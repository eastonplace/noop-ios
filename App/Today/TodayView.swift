import SwiftUI
import NOOPLogic
import NOOPMetrics
import NOOPTraining
import NOOPPipeline
import NOOPStorage

struct TodayView: View {
    @Environment(Hub.self) private var hub

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                DayHeader(tab: .today)
                if hub.needsConnection, let name = hub.source?.source.displayName {
                    Button { hub.panel = .device } label: {
                        HStack {
                            Text("\(name) · Offline")
                            Spacer()
                            Chev()
                        }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("today.history")
                }
                if let data = hub.dashboard.data {
                    let page = data.page
                    let noData = page.summary == nil && data.pulse.count == 0
                    let hasOverview = !noData || (hub.wrist.paired && !hub.needsConnection)
                    if hub.needsConnection && noData {
                        EmptyState(title: "No readings on this day", detail: "Pick another day in this WHOOP’s history.",
                                   symbol: "calendar", label: "Choose date") { hub.panel = .calendar }
                    } else if !hasOverview {
                        ConnectPanel()
                    } else {
                        let target = page.summary?.metrics["target"].flatMap { (0.01...21).contains($0) ? $0 : nil }
                        Scores(target: target)
                            .task(id: hub.dashboard.revision) {
                                guard hub.dashboard.current, let summary = page.summary,
                                      summary.model != MetricsEngine.modelID, !page.sessions.isEmpty,
                                      !hub.launch.demo, let source = hub.source else { return }
                                await hub.dashboard.readCurrentStrain(from: source, options: hub.options)
                            }
                        if let issue = hub.dashboard.error {
                            Text(issue).font(.subheadline).foregroundStyle(Palette.orange)
                        } else if !hub.needsConnection && hub.dashboard.current && hub.wrist.paired {
                            SyncLink(last: data.measured)
                        }
                        if page.summary?.isReviewedHistory == true {
                            Group {
                                if let seconds = page.summary?.metrics["reviewCoverageSeconds"], seconds.isFinite, seconds > 0 {
                                    Text("Estimated from \(Language.duration(minutes: seconds / 60)) of WHOOP readings")
                                } else {
                                    Text("Estimated from earlier WHOOP readings")
                                }
                            }
                            .font(.footnote).foregroundStyle(Palette.soft)
                            .accessibilityIdentifier("today.estimated")
                        } else if page.summary == nil || page.summary?.isStandaloneStress == true,
                                  !hub.dashboard.current, data.pulse.count > 0,
                                  hub.historyEnabled, let session = hub.source {
                            EarlierDaysLink(session: session, day: hub.dashboard.day)
                        }
                    }
                    Agenda(showQuickStart: hasOverview, workouts: page.sessions, needsReview: !data.reviewable.isEmpty)
                    if hasOverview {
                        if !hub.preferences.value.tiles.isEmpty {
                            TopReadings(data: data).sectionRule(12)
                        }
                        HeartPanel(data: data).id(page.key)
                    }
                    if page.summary != nil {
                        if let highlight = TodayHighlight.pick(from: data.series, day: hub.dashboard.day, clock: hub.clock,
                                                               reset: hub.preferences.value.baselineReset) {
                            TodayHighlightRow(highlight: highlight)
                        }
                        TodayMetrics(data: data)
                    }
                    OptionalTools()
                    if !hub.needsConnection && !hub.wrist.paired && page.summary != nil { ConnectPanel() }
                    if let end = data.measured, end <= Date(), hub.dashboard.current {
                        Text("Last reading \(end, format: Date.FormatStyle(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(Palette.faint)
                            .frame(maxWidth: .infinity)
                    }
                } else { DayLoading() }
            }
            .padding(.horizontal, 16).padding(.bottom, 28)
        }
        .customScroll()
        .pullToUpdate(.today)
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityIdentifier("today.screen")
    }
}

struct DayLoading: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        if let error = hub.dashboard.error {
            EmptyState(title: "Day unavailable", detail: error, symbol: "arrow.clockwise", label: "Try again") {
                Task { await hub.reload() }
            }
        } else {
            ReadProgress("Loading day", showsTitle: false).frame(maxWidth: .infinity, minHeight: 150)
        }
    }
}

private struct ConnectPanel: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            StrapDrawing(height: 164)
            Text("Connect your WHOOP").font(.title2.weight(.medium))
            Text("Bring your strap close to this iPhone. Your first readings will appear here as they arrive.")
                .font(.subheadline).foregroundStyle(Palette.soft)
            Button("Find my WHOOP") { hub.panel = .device }.buttonStyle(PrimaryStyle())
                .accessibilityIdentifier("today.connect")
        }.sectionRule(20)
    }
}

private struct SyncLink: View {
    @Environment(Hub.self) private var hub
    let last: Date?
    var body: some View {
        let wrist = hub.wrist
        let failed = hub.historyEnabled && !wrist.busy && wrist.syncIssue != nil
        let silent = wrist.signalIssue != nil
        if !wrist.connected || failed || silent {
            Button { hub.panel = .device } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(!wrist.connected ? wrist.state : failed ? "Sync interrupted" : "No recent heart rate")
                        if silent && !failed {
                            Text("Check strap fit and connection")
                        } else if let date = wrist.syncAt ?? last, date <= Date() {
                            if wrist.syncAt != nil { Text("Last sync \(date, style: .relative) ago") }
                            else { Text("Last reading \(date, style: .relative) ago") }
                        }
                    }
                    Spacer(minLength: 2)
                    if wrist.connected { Text("Review") }
                    Chev()
                }.font(.footnote.weight(.medium))
                    .foregroundStyle(Palette.orange)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityIdentifier("today.sync")
        }
    }
}

/// Keep missing days in their real positions, even at either end of the plot.
private struct TodayTrace: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    let key: Measure
    let series: SignalSeries
    var intraday = false
    var pinned = false

    var body: some View {
        let end = hub.clock.start(of: hub.dashboard.day)
        let days = hub.clock.shifted(end, by: -13)...end
        let height: CGFloat = type.isAccessibilitySize ? 54 : (type >= .xxLarge || key == .stress ? 42 : 33)
        Sparkline(series: series, color: pinned ? Color(white: 0.88) : Palette.soft,
                  bars: key == .stress, height: pinned ? height : 24, span: intraday ? nil : days)
            .accessibilityHidden(true)
    }
}

/// Reorder once in Customize Today. The first two measurements stay together
/// near the scores. An hour-stamped stress value uses the matching daytime
/// series. Daily values use the selected day and up to 13 earlier days.
struct TopReadings: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    let data: DailyOverview
    var preview = false

    var body: some View {
        let keys = hub.preferences.value.tiles.prefix(2)
        if !keys.isEmpty {
            FlexibleRow(spacing: type.isAccessibilitySize ? 18 : 32) {
                ForEach(keys) { key in
                    let recent = key == .stress ? hub.dashboard.hourlyStress.last : nil
                    let personal = recent != nil && data.page.report?.usesPersonalStress == true
                    let value = recent?.score ?? data.page.summary?.read(key)
                    let amount = hub.units.value(value, key)
                    let unit = key == .stress ? "/ 3" : key == .steps ? "" : hub.units.unit(key)
                    let label = personal ? "Personal stress" : key.label
                    let trace = recent == nil ? data.series[key] : hub.dashboard.hourlySeries
                    let hasTrace = value != nil && (trace?.points.count ?? 0) > 1
                    let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
                        : AnyLayout(HStackLayout(spacing: 8))
                    let reading = layout {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 5) {
                                Text(label).font(.footnote.weight(.medium)).foregroundStyle(Palette.soft)
                                if !preview { Chev() }
                            }
                            if amount == "—" {
                                Text(missingValue(for: key))
                                    .font(.subheadline).foregroundStyle(Palette.soft)
                            } else {
                                HStack(alignment: .firstTextBaseline, spacing: 4) {
                                    Text(amount).numeric(25)
                                    if !unit.isEmpty { Text(unit).font(.caption).foregroundStyle(Palette.soft) }
                                }.lineLimit(1).minimumScaleFactor(0.75)
                            }
                            if let recent {
                                Text(recent.at, format: .dateTime.hour())
                                    .font(.caption2).foregroundStyle(Palette.soft)
                                    .environment(\.timeZone, data.page.summary?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? hub.clock.calendar.timeZone)
                            }
                        }.layoutPriority(1)
                        if hasTrace, let trace {
                            if type < .xxLarge { Spacer(minLength: 0) }
                            TodayTrace(key: key, series: trace, intraday: recent != nil, pinned: true)
                                .frame(minWidth: 34, maxWidth: type >= .xxLarge ? .infinity : 110)
                        }
                    }
                    // Reserve the hour line in the live preview even when a
                    // reorder moves Stress out of the first two positions.
                    .frame(maxWidth: .infinity, minHeight: preview || key == .stress ? 66 : 50, alignment: .leading)
                    .contentShape(Rectangle())
                    let description = spoken(key, amount: amount, unit: unit, hour: recent?.at)
                    if preview {
                        reading.accessibilityElement(children: .ignore)
                            .accessibilityLabel(label).accessibilityValue(description)
                    } else {
                        Button { hub.panel = .measure(key) } label: { reading }
                            .buttonStyle(.plain)
                            .accessibilityLabel(label).accessibilityValue(description)
                            .accessibilityHint(hasTrace && recent == nil ? "14-day trend. Open details" : "Open details")
                            .accessibilityIdentifier("today.\(key.rawValue)")
                    }
                }
            }
            .overlay {
                if keys.count == 2 && !type.isAccessibilitySize {
                    Rectangle().fill(Palette.divider).frame(width: 0.5, height: 44)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
        }
    }

    private func missingValue(for key: Measure) -> String {
        if key == .stress {
            if hub.dashboard.stressFailed { return "Read failed" }
            if hub.dashboard.needsHourlyStress && hub.dashboard.legacyStress == nil { return "Checking…" }
            return "Not enough data"
        }
        return data.page.summary?.fromLegacyStore == true ? "Not saved" : "No reading"
    }

    private func spoken(_ key: Measure, amount: String, unit: String, hour: Date?) -> String {
        guard amount != "—" else { return missingValue(for: key) }
        if key == .hrv { return "\(amount) milliseconds" }
        if key == .stress {
            guard let hour else { return "\(amount) out of 3" }
            let zone = data.page.summary?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? hub.clock.calendar.timeZone
            let stamp = hour.formatted(Date.FormatStyle(timeZone: zone).hour())
            return "\(amount) out of 3, \(stamp)"
        }
        return amount + " " + unit
    }
}

private struct Agenda: View {
    let showQuickStart: Bool
    let workouts: [StoredWorkout]
    let needsReview: Bool
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let training = hub.training
        let plans = hub.preferences.value.features.trainingPlans
            ? training.plans(on: hub.dashboard.day, calendar: hub.clock.calendar) : []
        let canStart = hub.dashboard.current && !training.isActive && !hub.needsConnection
        if !workouts.isEmpty || needsReview || !plans.isEmpty || (showQuickStart && canStart) {
            VStack(alignment: .leading, spacing: 2) {
                FlexibleRow(spacing: type.isAccessibilitySize ? 0 : 8) {
                    Button { hub.open(.train) } label: {
                        HStack(spacing: 6) {
                            Text(hub.preferences.value.features.trainingPlans && workouts.isEmpty && plans.isEmpty ? "Schedule" : "Training").font(.title3.weight(.semibold))
                            Chev()
                        }.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("today.train")
                    if canStart {
                        Button { training.openSession() } label: {
                            Label(plans.isEmpty ? "Start workout" : "New workout", systemImage: "plus")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(!training.isReady)
                        .accessibilityHint(plans.isEmpty ? "Choose an activity" : "Choose an activity outside your plan")
                        .accessibilityIdentifier("today.start")
                    }
                }
                if !workouts.isEmpty || needsReview {
                    SessionRows(workouts: workouts, needsReview: needsReview)
                }
                if !plans.isEmpty {
                    Text(workouts.isEmpty ? "Planned" : "Still to do")
                        .font(.footnote.weight(.medium)).foregroundStyle(Palette.soft)
                        .padding(.top, workouts.isEmpty ? 0 : 10).padding(.bottom, 3)
                }
                ForEach(plans.prefix(2)) { plan in
                    Button {
                        if canStart { training.openPlan(plan.id) } else { hub.open(.train) }
                    } label: {
                        HStack(spacing: 12) {
                            if type <= .xLarge { PlanArtwork(plan: plan, training: training, dimension: 36) }
                            VStack(alignment: .leading, spacing: 4) {
                                Text(plan.title).font(.body.weight(.medium))
                                HStack(spacing: 5) {
                                    if let minutes = plan.minutes { Text("\(minutes) min ·") }
                                    if plan.hasTime { Text(plan.date, style: .time) }
                                    else { Text("Anytime") }
                                }.font(.footnote).foregroundStyle(Palette.soft).monospacedDigit()
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if canStart {
                                Image(systemName: "play.fill").font(.caption)
                                    .frame(width: 33, height: 33).background(Palette.raised, in: Circle())
                                    .accessibilityHidden(true)
                            } else { Chev() }
                        }.frame(minHeight: 55).contentShape(.rect)
                    }.buttonStyle(.plain)
                    .accessibilityHint(canStart ? "Set up this workout" : "Show in Train")
                    .accessibilityIdentifier("today.plan.\(plan.id)")
                }
                if plans.count > 2 {
                    Button { hub.open(.train) } label: {
                        Text("See all \(plans.count) planned workouts").font(.subheadline)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
                    }
                }
            }.sectionRule(4)
        }
    }
}

private struct SessionRows: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    let workouts: [StoredWorkout]
    let needsReview: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(workouts) { record in
                let recap = hub.training.todaySession(record.id, start: record.start, calendar: hub.clock.calendar)
                Button {
                    hub.reviewTodayWorkout(record.id)
                } label: {
                    HStack(spacing: 14) {
                        if type <= .xLarge {
                            if recap?.run == true {
                                RunOutlineIcon(model: hub.training, id: record.id)
                            } else {
                                SportArtwork(sport: record.origin == "lifting" ? "Strength" : record.sport, dimension: 36)
                                    .frame(width: 39, height: 39)
                            }
                        }
                        FlexibleRow(spacing: 8) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(recap?.title ?? record.sport).font(.body.weight(.medium))
                                    Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(Palette.soft)
                                        .accessibilityLabel("Completed")
                                }
                                if hub.preferences.value.features.trainingPlans, let plan = hub.training.matchedPlan(for: record.id) {
                                    Text("Counts for \(plan.title)").font(.caption).foregroundStyle(Palette.soft)
                                }
                                let duration = Language.duration(minutes: (record.duration ?? record.end.timeIntervalSince(record.start)) / 60)
                                if let recap {
                                    Text("\(recap.detail) · \(duration)").font(.footnote.monospacedDigit())
                                        .foregroundStyle(Palette.soft)
                                        .accessibilityLabel("\(record.start, style: .time), \(recap.detail), \(duration)")
                                } else {
                                    Text("\(record.start, style: .time) · \(duration)")
                                        .font(.footnote).foregroundStyle(Palette.soft)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if let strain = record.strain {
                                let value = hub.units.value(strain * 0.21, .strain)
                                HStack(alignment: .firstTextBaseline, spacing: 5) {
                                    Text(value).numeric(19).foregroundStyle(Palette.blue)
                                    Text("Strain").font(.caption).foregroundStyle(Palette.soft)
                                }.accessibilityElement(children: .ignore).accessibilityLabel("Strain \(value)")
                            }
                        }
                        Chev()
                    }.frame(minHeight: 52).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("today.activity")
            }
            if needsReview {
                Button { hub.panel = .reviewActivity } label: {
                    HStack {
                        Text("Review detected activities")
                        Spacer()
                        Chev()
                    }.font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }
    }
}

private struct TodayMetrics: View {
    @State private var expanded = false
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var size
    let data: DailyOverview
    var body: some View {
        let remaining = hub.preferences.value.tiles.dropFirst(2)
        VStack(spacing: 0) {
            HStack {
                if !remaining.isEmpty {
                    Text("Health metrics").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if remaining.contains(where: { (data.series[$0]?.points.count ?? 0) > 1 }) {
                        Button { expanded.toggle() } label: {
                            HStack(spacing: 5) {
                                Text("14 days")
                                Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                            }
                            .font(.footnote).foregroundStyle(Palette.soft)
                            .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(expanded ? "Hide 14-day ranges" : "Show 14-day ranges")
                        .accessibilityIdentifier("today.ranges")
                    }
                }
                Button { hub.panel = .personalize } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "slider.horizontal.3").font(.subheadline).frame(width: 28)
                        if remaining.isEmpty { Text("Customize metrics").font(.subheadline); Spacer() }
                    }.frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Customize metrics").accessibilityIdentifier("today.customize")
            }
            ForEach(remaining) { metric in
                let latest = metric == .stress ? hub.dashboard.hourlyStress.last : nil
                let value = latest?.score ?? data.page.summary?.read(metric)
                let zone = data.page.summary?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? hub.clock.calendar.timeZone
                let hour = latest.map { $0.at.formatted(Date.FormatStyle(timeZone: zone).hour()) }
                let title = metric.label + (hour.map { " · " + $0 } ?? "")
                Button { hub.panel = .measure(metric) } label: {
                    FlexibleRow(spacing: 8) {
                        Text(title).font(.subheadline)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if size < .xxLarge {
                            Group {
                                if latest != nil, hub.dashboard.hourlyStress.count > 1 {
                                    TodayTrace(key: metric, series: hub.dashboard.hourlySeries, intraday: true)
                                } else if latest == nil, let series = data.series[metric], series.points.count > 1 {
                                    TodayTrace(key: metric, series: series)
                                } else { Color.clear }
                            }.frame(width: 64, height: 25)
                        }
                        HStack(spacing: 5) {
                            if metric == .steps { Text(hub.units.value(value, metric)).numeric(17, relativeTo: .body) }
                            else { Reading(metric: metric, value: value, size: 17) }
                            Chev()
                        }.frame(minWidth: size < .xxLarge ? 104 : 0, alignment: .trailing)
                    }.frame(minHeight: 52).contentShape(Rectangle()).sectionRule(0)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title), \(value == nil ? "Unavailable" : hub.units.value(value, metric, units: true))")
                .accessibilityIdentifier("today.\(metric.rawValue)")
                if expanded, let values = data.series[metric], values.points.count > 1 {
                    MetricRange(metric: metric, values: values)
                }
            }
        }.sectionRule(1)
    }
}

private struct OptionalTools: View {
    @Environment(Hub.self) private var hub
    var body: some View {
        let features = hub.preferences.value.features
        if features.journal || features.breathe {
            VStack(spacing: 0) {
                if features.journal { link("Journal", .journal) }
                if features.journal && features.breathe { Hairline() }
                if features.breathe { link("Breathe", .breathe) }
            }.sectionRule(0)
        }
    }

    private func link(_ title: String, _ panel: Panel) -> some View {
        Button { hub.panel = panel } label: {
            HStack {
                Text(title).font(.body.weight(.medium))
                Spacer()
                Chev()
            }.frame(minHeight: 54).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("link.\(title.lowercased())")
    }
}
