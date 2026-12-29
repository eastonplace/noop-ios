import NOOPLogic
import NOOPPipeline
import SwiftUI

struct TrendReviewPanel: View {
    let query: TrendsGraph.Query
    let points: SignalSeries
    @Environment(Hub.self) private var hub
    @State private var loaded: Request?
    @State private var result: TrendReview?
    @State private var failed: Request?

    private struct Request: Equatable {
        let query: TrendsGraph.Query
        let reset: Date?
    }

    var body: some View {
        let request = Request(query: query, reset: hub.preferences.value.baselineReset)
        VStack(alignment: .leading, spacing: 16) {
            if failed == request {
                Button("Retry comparison") { failed = nil }.frame(minHeight: 44)
            } else if let result, loaded?.reset == request.reset,
                      loaded?.query.canDisplay(whileRefreshing: query) == true {
                ChangeSummary(review: result, count: query.count, primary: query.key)
                if !result.patterns.isEmpty {
                    RelatedPatterns(metric: query.key, patterns: result.patterns)
                }
            }
        }
        .background {
            if failed != request && loaded != request {
                VisibleTask(tab: .trends, id: request) {
                    guard let session = hub.source, session.token == query.token,
                          ObjectIdentifier(session.store) == query.store, !hub.changingSource else { return }
                    do {
                        let review = try await TrendReview.load(query, primary: points, page: hub.dashboard.page,
                                                                session: session, reset: request.reset)
                        guard !Task.isCancelled, !hub.changingSource, hub.source?.token == query.token,
                              hub.source?.store === session.store, hub.dashboard.revision == query.revision,
                              hub.dashboard.day == query.day, hub.preferences.value.baselineReset == request.reset else { return }
                        result = review
                        loaded = request
                    } catch {
                        if !Task.isCancelled { failed = request }
                    }
                }
            }
        }
    }
}

private struct ChangeSummary: View {
    let review: TrendReview
    let count: Int
    let primary: Measure
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded: Measure?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            FlexibleRow {
                Text("What changed").font(.title3.weight(.medium))
                    .accessibilityAddTraits(.isHeader)
                if !type.isAccessibilitySize { Spacer(minLength: 0) }
                Text("vs prior \(count) days").captionLabel()
            }.padding(.bottom, 9)
            if !review.changes.contains(where: { $0.id == primary }) {
                let period = review.previousCount < review.minimum ? "previous" : "selected"
                Text("A \(primary.label.lowercased()) comparison needs \(review.minimum) readings in the \(period) period.")
                    .font(.footnote).foregroundStyle(Palette.soft).padding(.vertical, 6)
            }
            ForEach(review.changes) { change in
                changeRow(change)
            }
        }.sectionRule()
    }

    @ViewBuilder private func changeRow(_ change: TrendReview.Change) -> some View {
        let field = change.id
        let open = expanded == field
        let tint = open ? field.color(for: change.now.mean) : Palette.ink
        if field != review.changes.first?.id { Hairline() }
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                expanded = open ? nil : field
            }
        } label: {
            summary(change, tint: tint, open: open)
        }.buttonStyle(.plain)
        .accessibilityLabel(field == .sleep ? "Sleep score" : field.label)
        .accessibilityValue(comparison(change) + ", " + delta(change) + (open ? ", expanded" : ", collapsed"))
        .accessibilityHint("Show dates and reading counts")
        .accessibilityIdentifier("trends.change." + field.rawValue)
        if open {
            VStack(alignment: .leading, spacing: 8) {
                period(review.previous, data: change.before, field: field, color: Palette.soft)
                period(review.current, data: change.now, field: field, color: tint)
            }.padding(.vertical, 10).accessibilityElement(children: .combine)
                .accessibilityIdentifier("trends.change.detail")
        }
    }

    private func summary(_ change: TrendReview.Change, tint: Color, open: Bool) -> some View {
        let field = change.id
        let title: String = field == .sleep ? "Sleep score" : field.label
        return HStack(spacing: 10) {
            if !type.isAccessibilitySize {
                MeasureMark(metric: field).foregroundStyle(open ? tint : Palette.soft).frame(width: 21)
            }
            FlexibleRow(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.subheadline.weight(.medium))
                    Text(comparison(change)).captionLabel().monospacedDigit()
                }.frame(maxWidth: .infinity, alignment: .leading)
                if type <= .large {
                    Sparkline(series: change.now, color: open ? tint : Palette.soft, height: 25, span: review.current)
                        .frame(width: 66).accessibilityHidden(true)
                }
                Text(delta(change)).font(.subheadline.weight(.medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(minWidth: type.isAccessibilitySize ? 0 : 68, alignment: .trailing)
            }
            Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(Palette.soft)
                .rotationEffect(.degrees(open ? 180 : 0))
        }.frame(minHeight: 62).contentShape(Rectangle())
    }

    private func comparison(_ change: TrendReview.Change) -> String {
        let a = mean(change.before.mean, change.id)
        let b = mean(change.now.mean, change.id)
        return a + " → " + b
    }

    private func mean(_ value: Double?, _ field: Measure) -> String {
        TrendAmount(field: field, units: hub.units).mean(value)
    }

    private func delta(_ change: TrendReview.Change) -> String {
        TrendAmount(field: change.id, units: hub.units).change(from: change.before.mean, to: change.now.mean)
    }

    private func period(_ range: ClosedRange<Date>, data: SignalSeries, field: Measure, color: Color) -> some View {
        let format = Date.FormatStyle().month(.abbreviated).day().year(.defaultDigits)
        return FlexibleRow(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(range.lowerBound, format: format) – \(range.upperBound, format: format)")
                    .font(.footnote.weight(.medium))
                Text("\(data.points.count) of \(count) days").captionLabel()
            }.frame(maxWidth: .infinity, alignment: .leading)
            Text(mean(data.mean, field) + " avg").font(.subheadline.monospacedDigit()).foregroundStyle(color)
        }.padding(.leading, type.isAccessibilitySize ? 0 : 31)
    }
}

private struct RelatedPatterns: View {
    let metric: Measure
    let patterns: [TrendReview.Pattern]
    @Environment(Hub.self) private var hub
    @State private var selected: Measure?
    @Environment(\.dynamicTypeSize) private var type

    private func title(_ value: Measure) -> String {
        value == .strain ? "Prior strain" : value == .sleepMinutes ? "Time asleep" : value.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Related patterns").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            if let active = patterns.first(where: { $0.id == selected }) ?? patterns.first {
                let group = active.split
                if patterns.count > 1 {
                    TrendRangeTabs(values: patterns.map(\.id), selection: active.id, label: title, spoken: title,
                                   select: { selected = $0 })
                }
                let median = hub.units.value(group.median, active.id, units: true)
                let outcome = metric == .sleep ? "sleep score" : metric.label.lowercased()
                let detail = active.priorDay ? "Next-day \(outcome) by strain" : "Average \(outcome) by \(title(active.id).lowercased())"
                VStack(alignment: .leading, spacing: 12) {
                    Text(detail).font(.subheadline.weight(.medium))
                    bar("Below median", value: group.belowMean, count: group.belowCount, highlight: false, group: group)
                    bar("Median or higher", value: group.upperMean, count: group.upperCount, highlight: true, group: group)
                    Text("Median \(median) · \(group.upperCount + group.belowCount) paired days")
                        .captionLabel().monospacedDigit()
                }.accessibilityElement(children: .combine).accessibilityIdentifier("trends.pattern." + active.id.rawValue)
            }
        }.sectionRule()
    }

    private func bar(_ title: String, value: Double, count: Int, highlight: Bool, group: PairedTrend.Split) -> some View {
        let maximum = metric.unit == "%" ? 100 : max(abs(group.belowMean), abs(group.upperMean), 0.01)
        let fraction = min(1, abs(value) / maximum)
        let color = highlight ? Palette.ink : NOOPInk.comparison
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                if type.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title).font(.footnote)
                        Text("\(count) days").captionLabel()
                    }
                } else {
                    Text(title).font(.footnote)
                    Text("· \(count) days").captionLabel()
                }
                Spacer(minLength: 0)
                Text(TrendAmount(field: metric, units: hub.units).mean(value)).font(.subheadline.monospacedDigit().weight(.medium))
            }
            if metric != .temperature {
                GeometryReader { proxy in
                    Capsule().fill(Palette.raised)
                        .overlay(alignment: .leading) {
                            Capsule().fill(color).frame(width: proxy.size.width * fraction)
                        }
                }.frame(height: 6).accessibilityHidden(true)
            }
        }.accessibilityElement(children: .combine)
    }
}
