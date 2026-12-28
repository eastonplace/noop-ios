#if os(iOS)
import SwiftUI
import Charts
import NOOPLogic

enum Ink {
    static let background = Color.black
    static let blue = Color(red: 0, green: 158/255, blue: 254/255)
    static let sleep = Color(red: 134/255, green: 171/255, blue: 200/255)
    static let coral = Color(red: 1, green: 35/255, blue: 66/255)
    static let muted = Color(red: 177/255, green: 181/255, blue: 187/255)

    static func tint(_ field: Measure) -> Color {
        switch field {
        case .strain, .trainingLoad: blue
        case .sleep, .sleepMinutes, .sleepNeed, .efficiency, .respiratoryRate, .oxygen: sleep
        case .heartRate, .restingHR: coral
        default: .white
        }
    }
}

func number(_ value: Double?, _ digits: Int = 1, signed: Bool = false) -> String {
    guard let value, value.isFinite else { return "—" }
    return (signed && value > 0 ? "+" : "") + value.formatted(.number.precision(.fractionLength(digits)))
}

/// A navigation link can pass a horizontal layout direction into an overlay.
/// Keep the rule horizontal even when the parent changes stack orientation.
struct InsightRule: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        Rectangle().fill(.white.opacity(0.145)).frame(height: 1 / max(1, scale)).accessibilityHidden(true)
    }
}

extension View {
    func panel() -> some View {
        frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) { InsightRule() }
    }

    func note() -> some View {
        font(.subheadline).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
    }

    func figure(_ size: Font.TextStyle = .title2) -> some View {
        font(.system(size)).monospacedDigit()
    }
}

struct DetailPage<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content() }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
        }
        .background(Ink.background.ignoresSafeArea())
        .toolbarBackground(Ink.background, for: .navigationBar)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .tint(Color.white)
        .preferredColorScheme(.dark)
    }
}

struct DetailLabel: View {
    let title, value: String

    init(_ title: String, _ value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.body.weight(.medium)).foregroundStyle(.white)
                Text(value).font(.subheadline).foregroundStyle(Ink.muted)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Ink.muted).accessibilityHidden(true)
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

struct Reading: View {
    let label, value: String
    let color: Color
    init(_ label: String, _ value: String, _ color: Color = .white) {
        self.label = label
        self.value = value
        self.color = color
    }
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack {
                Text(label).foregroundStyle(Ink.muted)
                Spacer(minLength: 10)
                Text(value).figure(.body).foregroundStyle(color).fixedSize()
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(label).foregroundStyle(Ink.muted).font(.subheadline)
                Text(value).figure(.body).foregroundStyle(color)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A common selector for history length and body measurements. Larger
/// labels keep their full tap target and can scroll horizontally if needed.
struct HistoryChoices<Value: Hashable>: View {
    let values: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    var body: some View {
        ViewThatFits(in: .horizontal) {
            options
            ScrollView(.horizontal) { options }.scrollIndicators(.hidden)
        }
        .overlay(alignment: .bottom) { InsightRule() }
    }

    private var options: some View {
        HStack(spacing: 12) {
            ForEach(values, id: \.self) { value in
                let active = value == selection
                Button { selection = value } label: {
                    Text(label(value))
                        .font(.subheadline.weight(active ? .medium : .regular))
                        .foregroundStyle(active ? Color.white : Ink.muted)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if active { Rectangle().fill(.white).frame(height: 2) }
                        }
                        .frame(minWidth: 44, maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
    }
}

/// Gaps separate chart series. Scrubbing an unmeasured date never snaps to a made-up observation.
struct TrendPanel: View {
    let title: String
    let unit: String
    let color: Color
    let domain: ClosedRange<Date>
    let points: [PlotPoint]
    let band: ClosedRange<Double>?
    let render: (Double) -> String
    @Environment(\.dynamicTypeSize) private var type
    @State private var cursor: Date?

    init(_ title: String, unit: String, color: Color, days: [InsightDay], band: ClosedRange<Double>? = nil,
         render: @escaping (Double) -> String = { number($0) }, value: (InsightDay) -> Double?) {
        self.title = title
        self.unit = unit
        self.color = color
        self.band = band
        self.render = render
        self.points = PlotPoint.build(days, field: value)
        let start = days.first?.date ?? .now, end = days.last?.date ?? start
        self.domain = start...max(end, start.addingTimeInterval(1))
    }

    init(_ field: Measure, units: DisplayUnits, days: [InsightDay], range: PersonalBand? = nil) {
        let band = range.map { units.converted($0.lower, field)...units.converted($0.upper, field) }
        self.init(field.label, unit: units.unit(field), color: Ink.tint(field), days: days, band: band,
                  render: { n in field.isDuration ? Language.duration(minutes: n) : number(n, units.precision(for: field)) }) { day in
            day.value(field).map { units.converted($0, field) }
        }
    }

    private var chosen: PlotPoint? {
        guard let cursor else { return points.last }
        return points.first { Calendar.current.isDate($0.day, inSameDayAs: cursor) }
    }

    private var vertical: ClosedRange<Double> {
        var values = points.map(\.value)
        if let band { values += [band.lowerBound,band.upperBound] }
        let low = values.min() ?? 0, high = values.max() ?? 1, padding = max(0.5, (high - low) * 0.12)
        return (low - padding)...(high + padding)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
            let date = cursor ?? chosen?.day
            if let date {
                Reading(date.formatted(date: .abbreviated, time: .omitted),
                        chosen.map { render($0.value) + (unit.isEmpty || unit == "%" || unit.hasPrefix("/") ? unit : " " + unit) } ?? "No reading", color)
            }
            if !points.isEmpty {
                let selectedDay = chosen?.day
                Chart {
                    if let band {
                        RectangleMark(xStart: .value("First", domain.lowerBound), xEnd: .value("Last", domain.upperBound),
                                      yStart: .value("Low", band.lowerBound), yEnd: .value("High", band.upperBound))
                            .foregroundStyle(color.opacity(0.12))
                    }
                    ForEach(points) { point in
                        LineMark(x: .value("Day", point.day), y: .value(title, point.value), series: .value("Run", point.segment))
                            .lineStyle(.init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                            .foregroundStyle(color)
                        PointMark(x: .value("Day", point.day), y: .value(title, point.value))
                            .symbolSize(point.day == selectedDay ? 52 : points.count > 31 ? 5 : 12)
                            .foregroundStyle(color)
                    }
                    if let cursor {
                        RuleMark(x: .value("Selected", cursor)).foregroundStyle(Ink.muted.opacity(0.65))
                            .lineStyle(.init(lineWidth: 1))
                    }
                }
                .chartXScale(domain: domain)
                .chartYScale(domain: vertical)
                .chartXSelection(value: $cursor)
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: type >= .xxLarge ? 2 : 4)) {
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day()).foregroundStyle(Ink.muted)
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { tick in
                        AxisGridLine(stroke: .init(lineWidth: 0.6)).foregroundStyle(.white.opacity(0.18))
                        if let value = tick.as(Double.self) {
                            AxisValueLabel { Text(render(value)).foregroundStyle(Ink.muted) }
                        }
                    }
                }
                .frame(height: type.isAccessibilitySize ? 208 : 160)
                .onChange(of: title) { cursor = nil }
                .onChange(of: domain) { cursor = nil }
                Text("\(points.count) measured days · Drag to inspect").font(.caption).foregroundStyle(Ink.muted)
            } else {
                Text("No observations in this period.").note()
            }
        }
        .panel()
    }
}
#endif
