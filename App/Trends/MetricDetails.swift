import SwiftUI
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage

extension Measure {
    var note: String {
        switch self {
        case .recovery: "Combines your overnight HRV, resting heart rate, breathing and sleep relative to your recent baseline. Days without enough signal remain blank."
        case .strain: "Strain grows more slowly as your day gets harder. NOOP counts heart rate once, even during overlapping workouts. A recorded session gives moderate effort more weight. Logging sets in Lift adds resistance work that heart rate can miss."
        case .sleep: "Compares recorded sleep with your individual sleep need. Open Sleep to see the measured stages, edit times or plan your wake-up."
        case .heartRate: "Each point summarizes readings taken during that minute. Gaps mean there were no usable readings. The raw readings determine your low, average and peak."
        case .hrv: "How much the interval between successive heartbeats varies during sleep. NOOP uses filtered beat intervals and shows RMSSD in milliseconds."
        case .restingHR: "A resting pulse estimated from overnight readings. Compare with your own recent nights."
        case .stress: "A relative estimate from heart rate outside workouts. Movement, heat and other factors also change heart rate."
        case .respiratoryRate: "Estimated breaths per minute during the night. A missing reading means there wasn’t enough supported sensor data."
        case .oxygen: "Estimated blood oxygen saturation from supported overnight measurements. Uncalibrated optical signals are excluded."
        case .temperature: "How the measured temperature at your wrist differs from your recent overnight average."
        case .steps: "A daily estimate from your strap’s movement counter or a selected Apple Health source. Resets and implausible jumps are excluded."
        case .energy: "Estimated daily calories from your profile and measured activity. Energy from a connected source can fill gaps."
        case .sleepMinutes: "Time recorded asleep. Time spent awake or without a detected stage may reduce this relative to your total time in bed."
        case .efficiency: "The fraction of time in bed recorded as sleep."
        case .deep: "Time estimated in deep sleep during your main sleep window."
        case .rem: "Time estimated in rapid eye movement sleep during your main sleep window."
        case .sleepNeed: "Your sleep goal adjusted for recent strain, sleep debt and naps when the data is available."
        case .sleepDebt: "An estimate of unmet sleep need carried over from earlier days."
        case .trainingLoad: "This is your 7-day training load. Recent Strain counts more. Open Train to compare it with your 42-day baseline."
        case .weight: "Weight from your chosen sources, displayed in your preferred units."
        case .hydration: "Total fluid recorded in Journal for the selected date."
        case .caffeine: "Total caffeine recorded in Journal for the selected date."
        case .mood: "Your daily check-in from Journal."
        }
    }
}

struct MetricDetails: View {
    @Environment(Hub.self) private var hub
    let metric: Measure
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if metric == .heartRate {
                    if let data = hub.dashboard.data {
                        HeartPanel(data: data, detail: true).id(data.page.key)
                        SignalExplorerLink().sectionRule(8)
                    } else { DayLoading() }
                } else {
                    if metric == .stress {
                        let hours = hub.dashboard.hourlyStress
                        if !hours.isEmpty {
                            StressChart()
                        } else if hub.dashboard.stressFailed {
                            Button("Retry hourly readings") { Task { await hub.reload() } }
                                .frame(minHeight: 44)
                        } else if hub.dashboard.needsHourlyStress && hub.dashboard.legacyStress == nil {
                            Text("Checking daytime readings…").font(.subheadline).foregroundStyle(Palette.soft)
                        } else {
                            Text("No hourly estimate").font(.body.weight(.medium))
                            Text("Relative stress needs five minutes of heart rate in each of two different hours after waking, between 6 AM and 10 PM. Workout time doesn’t count.")
                                .font(.subheadline).foregroundStyle(Palette.soft)
                        }
                    }
                    if metric == .strain, let value = hub.dashboard.currentStrain {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Live estimate  ·  " + hub.units.value(value, .strain)).font(.title2.weight(.semibold))
                            Text("Today’s readings and workouts use the new scoring model. The chart below keeps the score saved before the update.")
                                .font(.subheadline).foregroundStyle(Palette.soft)
                        }
                    }
                    TrendsGraph(metric: metric, count: 30, showHistory: false)
                }
                if let report = hub.dashboard.page?.report {
                    switch metric {
                    case .recovery: drivers(report)
                    case .strain: zones(report)
                    default: EmptyView()
                    }
                }
                if metric == .sleep {
                    Button("Explore this night") { hub.open(.sleep) }.buttonStyle(PrimaryStyle())
                }
                explanation
                if metric != .heartRate {
                    if hub.tab != .trends || hub.trend != metric {
                        Button("Explore in Trends") { hub.open(.trends(metric)) }
                            .buttonStyle(PrimaryStyle())
                    }
                    if hub.source != nil { SignalExplorerLink().sectionRule(8) }
                }
            }.padding(20)
        }.customScroll().navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline).accessibilityIdentifier("detail.\(metric.rawValue)")
    }

    // The 30-day chart already identifies its focused day. Keep a fixed date
    // in the title only for panels that also include single-day readings.
    private var title: String {
        let report = hub.dashboard.page?.report
        let showsDay = metric == .heartRate || metric == .stress ||
            (report != nil && (metric == .recovery || metric == .strain))
        return showsDay ? "\(metric.label) · \(selectedDate)" : metric.label
    }

    private var selectedDate: String {
        let date = hub.dashboard.day
        return hub.clock.calendar.isDate(date, equalTo: Date(), toGranularity: .year)
            ? date.formatted(.dateTime.month(.abbreviated).day())
            : date.formatted(.dateTime.month(.abbreviated).day().year())
    }

    var explanation: some View {
        VStack(alignment: .leading, spacing: 11) {
            SurfaceTitle("About this metric").accessibilityAddTraits(.isHeader)
            Text(metric.note).font(.subheadline).foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true)
            if metric == .efficiency, hub.dashboard.summary?.fromLegacyStore == true {
                Text("This is the efficiency saved by NOOP 2.0.4. The older Sleep screen calculated a separate percentage from the recorded stages, which could leave out unstaged time.")
                    .font(.footnote).foregroundStyle(Palette.soft)
            }
            if metric == .stress, hub.dashboard.needsHourlyStress {
                Text("NOOP estimates these hours from recorded heart rate. Your saved daily scores stay unchanged.")
                    .font(.caption).foregroundStyle(Palette.soft)
            } else if let value = hub.dashboard.summary, ![.mood, .caffeine, .hydration, .heartRate].contains(metric) {
                Divider()
                Text(sourceNote(value)).font(.caption).foregroundStyle(Palette.soft)
            }
        }.sectionRule()
    }

    private func sourceNote(_ value: DaySummary) -> String {
        if metric == .trainingLoad {
            return "Uses saved daily Strain. A comparison needs at least 14 measured days. Three consecutive missing days restart the count."
        }
        if value.fromLegacyStore {
            if metric == .strain, value.strain != nil {
                return value.strainVersion == 2
                    ? "Calculated Strain preserved from NOOP 2.0.4."
                    : "Saved in 2.0.4 for comparison. This value stays out of your Strain baseline."
            }
            return "Preserved from NOOP 2.0.4"
        }
        return value.model.hasPrefix("import") ? "Imported history" : "Saved on this iPhone"
    }

    @ViewBuilder func drivers(_ report: DayReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SurfaceTitle("Recovery factors")
            if report.recoveryDrivers.isEmpty {
                Text("Building your baseline · \(report.baselineNights) measured nights")
                    .font(.subheadline).foregroundStyle(Palette.soft)
            } else {
                ForEach(report.recoveryDrivers, id: \.metric.rawValue) { driver in
                    let key = driver.metric == .skinTemperature ? Measure.temperature : Measure(rawValue: driver.metric.rawValue) ?? .sleep
                    let effect = driver.deviation * driver.weight
                    LabeledContent {
                        Text(hub.units.value(hub.dashboard.summary?.read(key), key, units: true))
                            .font(.body.weight(.medium)).monospacedDigit().foregroundStyle(Palette.ink)
                    } label: {
                        Text(key.label).font(.subheadline)
                        Text(abs(effect) < 0.01 ? "Neutral" : effect > 0 ? "Raised Recovery" : "Lowered Recovery").captionLabel()
                    }
                }
                Text("Each direction reflects its contribution to this score. Your baseline includes \(report.baselineNights) measured nights.").captionLabel()
            }
        }.sectionRule()
    }

    @ViewBuilder func zones(_ report: DayReport) -> some View {
        let total = report.zoneSeconds.reduce(0, +)
        if total > 0 {
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent {
                    Text(Language.duration(minutes: total / 60)).monospacedDigit()
                } label: { SurfaceTitle("Time in zones") }
                let colors = [Palette.soft, Palette.blue, Palette.ink, Palette.yellow, Palette.orange, Palette.coral]
                ForEach(report.zoneSeconds.indices.reversed(), id: \.self) { index in
                    let seconds = report.zoneSeconds[index]
                    let duration = Language.duration(minutes: seconds / 60)
                    HStack {
                        Text("Z\(index)").font(.caption.weight(.medium)).frame(minWidth: 25)
                        ProgressView(value: seconds, total: total)
                            .tint(colors[min(index, colors.count - 1)])
                        Text(duration).font(.caption).monospacedDigit().frame(minWidth: 60, alignment: .trailing)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(index == 0 ? "Below zone one" : "Zone \(index)")
                    .accessibilityValue(duration)
                }
            }.sectionRule()
        }
    }
}

struct StressChart: View {
    @Environment(Hub.self) private var hub
    @Environment(\.locale) private var locale
    var showDate = false
    @State private var cursor: SignalPoint?

    var body: some View {
        let personal = hub.dashboard.page?.report?.usesPersonalStress == true
        let series = hub.dashboard.hourlySeries
        let zone = hub.dashboard.summary?.timeZoneID.flatMap(TimeZone.init(identifier:)) ?? hub.clock.calendar.timeZone
        let focus = series.retained(cursor) ?? series.last
        VStack(alignment: .leading, spacing: 15) {
            SurfaceTitle(personal ? "Personal stress" : "Daytime stress")
            FlexibleRow(spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Reading(metric: .stress, value: focus?.value)
                    Text("/ 3").font(.subheadline).foregroundStyle(Palette.soft)
                }.accessibilityElement(children: .combine)
                if let focus {
                    Text(focus.at, format: Date.FormatStyle(date: showDate ? .abbreviated : .omitted,
                                                           time: .shortened, timeZone: zone).showingTime(in: locale)).captionLabel()
                }
            }
            SignalPlot(metric: .stress, data: series, range: 0...3, height: 128, bars: true,
                       hourly: true, hourlyStamp: { date, spoken in
                           date.formatted(Date.FormatStyle(date: spoken ? .abbreviated : .omitted,
                                                          time: .shortened, timeZone: zone).showingTime(in: locale))
                       }, maxGap: 900, selection: $cursor)
            if hub.preferences.value.features.breathe {
                Button { hub.panel = .breathe } label: {
                    HStack { Text("Breathe"); Spacer(); Chev() }
                        .frame(minHeight: 44).contentShape(Rectangle())
                }
            }
        }.sectionRule().accessibilityIdentifier("stress.hourly")
    }
}

struct ShareReport: View {
    @Environment(Hub.self) private var hub
    private struct Query: Equatable {
        let store: ObjectIdentifier
        let token: SourceToken
        let day: Date
        let revision: Int
        let zone: TimeZone
        let metric: Measure
        let days: Int
        let units: DisplayUnits
    }

    private struct Report {
        let query: Query
        let card: ShareCard
        let picture: UIImage?
        let csv: String
    }

    @State private var report: Report?
    @State private var unavailable: Query?

    private var query: Query? {
        guard hub.ready, !hub.changingSource, let source = hub.source else { return nil }
        return Query(store: ObjectIdentifier(source.store), token: source.token, day: hub.dashboard.day,
                     revision: hub.dashboard.revision, zone: hub.clock.calendar.timeZone,
                     metric: hub.trend, days: hub.trendDays, units: hub.units)
    }

    var body: some View {
        let request = query
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let report, report.query == request {
                    report.card.environment(\.timeZone, report.query.zone)
                    Text("The report includes only the dates and metric shown above. Choose a recipient in the share sheet.")
                        .font(.footnote).foregroundStyle(Palette.soft)
                    if let picture = report.picture {
                        let image = Image(uiImage: picture)
                        ShareLink(item: image, preview: SharePreview("NOOP · \(report.query.metric.label)", image: image)) {
                            Label("Share report", systemImage: "square.and.arrow.up")
                        }.buttonStyle(PrimaryStyle())
                    }
                    ShareLink(item: report.csv) {
                        Text("Share values as text")
                            .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                } else if request == nil || unavailable == request {
                    TrendNotice(title: "No report available", detail: "Choose a metric and range with readings.")
                } else {
                    ReadProgress("Preparing report").frame(maxWidth: .infinity, minHeight: 200)
                }
            }.padding(20)
        }
        .customScroll()
        .navigationTitle("Share report").navigationBarTitleDisplayMode(.inline)
        .task(id: request) { await load(request) }
    }

    private func load(_ request: Query?) async {
        guard !Task.isCancelled, query == request else { return }
        report = nil
        unavailable = nil
        guard let request, let source = hub.source else { return }
        let clock = DayClock(request.zone)
        let metric = request.metric
        do {
            let data = try await TrendData.points(for: metric, end: request.day, length: request.days,
                                                  clock: clock, session: source)
            try await source.check()
            guard !Task.isCancelled, query == request else { return }
            guard !data.isEmpty else { unavailable = request; return }
            let card = ShareCard(metric: metric, days: request.days, date: request.day,
                                 series: data, units: request.units)
            let renderer = ImageRenderer(content: card.frame(width: 380)
                .environment(\.colorScheme, .dark).environment(\.timeZone, request.zone))
            renderer.scale = 3
            let unit = metric.isDuration ? "min" : request.units.unit(metric)
            let title = [metric.label, unit].filter { !$0.isEmpty }.joined(separator: " ")
            let rows = data.points.map { clock.key($0.at) + "," + String(request.units.converted($0.value, metric)) }
            report = Report(query: request, card: card, picture: renderer.uiImage,
                            csv: (["Date,\(title)"] + rows).joined(separator: "\n"))
        } catch {
            if !Task.isCancelled, query == request { unavailable = request }
        }
    }
}

private struct ShareCard: View {
    @Environment(\.timeZone) private var zone
    let metric: Measure
    let days: Int
    let date: Date
    let series: SignalSeries
    let units: DisplayUnits
    var body: some View {
        let start = DayClock(zone).shifted(date, by: 1 - days)
        let tint = metric.color(for: series.last?.value)
        VStack(alignment: .leading, spacing: 20) {
            LabeledContent("NOOP", value: "\(days) days").font(.subheadline.weight(.medium))
            Hairline()
            VStack(alignment: .leading, spacing: 4) {
                Text(metric.label + " average").font(.body.weight(.medium)).foregroundStyle(Palette.soft)
                Text(units.value(series.mean, metric, units: true)).numeric(39).lineLimit(1).minimumScaleFactor(0.6)
            }
            VStack(spacing: 7) {
                Sparkline(series: series, color: tint, height: 108, span: start...date)
                HStack {
                    Text(start, format: .dateTime.month(.abbreviated).day().year())
                    Spacer()
                    Text(date, format: .dateTime.month(.abbreviated).day().year())
                }.captionLabel()
            }
            Hairline()
            FlexibleRow {
                Stat(title: "Low", value: units.value(series.low, metric, units: true))
                Stat(title: "High", value: units.value(series.high, metric, units: true))
                Stat(title: "Readings", value: "\(series.points.count)")
            }
        }.padding(.vertical, 22).padding(.horizontal, 16).foregroundStyle(.white).background(Palette.canvas)
    }
}
