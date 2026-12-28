#if os(iOS)
import Charts
import NOOPLogic
import NOOPMetrics
import SwiftUI

/// One immutable, source-scoped snapshot serves both Train and Insights.
public struct TrainingLoadDetail: View {
    private let series: TrainingLoadSeries
    private let units: DisplayUnits
    private let days: [TrainingLoadSeries.Day]
    @Environment(\.dynamicTypeSize) private var type

    public init(series: TrainingLoadSeries, units: DisplayUnits) {
        self.series = series
        self.units = units
        // Start at the first available reading. Keep every later date, including gaps.
        days = Array(series.days.drop(while: { $0.strain == nil }))
    }

    public var body: some View {
        DetailPage(title: "Training load") {
            summary
            if !days.isEmpty {
                LoadTimeline(series: series, days: days, units: units).id(days[0].date...series.current.date)
                comparison
                if days.count > 7 { weeks }
                if series.current.load != nil {
                    NextDayLoad(series: series, units: units).id(series.current.date)
                }
            }
            explanation
        }
        .accessibilityIdentifier("trends.trainingLoad.detail")
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let load = series.current.load, let ratio = load.ratio {
                let change = Int((100 * (ratio - 1)).rounded())
                Text(change == 0 ? "In balance" : headline(load)).font(.title.weight(.medium))
                let date = series.stamp(series.current.date)
                Text(change == 0 ? "On \(date), your 7-day load matched your 42-day baseline."
                     : "On \(date), your 7-day load was \(abs(change))% \(change > 0 ? "above" : "below") your 42-day baseline.").note()
            } else {
                Text(unavailable).font(.title2.weight(.medium))
                if series.state == .missingDay {
                    Text("A day without a strain reading has no load estimate.").note()
                } else if series.current.load == nil {
                    Text("Comparisons begin after 14 days with strain readings.").note()
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("trends.trainingLoad.hero")
    }

    private func headline(_ load: TrainingLoad) -> String {
        switch load.tendency {
        case .easing: "Easing off"
        case .holding: "Holding steady"
        case .building: "Building up"
        case .spiking: "Sharp increase"
        case nil: "Training balance"
        }
    }

    private var unavailable: String {
        switch series.state {
        case .noData: "No strain history yet"
        case .missingDay: "No strain on \(series.stamp(series.current.date))"
        case .gap: "\(series.measuredDays) of 14 days since the gap"
        case .insufficient: "\(series.measuredDays) of 14 days recorded"
        case .building, .established: "Too little baseline load to compare"
        }
    }

    @ViewBuilder private var comparison: some View {
        if series.current.load != nil {
            VStack(alignment: .leading, spacing: 12) {
                Text("7-day change to \(series.stamp(series.current.date))").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                if series.acuteChange != nil || series.chronicChange != nil {
                    Reading("7-day load", delta(series.acuteChange), Ink.blue)
                    Reading("42-day load", delta(series.chronicChange))
                } else {
                    Text("No comparable estimate from a week earlier.").note()
                }
                if let peak = series.days.suffix(7).max(by: { ($0.strain ?? -1) < ($1.strain ?? -1) }), peak.strain != nil {
                    Reading("Highest strain · " + series.stamp(peak.date), units.value(peak.strain, .strain))
                }
            }
            .panel()
            .accessibilityIdentifier("trends.trainingLoad.compare")
        }
    }

    private func delta(_ change: Double?) -> String {
        guard let change else { return "—" }
        if units.value(abs(change), .strain) == units.value(0, .strain) { return units.value(0, .strain) }
        return units.value(change, .strain, signed: true)
    }

    private var weeks: some View {
        let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
            : AnyLayout(HStackLayout(spacing: 16))
        return VStack(alignment: .leading, spacing: 12) {
            row {
                Text("Week by week").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("Avg daily strain").font(.footnote).foregroundStyle(Ink.muted)
            }
            ForEach(0..<((days.count + 6) / 7), id: \.self) { offset in
                let week = series.days.dropLast(offset * 7).suffix(7)
                let recorded = week.compactMap(\.strain)
                if let first = week.first, let last = week.last {
                    let range = series.stamp(first.date) + " – " + series.stamp(last.date)
                    let mean = recorded.isEmpty ? nil : recorded.reduce(0,+) / Double(recorded.count)
                    row {
                        Text(range).frame(maxWidth: .infinity, alignment: .leading)
                        HStack(spacing: 12) {
                            StrainColumns(days: week).frame(width: 84, height: 25)
                            Text(units.value(mean, .strain)).frame(minWidth: 40, alignment: .trailing)
                        }.fixedSize(horizontal: true, vertical: false)
                    }
                    .font(.subheadline.monospacedDigit())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(range), \(recorded.count) of 7 measured, average \(units.value(mean, .strain))")
                }
            }
            if days.count % 7 != 0 || days.contains(where: { $0.strain == nil }) {
                Text("Averages use recorded days only.").font(.footnote).foregroundStyle(Ink.muted)
            }
        }
        .panel()
        .accessibilityIdentifier("trends.trainingLoad.weeks")
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How load works").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
            Text("Both estimates give recent strain more weight. The 7-day line reacts faster. The 42-day line shows your longer trend.").note()
            if series.state == .building {
                Text("Your baseline is still forming. You have \(series.measuredDays) of 42 measured days.").note()
            }
            if days.contains(where: { $0.strain == nil }) || series.state == .gap {
                Text("Blank days have no strain reading. Short gaps can lower both estimates. A break of three days restarts the comparison.").note()
            }
            if let load = series.current.load {
                Text(series.current.isSaved ? "This date uses its saved load estimate." : "This estimate uses recorded daily strain. Saved scores stay unchanged.").note()
                Reading("7-day minus 42-day load", delta(load.acute - load.chronic))
                Reading("Days measured", String(load.measuredDays))
            }
            if let target = series.strainTarget {
                Reading("Strain target", units.value(target, .strain, units: true))
            }
        }
    }
}

private extension TrainingLoadSeries {
    func stamp(_ date: Date, full: Bool = false) -> String {
        var format = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone).month(.abbreviated).day()
        if full { format = format.weekday().year() }
        return date.formatted(format)
    }
}

/// Each column is one calendar day, even when the reading is absent.
private struct StrainColumns: View {
    let days: ArraySlice<TrainingLoadSeries.Day>
    var focus: Int? = nil

    var body: some View {
        HStack(spacing: 0) {
            ForEach(days.indices, id: \.self) { index in
                GeometryReader { proxy in
                    if let value = days[index].strain {
                        RoundedRectangle(cornerRadius: 1)
                            .fill(index == focus ? Color.white : Ink.muted.opacity(0.72))
                            .frame(width: min(22, proxy.size.width * 0.66), height: max(2, proxy.size.height * value / 21))
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    }
                }
            }
        }
    }
}

private struct LoadTimeline: View {
    let series: TrainingLoadSeries
    let days: [TrainingLoadSeries.Day]
    let units: DisplayUnits
    @State private var cursor: Int?
    @Environment(\.dynamicTypeSize) private var type

    private var hasLoads: Bool { days.contains { $0.load != nil } }
    private var index: Int { cursor.flatMap { days.indices.contains($0) ? $0 : nil } ?? (days.count - 1) }
    private var day: TrainingLoadSeries.Day { days[index] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Text(day.strain == nil ? "No strain · \(series.stamp(day.date))" : series.stamp(day.date, full: true))
                    .font(.subheadline.weight(.medium))
                Spacer()
                if cursor != nil {
                    Button { cursor = nil } label: {
                        Text(series.current.strain == nil ? "Reset" : "Latest").font(.subheadline).frame(minWidth: 44, minHeight: 44)
                    }
                } else if days.count > 1 {
                    Text("\(days.count) days").font(.footnote).foregroundStyle(Ink.muted)
                }
            }.frame(minHeight: 44)
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                if hasLoads {
                    reading("7-day", day.load?.acute, color: Ink.blue, dash: [])
                    reading("42-day", day.load?.chronic, color: .white, dash: [5, 4])
                    reading("Strain", day.strain, color: Ink.muted)
                } else {
                    let values = days.compactMap(\.strain)
                    reading("Strain", day.strain, color: .white)
                    if values.count > 1 {
                        reading("Average", values.reduce(0,+) / Double(values.count), color: Ink.muted)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("trends.trainingLoad.inspector")
            plot
        }.panel()
    }

    private var dateLabels: some View {
        HStack(spacing: 0) {
            if days.count <= 4 && !type.isAccessibilitySize {
                ForEach(days) { date in
                    Text(series.stamp(date.date)).frame(maxWidth: .infinity)
                }
            } else if days.count > 1 {
                Text(series.stamp(days[0].date))
                Spacer()
                if type < .xxLarge {
                    Text(series.stamp(days[days.count / 2].date))
                    Spacer()
                }
                Text(series.stamp(series.current.date))
            }
        }
        .font(.caption).foregroundStyle(Ink.muted)
    }

    private func reading(_ label: String, _ amount: Double?, color: Color, dash: [CGFloat]? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if let dash {
                    Path { line in
                        line.move(to: .init(x: 0, y: 4))
                        line.addLine(to: .init(x: 14, y: 4))
                    }.stroke(style: .init(lineWidth: 2, dash: dash)).frame(width: 14, height: 8)
                } else if hasLoads {
                    HStack(spacing: 2) {
                        ForEach(0..<3, id: \.self) { _ in Rectangle().frame(width: 3, height: 8) }
                    }
                }
                Text(label).font(.footnote)
            }.foregroundStyle(color)
            Text(units.value(amount, .strain)).figure(.title2).foregroundStyle(color)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var plot: some View {
        let samples = days.compactMap(\.load)
        let values = samples.flatMap { [$0.acute, $0.chronic] }
        let lower = max(0, floor((values.min() ?? 0) - 0.4))
        let upper = min(21, ceil((values.max() ?? 21) + 0.4))
        return HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 10) {
                if !samples.isEmpty { lines(lower...upper) }
                StrainColumns(days: days[...], focus: index).frame(height: samples.isEmpty ? 115 : 44)
                dateLabels
            }
            .overlay {
                GeometryReader { area in
                    ChartTouches(tap: { select($0.x, width: area.size.width) },
                                 scrub: { _, point in select(point.x, width: area.size.width) })
                }
            }
            if !samples.isEmpty && !type.isAccessibilitySize {
                VStack(alignment: .trailing, spacing: 0) {
                    Text(units.value(upper, .strain)).fixedSize().frame(height: 0)
                    Spacer()
                    Text(units.value((lower + upper) / 2, .strain)).fixedSize()
                    Spacer()
                    Text(units.value(lower, .strain)).fixedSize().frame(height: 0)
                }.font(.caption2.monospacedDigit()).foregroundStyle(Ink.muted).frame(height: 165)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Training load chart")
        .accessibilityAdjustableAction { direction in
            move(to: index + (direction == .increment ? 1 : -1))
        }
        .accessibilityValue(Text(verbatim: accessible))
        .accessibilityAction(named: "Show end of range") { cursor = nil }
        .accessibilityIdentifier("trends.trainingLoad.chart")
        .sensoryFeedback(.selection, trigger: cursor != nil) { _, began in began }
    }

    private var accessible: String {
        func score(_ value: Double?) -> String { value == nil ? "unavailable" : units.value(value, .strain) }
        if day.strain == nil { return "\(series.stamp(day.date, full: true)), no strain recorded" }
        if !hasLoads { return "\(series.stamp(day.date, full: true)), strain \(score(day.strain))" }
        return "\(series.stamp(day.date, full: true)), 7-day load \(score(day.load?.acute)), 42-day load \(score(day.load?.chronic)), strain \(score(day.strain))"
    }

    private func select(_ x: CGFloat, width: CGFloat) {
        guard width > 0 else { return }
        move(to: Int(x / width * CGFloat(days.count)))
    }

    private func move(to offset: Int) {
        let next = max(0, min(days.count - 1, offset))
        if next != index { cursor = next == days.count - 1 ? nil : next }
    }

    private func lines(_ domain: ClosedRange<Double>) -> some View {
        Chart {
            ForEach([domain.lowerBound, (domain.lowerBound + domain.upperBound) / 2, domain.upperBound], id: \.self) { y in
                RuleMark(y: .value("Load", y)).foregroundStyle(.white.opacity(0.15))
            }
            if cursor != nil && day.load != nil {
                RuleMark(x: .value("Day", Double(index))).foregroundStyle(Ink.muted)
            }
            ForEach(days.indices, id: \.self) { offset in
                if let load = days[offset].load {
                    let run = days.prefix(offset).lastIndex(where: { $0.load == nil }) ?? -1
                    let x = Double(offset)
                    LineMark(x: .value("Day", x), y: .value("42-day load", load.chronic), series: .value("Series", "base-\(run)"))
                        .interpolationMethod(.monotone).foregroundStyle(.white)
                        .lineStyle(.init(lineWidth: 1.5, dash: [5, 4]))
                    LineMark(x: .value("Day", x), y: .value("7-day load", load.acute), series: .value("Series", "recent-\(run)"))
                        .interpolationMethod(.monotone).foregroundStyle(Ink.blue)
                        .lineStyle(.init(lineWidth: 2.3, lineCap: .round))
                    if offset == index || isIsolated(offset) {
                        PointMark(x: .value("Day", x), y: .value("42-day load", load.chronic))
                            .symbolSize(36).foregroundStyle(.white)
                        PointMark(x: .value("Day", x), y: .value("7-day load", load.acute))
                            .symbolSize(48).foregroundStyle(Ink.blue)
                    }
                }
            }
        }
        .chartXScale(domain: -0.5...(Double(days.count) - 0.5), range: .plotDimension(padding: 0))
        .chartYScale(domain: domain, range: .plotDimension(padding: 0))
        .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
        .frame(height: 165)
    }

    private func isIsolated(_ index: Int) -> Bool {
        (index == 0 || days[index - 1].load == nil) &&
        (index == days.count - 1 || days[index + 1].load == nil)
    }
}

private struct NextDayLoad: View {
    let series: TrainingLoadSeries
    let units: DisplayUnits
    @State private var scenario: Double?

    var body: some View {
        if let value = scenario ?? series.current.strain,
           let next = series.projection(strain: value),
           let date = series.calendar.date(byAdding: .day, value: 1, to: series.current.date) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Next-day scenario").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
                Reading("Strain on \(series.stamp(date))", units.value(value, .strain, units: true))
                Slider(value: Binding(get: { value }, set: { scenario = $0 }),
                       in: 0...21, step: units.strain100 ? 0.21 : 0.1) {
                    Text("Strain on \(series.stamp(date, full: true))")
                } minimumValueLabel: {
                    Text("0")
                } maximumValueLabel: {
                    Text(units.strain100 ? "100" : "21")
                }
                .font(.caption).foregroundStyle(Ink.muted).tint(Ink.blue).frame(minHeight: 44)
                .accessibilityValue(Text(verbatim: units.value(value, .strain, units: true)))
                .accessibilityIdentifier("trends.trainingLoad.slider")
                Reading("Projected 7-day load", units.value(next.acute, .strain), Ink.blue)
                Reading("Projected 42-day load", units.value(next.chronic, .strain))
                Text("This projection starts from your load on \(series.stamp(series.current.date, full: true)). Adjusting strain leaves saved scores unchanged.").note()
            }
            .panel()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("trends.trainingLoad.tomorrow")
        }
    }
}
#endif
