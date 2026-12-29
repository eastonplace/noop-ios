import SwiftUI
import NOOPLogic
import NOOPPipeline

/// Use the cached day scores, never partial activity totals. The display
/// thresholds limit noise and don't affect scoring or any notifications.
struct TodayHighlight: Equatable {
    let metric: Measure
    let values: [Double?]
    let average: Double
    let current: Double
    let count: Int
    var difference: Double { current - average }

    static func pick(from series: [Measure: SignalSeries], day: Date, clock: DayClock, reset: Date?) -> Self? {
        let today = clock.start(of: day)
        let first = clock.shifted(today, by: -7)
        let lower = max(first, reset.map(clock.start(of:)) ?? first)
        for metric in [Measure.recovery, .sleepMinutes] {
            guard let points = series[metric]?.points else { continue }
            var byDate = [Date: Double]()
            for point in points where point.at >= lower && point.at <= today {
                byDate[clock.start(of: point.at)] = point.value
            }
            guard let current = byDate[today] else { continue }
            let week = (-7...0).map { byDate[clock.shifted(today, by: $0)] }
            let prior = week.dropLast().compactMap { $0 }
            guard prior.count >= 4 else { continue }
            let average = (prior.reduce(0, +) / Double(prior.count)).rounded()
            let change = current.rounded() - average
            guard abs(change) >= (metric == .recovery ? 8 : 30) else { continue }
            return TodayHighlight(metric: metric, values: week, average: average, current: current.rounded(), count: prior.count)
        }
        return nil
    }

    var headline: String {
        let amount = metric == .recovery ? "\(abs(difference).formatted(.number.precision(.fractionLength(0)))) points" : Language.duration(minutes: abs(difference))
        let name = metric == .recovery ? "Recovery" : "Sleep"
        return "\(name) \(amount) \(difference > 0 ? "above" : "below") average"
    }
}

struct TodayHighlightRow: View {
    let highlight: TodayHighlight
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        Button {
            hub.open(.trends(highlight.metric))
        } label: {
            HStack(spacing: 12) {
                if !size.isAccessibilitySize { trace.frame(width: 58, height: 36).accessibilityHidden(true) }
                VStack(alignment: .leading, spacing: 5) {
                    Text(highlight.headline).font(.subheadline.weight(.medium))
                    let reading = hub.units.value(highlight.current, highlight.metric, units: true)
                    let mean = hub.units.value(highlight.average, highlight.metric, units: true)
                    let period = highlight.count == 7 ? "the prior 7 days" : "\(highlight.count) of the prior 7 days"
                    Text("\(reading) vs \(mean) over \(period)")
                        .font(.footnote).foregroundStyle(Palette.soft)
                }
                Spacer(minLength: 0)
                Chev()
            }.padding(.vertical, 14).contentShape(.rect).sectionRule(0)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Explore \(highlight.metric.label) in Trends")
        .accessibilityIdentifier("today.highlight")
    }

    private var trace: some View {
        let ceiling = highlight.metric == .recovery ? 100 : max(1, highlight.values.compactMap { $0 }.max() ?? 1)
        let accent = highlight.metric == .recovery ? Palette.recovery(highlight.current) : Palette.ink
        return GeometryReader { box in
            HStack(alignment: .bottom, spacing: 3) {
                ForEach(highlight.values.indices, id: \.self) { index in
                    let value = highlight.values[index]
                    let height = min(1, max(0, (value ?? 0) / ceiling))
                    Capsule().fill(index == 7 ? accent : Palette.soft.opacity(0.6))
                        .frame(height: value == nil ? 0 : max(2, box.size.height * height))
                }
            }.frame(height: box.size.height, alignment: .bottom)
        }
    }
}

struct MetricRange: View {
    let metric: Measure
    let values: SignalSeries
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                     : AnyLayout(HStackLayout(spacing: 4))
        layout {
            number("Low", values.low)
            number("Avg", values.mean)
            number("High", values.high)
        }
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(metric.label), \(values.points.count) days recorded in the last 14. Low \(formatted(values.low)), average \(formatted(values.mean)), high \(formatted(values.high))")
        .accessibilityIdentifier("today.range." + metric.rawValue)
    }

    private func formatted(_ value: Double?) -> String {
        hub.units.value(value, metric, units: true)
    }

    private func number(_ label: String, _ value: Double?) -> some View {
        HStack(spacing: 5) {
            Text(label).foregroundStyle(Palette.faint)
            Text(hub.units.value(value, metric)).monospacedDigit().foregroundStyle(Palette.soft)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
