import SwiftUI
import NOOPLogic

struct PlotBounds: Equatable, Sendable {
    let first: Date
    let last: Date
    let lower: Double
    let upper: Double

    init(_ data: SignalSeries, span: ClosedRange<Date>? = nil, range: ClosedRange<Double>? = nil) {
        first = span?.lowerBound ?? data.points.first?.at ?? Date.distantPast
        let lastPoint = span?.upperBound ?? data.last?.at ?? first
        last = max(first.addingTimeInterval(1), lastPoint)
        let low = data.low ?? 0, high = data.high ?? 1
        let margin = max(0.6, (high - low) * 0.12)
        lower = range?.lowerBound ?? low - margin
        upper = range?.upperBound ?? high + margin
    }

    func date(_ fraction: CGFloat) -> Date {
        first.addingTimeInterval(Double(min(1, max(0, fraction))) * last.timeIntervalSince(first))
    }
    func y(_ value: Double, height: CGFloat) -> CGFloat {
        let fraction = (value - lower) / max(0.001, upper - lower)
        return (1 - max(0, min(1, fraction))) * height
    }
    func location(_ p: SignalPoint, _ size: CGSize) -> CGPoint {
        let x = max(0, min(1, p.at.timeIntervalSince(first) / last.timeIntervalSince(first)))
        return CGPoint(x: x * size.width, y: y(p.value, height: size.height))
    }
}

private struct Trace: View, Equatable {
    let data: SignalSeries
    let bounds: PlotBounds
    let tint: Color
    let gap: Double
    let tiny: Bool
    let bars: Bool
    let dashed: Bool
    var guides: [Double] = []
    var average: Double?
    var inset: CGFloat = 3

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, canvas in
            // Canvas clips drawing at its edges. Keep complete end caps and
            // point markers inside its backing surface, including tiny bars.
            let yInset: CGFloat = tiny ? 2.5 : 0
            context.translateBy(x: inset, y: yInset)
            let width = max(1, canvas.width - inset * 2)
            let size = CGSize(width: width, height: max(1, canvas.height - yInset * 2))
            let columns = Int(min(2048, width * (tiny ? 1 : 1.5)))
            let style = StrokeStyle(lineWidth: tiny ? 1.45 : dashed ? 1.5 : 1.85, lineCap: .round, lineJoin: .round,
                                    dash: dashed ? [4, 4] : [])
            if !tiny && !dashed {
                func rule(at value: Double, highlighted: Bool) {
                    let y = bounds.y(value, height: size.height)
                    var rule = Path()
                    rule.move(to: CGPoint(x: 0, y: y))
                    rule.addLine(to: CGPoint(x: size.width, y: y))
                    context.stroke(rule, with: .color(highlighted ? .white.opacity(0.35) : Palette.divider),
                                   style: StrokeStyle(lineWidth: 0.65, dash: highlighted ? [3, 4] : []))
                }
                for value in guides {
                    if let average, abs(bounds.y(value, height: size.height) - bounds.y(average, height: size.height)) < 5 {
                        continue
                    }
                    rule(at: value, highlighted: false)
                }
                if let average { rule(at: average, highlighted: true) }
            }
            guard !data.isEmpty else { return }
            // An omitted day leaves exactly as much space as a measured day.
            let slots = max(Double(data.points.count), 1 + bounds.last.timeIntervalSince(bounds.first) / 86_400)
            let bar = max(0.7, min(tiny ? 6 : 20, width / slots * 0.62))
            let zero = bounds.y(0, height: size.height)
            for segment in data.segments(columns: columns, gap: gap) {
                guard let first = segment.first else { continue }
                if bars {
                    var path = Path()
                    for point in segment {
                        let at = bounds.location(point, size)
                        let rect = CGRect(x: at.x - bar / 2, y: min(zero, at.y, size.height - 1),
                                          width: bar, height: max(1, abs(zero - at.y)))
                        let radius = min(2, bar * 0.32)
                        path.addRoundedRect(in: rect, cornerSize: CGSize(width: radius, height: radius))
                    }
                    context.fill(path, with: .color(tint))
                } else if segment.count == 1 {
                    let at = bounds.location(first, size)
                    let radius: CGFloat = tiny ? 1.75 : 2.8
                    context.fill(Path(ellipseIn: CGRect(x: at.x-radius, y: at.y-radius, width: 2*radius, height: 2*radius)),
                                 with: .color(tint))
                } else {
                    let opening = bounds.location(first, size)
                    var path = Path()
                    path.move(to: opening)
                    for p in segment.dropFirst() { path.addLine(to: bounds.location(p, size)) }
                    context.stroke(path, with: .color(tint), style: style)
                    if data.points.count <= 14 && !tiny {
                        for p in segment {
                            let at = bounds.location(p, size)
                            context.fill(Path(ellipseIn: CGRect(x: at.x-2.9, y: at.y-2.9, width: 5.8, height: 5.8)),
                                         with: .color(tint))
                        }
                    }
                }
            }
            if tiny, !bars, let last = data.last {
                let at = bounds.location(last, size)
                context.fill(Path(ellipseIn: CGRect(x: at.x - 2.2, y: at.y - 2.2, width: 4.4, height: 4.4)), with: .color(tint))
            }
        }.accessibilityHidden(true)
    }
}

struct Sparkline: View {
    let series: SignalSeries
    let color: Color
    var bars = false
    var height: CGFloat = 30
    var span: ClosedRange<Date>? = nil
    var body: some View {
        let bounds = PlotBounds(series, span: span, range: bars ? 0...3 : nil)
        Trace(data: series, bounds: bounds, tint: color, gap: 36*3600,
              tiny: true, bars: bars, dashed: false)
            .equatable().frame(height: height)
    }
}

extension SignalSeries {
    func reading(on date: Date, calendar: Calendar) -> SignalPoint? {
        guard let point = nearest(to: date), calendar.isDate(point.at, inSameDayAs: date) else { return nil }
        return point
    }

    /// A rolling window or corrected reading can invalidate an inspection without changing tabs.
    func retained(_ point: SignalPoint?) -> SignalPoint? {
        guard let point, nearest(to: point.at) == point else { return nil }
        return point
    }
}

/// Paths draw once for a trace revision. Selection moves an overlay and uses logarithmic time lookup.
struct SignalPlot: View {
    @Environment(\.locale) private var locale
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    let metric: Measure
    let data: SignalSeries
    var span: ClosedRange<Date>?
    var range: ClosedRange<Double>?
    var compare: (Measure, SignalSeries)?
    var height: CGFloat = 145
    var bars = false
    var hourly = false
    var hourlyStamp: ((Date, Bool) -> String)?
    var maxGap: TimeInterval?
    var tickCount = 4
    @Binding var selection: SignalPoint?
    @State private var clear: Task<Void, Never>?

    static func comparisonTint(_ metric: Measure, over primary: Color) -> Color {
        if metric.tint != primary { return metric.tint }
        return primary == Palette.ink ? Palette.sleep : Palette.ink
    }

    // Choose a short scale in display units, then draw against canonical
    // values. Never label a second comparison trace with the first scale.
    private func guides(_ bounds: PlotBounds) -> [Double] {
        guard let low = data.low, let high = data.high else { return [] }
        if hourly || compare?.1.isEmpty == false { return low == high ? [low] : [low, high] }
        if metric == .stress && bounds.lower == 0 && bounds.upper == 3 { return [0, 1, 2, 3] }
        let units = hub.units
        let factor = units.converted(1, metric)
        let start = (bars ? min(0, low) : low) * factor
        let end = (bars ? max(0, high) : high) * factor
        let step = (bounds.upper - bounds.lower) * factor / (type >= .xxLarge ? 2 : 3.5)
        guard step.isFinite, step > 0, start < end else { return [low] }
        let base = pow(10, floor(log10(step)))
        let fraction = [1.0, 2, 5, 10].first { $0 * base >= step } ?? 10
        let minimum = pow(10.0, -Double(units.precision(for: metric)))
        let interval = max(minimum, fraction * base)
        let first = ceil(start / interval)
        return (0..<5).compactMap { i in
            let value = (first + Double(i)) * interval
            return value <= end ? value / factor : nil
        }
    }

    private func scaleLabel(_ value: Double) -> String {
        let displayed = hub.units.converted(value, metric)
        if !metric.isDuration, metric != .temperature, abs(displayed.rounded() - displayed) < 0.0001 {
            return displayed.rounded().formatted(.number.precision(.fractionLength(0)))
        }
        return hub.units.value(value, metric)
    }

    var body: some View {
        let bounds = PlotBounds(data, span: span, range: range)
        let ticks = type >= .xxLarge ? 2 : tickCount
        let inspected = data.retained(selection)
        let levels = guides(bounds)
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 8) {
                plot(bounds, levels: levels, inspected: inspected)
                HStack(spacing: 2) {
                    ForEach(0..<ticks, id: \.self) { index in
                        let date = bounds.date(CGFloat(index) / CGFloat(max(1, ticks - 1)))
                        if index > 0 { Spacer(minLength: 1) }
                        Text(hourly ? hourLabel(date, dated: false) : date.formatted(.dateTime.month(.abbreviated).day()))
                            .lineLimit(1).minimumScaleFactor(0.72)
                    }
                }.accessibilityHidden(true)
            }
            if !hourly && compare?.1.isEmpty != false && !type.isAccessibilitySize && !levels.isEmpty {
                ZStack(alignment: .trailing) {
                    ForEach(levels, id: \.self) { value in
                        Text(scaleLabel(value))
                            .offset(y: bounds.y(value, height: height) - height / 2)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: height)
                .accessibilityHidden(true)
            }
        }
        .font(.caption2).foregroundStyle(Palette.soft).monospacedDigit()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(metric.label) chart")
        .accessibilityAdjustableAction { move in
            guard let point = inspected ?? data.last, let index = data.points.firstIndex(of: point) else { return }
            let next = max(0, min(data.points.count-1, index + (move == .increment ? 1 : -1)))
            clear?.cancel()
            selection = data.points[next]
        }
        .accessibilityValue(Text(verbatim: accessible))
        .accessibilityAction(named: "Show latest reading") { reset() }
        .accessibilityIdentifier("plot.\(metric.rawValue)")
        // A single detent on acquisition, never a vibration for every sample.
        .sensoryFeedback(.selection, trigger: inspected != nil) { _, acquired in acquired }
        .onChange(of: selection != nil && inspected == nil, initial: true) { _, expired in
            if expired { reset() }
        }
        .onChange(of: selection == nil ? nil : hub.tab) { old, current in
            if old != nil && current != nil { reset() }
        }
        .onDisappear { reset() }
    }

    private func plot(_ bounds: PlotBounds, levels: [Double], inspected: SignalPoint?) -> some View {
        let gap = maxGap ?? (hourly ? 300 : 36*3600)
        let color = metric.color(for: data.last?.value)
        let focus = inspected ?? data.last
        // Hourly samples are minute means. Their simple average need not
        // match the count-weighted heart rate reported by the parent.
        let average = hourly || compare?.1.isEmpty == false || data.low == data.high ? nil : data.mean
        return GeometryReader { proxy in
            let inset: CGFloat = bars ? 10 : 4
            let size = CGSize(width: max(1, proxy.size.width - 2 * inset), height: proxy.size.height)
            ZStack(alignment: .topLeading) {
                Trace(data: data, bounds: bounds, tint: color, gap: gap, tiny: false, bars: bars,
                      dashed: false, guides: levels, average: average, inset: inset)
                    .equatable()
                if let inspected {
                    Rectangle().fill(Color.white.opacity(0.45)).frame(width: 1)
                        .offset(x: inset + bounds.location(inspected, size).x)
                }
                if let (other, points) = compare {
                    let secondary = PlotBounds(points, span: bounds.first...bounds.last)
                    let tint = Self.comparisonTint(other, over: color)
                    Trace(data: points, bounds: secondary, tint: tint,
                          gap: gap, tiny: false, bars: false, dashed: true, inset: inset).equatable()
                    if let focus, let point = points.reading(on: focus.at, calendar: hub.clock.calendar) {
                        // Independent scales can put both readings on exactly
                        // the same pixel. Keep both markers at their true Y.
                        let at = secondary.location(point, size)
                        let overlaps = abs(bounds.location(focus, size).y - at.y) < 6 && (!bars || inspected != nil)
                        let side: CGFloat = overlaps ? 16 : 7
                        Circle().fill(Palette.canvas).stroke(tint, lineWidth: 2).frame(width: side, height: side)
                            .position(at).offset(x: inset)
                    }
                }
                if let focus, !bars || inspected != nil {
                    let side: CGFloat = inspected == nil ? 8 : 11
                    Circle().fill(metric.color(for: focus.value)).frame(width: side, height: side)
                        .overlay(Circle().stroke(Palette.canvas, lineWidth: 1.5))
                        .position(bounds.location(focus, size)).offset(x: inset)
                }
            }
            .frame(width: proxy.size.width, height: size.height)
            .overlay {
                ChartTouches(tap: { point in
                    pick((point.x - inset) / size.width, bounds: bounds, gap: gap)
                    release()
                }, scrub: { _, point in
                    pick((point.x - inset) / size.width, bounds: bounds, gap: gap)
                }, ended: release)
            }
        }.frame(height: height)
    }

    private func hourLabel(_ date: Date, dated: Bool) -> String {
        if let hourlyStamp { return hourlyStamp(date, dated) }
        if dated { return date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).showingTime(in: locale)) }
        return date.formatted(.dateTime.hour().minute().showingTime(in: locale))
    }

    var accessible: String {
        guard let point = data.retained(selection) ?? data.last else { return "No readings" }
        let primary = hub.units.value(point.value, metric, units: true) + ", " +
            (hourly ? hourLabel(point.at, dated: true)
                    : point.at.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale)))
        guard let (other, points) = compare else { return primary }
        let value = points.reading(on: point.at, calendar: hub.clock.calendar)
        let amount = value.map { hub.units.value($0.value, other, units: true) } ?? "No reading"
        return primary + ", " + other.label + ", " + amount
    }

    private func pick(_ fraction: CGFloat, bounds: PlotBounds, gap: TimeInterval) {
        if let clear { clear.cancel(); self.clear = nil }
        let date = bounds.date(fraction)
        let next = data.nearest(to: date).flatMap { abs($0.at.timeIntervalSince(date)) <= gap ? $0 : nil }
        if selection != next { selection = next }
    }

    private func reset() {
        clear?.cancel()
        if selection != nil { selection = nil }
    }

    private func release() {
        guard selection != nil else { return }
        clear?.cancel()
        clear = Task {
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            selection = nil
        }
    }
}
