import NOOPLogic
import SwiftUI
import WidgetKit

enum Tint {
    static let muted = Color(white: 0.73)
    static let base = Color.black
    static let ink = Color.white
    static func recovery(_ value: Double?) -> Color {
        switch RecoveryBand(value) {
        case .low: coral
        case .moderate: Color(red: 1, green: 0.87, blue: 0.04)
        case .high: Color(red: 0.125, green: 0.835, blue: 0.29)
        case nil: .gray
        }
    }
    static let blue = Color(red: 0.28, green: 0.71, blue: 1)
    static let sleep = Color(red: 0.53, green: 0.68, blue: 0.80)
    static let coral = Color(red: 1, green: 0.39, blue: 0.46)
}

struct MiniTrace: View {
    let points: [SignalPoint]
    let gap: TimeInterval
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard let first = points.first, let last = points.last else { return }
            var lo = first.value, hi = lo
            for point in points { lo = min(lo, point.value); hi = max(hi, point.value) }
            let padding = max(0, (6 - (hi - lo)) / 2)
            lo -= padding
            hi += padding
            let width = max(1, last.at.timeIntervalSince(first.at))
            var path = Path()
            var previous: Date?
            for point in points {
                let x = 2 + max(0, size.width - 4) * point.at.timeIntervalSince(first.at) / width
                let y = hi == lo ? size.height / 2 : (size.height - 4) * (hi - point.value) / (hi - lo) + 2
                let position = CGPoint(x: x, y: y)
                if let previous, point.at.timeIntervalSince(previous) <= gap { path.addLine(to: position) }
                else {
                    path.move(to: position)
                    context.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(color))
                }
                if point == last {
                    context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(color))
                }
                previous = point.at
            }
            context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        }
        .frame(maxHeight: 46)
        .accessibilityHidden(true)
    }
}

/// Today and WidgetKit use the same scale, starting point and missing-data state.
struct ScoreDial: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let metric: Measure
    let value: Double?
    let units: DisplayUnits
    let size: CGFloat
    let color: Color
    var compactLabel = false
    var recoveryLabel = false

    var body: some View {
        let strain = metric == .strain
        let fraction = min(1, max(0, (value ?? 0) / (strain ? 21 : 100)))
        let width = max(2, size * (compactLabel ? 0.059 : 0.047))
        let line = StrokeStyle(lineWidth: width, lineCap: .round)
        ZStack {
            ZStack {
                // Distinguish an absent measurement from a measured zero.
                Circle().stroke(Color.white.opacity(value == nil ? 0.25 : (compactLabel ? 0.24 : 0.145)),
                                style: value == nil ? StrokeStyle(lineWidth: width * 0.65, dash: [3, 5]) : line)
                if fraction > 0 {
                    Circle().trim(from: 0, to: fraction)
                        .stroke(color, style: line).widgetAccentable()
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
                }
            }.rotationEffect(.degrees(-90))
            VStack(spacing: 0) {
                Text(units.value(value, metric))
                    .font(.system(size: size * (recoveryLabel ? 0.37 : strain && !units.strain100 ? 0.26 : 0.31)))
                    .monospacedDigit()
                if recoveryLabel {
                    HStack(spacing: 3) {
                        Image(systemName: "heart.fill").foregroundStyle(color).font(.system(size: size * 0.08))
                        Text(metric.label).font(.system(size: size * 0.106, weight: .medium))
                    }
                } else if compactLabel {
                    Text(metric.label).font(.system(size: size * 0.155, weight: .medium))
                }
            }
            .lineLimit(1).minimumScaleFactor(0.74).padding(.horizontal, size * 0.08)
            .foregroundStyle(value == nil ? Color(white: 0.58) : .white)
        }
        .padding(width / 2)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Use the measured fraction, even between the standard quarter-charge symbols.
struct ChargeLevel: View {
    let level: Int
    var body: some View {
        GeometryReader { space in
            let h = space.size.height
            let w = space.size.width - h * 0.2
            let inset = min(3, h * 0.17)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: h * 0.25)
                    .strokeBorder(.secondary, lineWidth: 1)
                    .frame(width: w, height: h)
                RoundedRectangle(cornerRadius: h * 0.11)
                    .frame(width: max(0, w - 2 * inset) * CGFloat(min(100, max(0, level))) / 100,
                           height: h - 2 * inset)
                    .offset(x: inset)
                Capsule().fill(.secondary)
                    .frame(width: h * 0.11, height: h * 0.4).offset(x: w + h * 0.09)
            }
        }
        .accessibilityHidden(true)
    }
}
