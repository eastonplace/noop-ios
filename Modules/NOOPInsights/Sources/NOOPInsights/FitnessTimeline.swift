#if os(iOS)
import SwiftUI
import NOOPLogic

enum FitnessField: String {
    case age, oxygen
    var title: String { self == .age ? "Fitness age" : "VO₂ max" }
    var unit: String { self == .age ? "years" : "mL/kg/min" }
    var color: Color { self == .age ? .white : Ink.blue }
}

/// Two scales, one time coordinate. Scrub either plot to inspect both readings.
struct FitnessTimeline: View {
    let history: FitnessHistory
    let metric: FitnessField
    let values: [Double?]
    let index: Int
    @Binding var cursor: Int?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let points = values.compactMap { $0 }
        let lower = floor(points.min() ?? 0)
        let upper = max(lower + 1, ceil(points.max() ?? 1))
        let stamp = history.days[index].date.formatted(.dateTime.month(.abbreviated).day().year())
        let label = values[index].map { number($0) + " " + metric.unit } ?? "No estimate"
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 5) {
                GeometryReader { area in
                    Canvas { context, size in
                        let width = max(1, size.width - 10), height = max(1, size.height - 12)
                        func x(_ i: Int) -> CGFloat { 5 + width * Double(i) / Double(max(1, values.count - 1)) }
                        func y(_ v: Double) -> CGFloat { 6 + height * (upper - v) / (upper - lower) }
                        if metric == .oxygen, let band = history.oxygenBand {
                            let rect = CGRect(x: 0, y: y(band.upper), width: size.width,
                                              height: max(1, y(band.lower) - y(band.upper)))
                            context.fill(Path(rect), with: .color(metric.color.opacity(0.13)))
                        }
                        for tick in [upper, (lower + upper) / 2, lower] {
                            var grid = Path()
                            grid.move(to: CGPoint(x: 0, y: y(tick)))
                            grid.addLine(to: CGPoint(x: size.width, y: y(tick)))
                            context.stroke(grid, with: .color(.white.opacity(0.16)),
                                           style: .init(lineWidth: 0.65, dash: [2, 4]))
                        }
                        var line = Path()
                        for (i, value) in values.enumerated() {
                            guard let value else { continue }
                            let point = CGPoint(x: x(i), y: y(value))
                            if i > 0, values[i - 1] != nil {
                                line.addLine(to: point)
                            } else {
                                line.move(to: point)
                                if i + 1 == values.count || values[i + 1] == nil {
                                    context.fill(Path(ellipseIn: CGRect(x: point.x - 2, y: point.y - 2, width: 4, height: 4)),
                                                 with: .color(metric.color))
                                }
                            }
                        }
                        context.stroke(line, with: .color(metric.color),
                                       style: .init(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                        if cursor != nil {
                            context.fill(Path(CGRect(x: x(index) - 0.5, y: 0, width: 1, height: size.height)),
                                         with: .color(.white.opacity(0.65)))
                        }
                        if let value = values[index] {
                            let mark = Path(ellipseIn: CGRect(x: x(index) - 4.2, y: y(value) - 4.2, width: 8.4, height: 8.4))
                            context.fill(mark, with: .color(metric.color))
                            context.stroke(mark, with: .color(.black), lineWidth: 1.5)
                        }
                    }
                    .overlay {
                        ChartTouches(tap: { point in
                            let next = sample(x: point.x, width: area.size.width)
                            cursor = cursor == next ? nil : next
                        }, scrub: { _, point in
                            let next = sample(x: point.x, width: area.size.width)
                            if cursor != next { cursor = next }
                        })
                    }
                }.frame(height: 94)
                if let first = history.days.first, let last = history.days.last, !type.isAccessibilitySize {
                    HStack {
                        Text(first.date, format: .dateTime.month(.abbreviated).day())
                        Spacer()
                        Text(history.days[values.count / 2].date, format: .dateTime.month(.abbreviated).day())
                        Spacer()
                        Text(last.date, format: .dateTime.month(.abbreviated).day())
                    }
                }
            }
            if !type.isAccessibilitySize {
                VStack(alignment: .trailing) {
                    Text(number(upper, 0)).frame(height: 12)
                    Spacer()
                    Text(number(lower, 0)).frame(height: 12)
                }.frame(height: 94).fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.title), 90 days")
        .accessibilityAdjustableAction { change in
            let next = max(0, min(index + (change == .increment ? 1 : -1), values.count - 1))
            cursor = next
        }
        .accessibilityValue(Text(verbatim: "\(stamp), \(label)"))
        .accessibilityAction(named: "Show latest") { cursor = nil }
        .accessibilityIdentifier("fitness.\(metric.rawValue).chart")
        .sensoryFeedback(.selection, trigger: cursor != nil) { _, began in began }
    }

    private func sample(x: CGFloat, width: CGFloat) -> Int {
        let fraction = max(0, min(1, (x - 5) / max(1, width - 10)))
        return Int((fraction * Double(values.count - 1)).rounded())
    }
}

/// Both marks share a real year scale. The narrower range follows the two
/// readings and never implies a population percentile or a fitness target.
struct FitnessRuler: View {
    let estimate: Double
    let profile: Int
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let age = Double(profile)
        let first = min(65, max(20, Int(floor((min(age, estimate) - 2) / 5)) * 5))
        let last = min(80, max(first + 15, Int(ceil((max(age, estimate) + 2) / 5)) * 5))
        let ticks = (last - first) / 5 + 1
        let difference = abs(estimate - age)
        let phrase = difference < 0.05 ? "Matches profile age"
            : "\(number(difference)) \(abs(difference - 1) < 0.05 ? "year" : "years") \(estimate < age ? "lower" : "higher")"
        let row = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 8))
        VStack(spacing: 12) {
            row {
                Text(phrase).font(.subheadline.weight(.medium))
                if type < .xxLarge { Spacer() }
                HStack(spacing: 6) {
                    Circle().strokeBorder(Ink.muted, lineWidth: 1.3).frame(width: 8, height: 8)
                    Text("Profile age \(profile)").font(.footnote).foregroundStyle(Ink.muted)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Canvas { context, size in
                func x(_ years: Double) -> Double { 12 + (years - Double(first)) / Double(last - first) * (size.width - 24) }
                let mid = 12.0, position = x(estimate), reference = x(age)
                let stride = max(1, Int(ceil(Double(ticks) * (type.isAccessibilitySize ? 65 : 36) / max(1, size.width))))
                for year in first...last {
                    let major = year.isMultiple(of: 5)
                    let height: CGFloat = major ? 18 : 9
                    let at = x(Double(year))
                    let tick = CGRect(x: at - 0.5, y: mid - height / 2, width: 1, height: height)
                    context.fill(Path(tick), with: .color(.white.opacity(major ? 0.45 : 0.23)))
                    if major && (year - first).isMultiple(of: 5 * stride) {
                        context.draw(Text("\(year)").font(.system(size: type.isAccessibilitySize ? 16 : 12)).foregroundColor(Ink.muted), at: CGPoint(x: at, y: 33))
                    }
                }
                let bar = CGRect(x: min(position, reference), y: mid - 1.5, width: abs(reference - position), height: 3)
                context.fill(Path(roundedRect: bar, cornerRadius: 1.5), with: .color(.white))
                let outer = Path(ellipseIn: CGRect(x: reference - 4, y: mid - 4, width: 8, height: 8))
                context.fill(outer, with: .color(.black))
                context.stroke(outer, with: .color(Ink.muted), lineWidth: 1.5)
                context.fill(Path(ellipseIn: CGRect(x: position - 4.5, y: mid - 4.5, width: 9, height: 9)), with: .color(.white))
            }.frame(height: 42).accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine).accessibilityIdentifier("fitness.age.compare")
    }
}
#endif
