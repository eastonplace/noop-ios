import SwiftUI
import NOOPLogic

/// One continuous return arrow and a heart, drawn for a small baseline.
private struct RecoveryMark: View {
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 21

    var body: some View {
        Canvas { context, size in
            context.scaleBy(x: size.width / 24, y: size.height / 24)
            var ring = Path()
            ring.addArc(center: CGPoint(x: 12, y: 13), radius: 9.4,
                        startAngle: .degrees(-17), endAngle: .degrees(277), clockwise: false)
            ring.addLine(to: CGPoint(x: 10.3, y: 0.9))
            ring.move(to: CGPoint(x: 13.15, y: 3.65))
            ring.addLine(to: CGPoint(x: 10.3, y: 6.4))
            context.stroke(ring, with: .foreground, style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
            var heart = Path()
            heart.move(to: CGPoint(x: 12, y: 17.8))
            heart.addCurve(to: CGPoint(x: 12, y: 10.5), control1: CGPoint(x: 1.9, y: 11.6), control2: CGPoint(x: 9, y: 6.6))
            heart.addCurve(to: CGPoint(x: 12, y: 17.8), control1: CGPoint(x: 15, y: 6.6), control2: CGPoint(x: 22.1, y: 11.6))
            context.fill(heart, with: .foreground)
        }
        .frame(width: side, height: side).accessibilityHidden(true)
    }
}

/// The same 24-unit drawing grid and baseline in both pickers and their options.
struct MeasureMark: View {
    let metric: Measure
    @ScaledMetric(relativeTo: .body) private var side: CGFloat = 21

    var body: some View {
        if metric == .recovery {
            RecoveryMark()
        } else {
            Canvas { context, size in
                context.scaleBy(x: size.width / 24, y: size.height / 24)
                let glyph = Self.draw(metric)
                context.stroke(glyph.line, with: .foreground,
                               style: .init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                context.fill(glyph.fill, with: .foreground)
            }
            .frame(width: side, height: side).accessibilityHidden(true)
        }
    }

    private static func draw(_ metric: Measure) -> (line: Path, fill: Path) {
        var line = Path()
        var fill = Path()
        func move(_ x: CGFloat, _ y: CGFloat) { line.move(to: CGPoint(x: x, y: y)) }
        func to(_ x: CGFloat, _ y: CGFloat) { line.addLine(to: CGPoint(x: x, y: y)) }
        func curve(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat, _ x: CGFloat, _ y: CGFloat) {
            line.addCurve(to: CGPoint(x: x, y: y), control1: CGPoint(x: a, y: b), control2: CGPoint(x: c, y: d))
        }
        func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, solid: Bool = false) {
            let rect = CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)
            if solid { fill.addEllipse(in: rect) } else { line.addEllipse(in: rect) }
        }
        func clock() {
            circle(12, 13, 8.3)
            move(12, 8.5); to(12, 13); to(15.3, 15)
        }

        switch metric {
        case .recovery:
            break // RecoveryMark includes its own filled heart.
        case .strain:
            move(12, 22)
            curve(3, 22, 1, 12, 7, 7.5)
            curve(7, 10, 8, 11, 9, 11.5)
            curve(12, 9, 12, 5, 11, 2)
            curve(22.5, 9, 22.5, 22, 12, 22)
            line.closeSubpath()
            move(9, 21); curve(8, 18, 12, 17, 13, 14); curve(15, 16, 16, 19, 15, 21)
        case .sleep:
            move(10.5, 2.5)
            curve(7.5, 10, 14, 17, 21.5, 14.4)
            curve(18.7, 25.5, 2.7, 23, 2.7, 12)
            curve(2.7, 7.3, 6, 3.4, 10.5, 2.5)
            line.closeSubpath()
        case .trainingLoad:
            for (i, y) in [14.0, 9, 12, 5].enumerated() {
                fill.addRoundedRect(in: CGRect(x: 3 + CGFloat(i) * 5, y: y, width: 3, height: 20 - y),
                                    cornerSize: CGSize(width: 1.5, height: 1.5))
            }
        case .hrv:
            move(1.5, 13); to(6, 13); to(9.5, 3); to(13.5, 21); to(17, 10); to(19, 13); to(22.5, 13)
        case .heartRate, .restingHR:
            move(12, 20.8)
            curve(8.4, 18, 2, 13.6, 2, 8.8)
            curve(2, 3.2, 8.7, 1.6, 12, 6.5)
            curve(15.3, 1.6, 22, 3.2, 22, 8.8)
            curve(22, 13.6, 15.6, 18, 12, 20.8)
            line.closeSubpath()
            if metric == .restingHR { move(9, 12); to(15, 12) }
        case .stress:
            for (i, h) in [2.0, 5, 9, 4, 6, 2].enumerated() {
                let x = 2 + CGFloat(i) * 4
                move(x, 12 - h); to(x, 12 + h)
            }
        case .respiratoryRate:
            move(12, 2.5); to(12, 8)
            for sign: CGFloat in [-1, 1] {
                func x(_ offset: CGFloat) -> CGFloat { 12 + sign * offset }
                move(12, 8); to(x(5), 13)
                move(x(2), 10); to(x(2), 17)
                curve(x(2), 20, x(6), 21, x(8), 21)
                curve(x(12), 21, x(9), 10, x(6), 6.5)
                curve(x(4), 4.3, x(2), 7, x(2), 10)
            }
        case .oxygen:
            circle(8.4, 13.5, 5.9); circle(17.8, 6.8, 3.2)
            circle(19, 16, 1.8, solid: true)
        case .temperature:
            move(8, 13); to(8, 5)
            curve(8, 1, 14, 1, 14, 5); to(14, 13)
            curve(18, 16, 16, 22, 11, 22); curve(6, 22, 4, 16, 8, 13)
            move(11, 10); to(11, 17); circle(11, 17, 2, solid: true)
            move(18, 5); to(20, 5); move(18, 9); to(19, 9)
        case .sleepMinutes:
            move(2, 6); to(2, 19); move(2, 15); to(22, 15); to(22, 19)
            move(5.5, 10); to(8, 10); curve(9.5, 10, 10, 11, 10, 12); to(10, 15)
            move(10, 9); to(17, 9); curve(20, 9, 22, 11, 22, 15)
        case .sleepNeed:
            clock()
            move(3, 6); to(6, 3); move(18, 3); to(21, 6)
        case .sleepDebt:
            line.addArc(center: CGPoint(x: 11, y: 12), radius: 9,
                        startAngle: .degrees(50), endAngle: .degrees(357), clockwise: false)
            move(11, 7); to(11, 12); to(8, 14); move(15, 16); to(22, 16)
        case .efficiency:
            line.addArc(center: CGPoint(x: 12, y: 12), radius: 9.5,
                        startAngle: .degrees(-25), endAngle: .degrees(280), clockwise: false)
            move(7.6, 12); to(11, 15.4); to(17, 9)
        case .deep:
            move(12, 3); to(12, 13); move(7, 8); to(12, 13); to(17, 8)
            move(2, 19); curve(6, 14, 9, 19, 13, 19); curve(17, 19, 18, 15, 22, 18)
        case .rem:
            move(1.5, 12); curve(7, 2.5, 17, 2.5, 22.5, 12)
            curve(17, 21.5, 7, 21.5, 1.5, 12); line.closeSubpath()
            circle(12, 12, 3.4, solid: true)
        case .steps:
            for (x, y) in [(7.0, 12.0), (17.0, 7.0)] {
                fill.addEllipse(in: CGRect(x: x - 3.3, y: y - 5, width: 6.6, height: 10))
                circle(x, y + 8.5, 2, solid: true)
            }
        case .energy:
            move(14, 2); to(4, 14); to(11, 14); to(10, 22)
            to(20, 10); to(13, 10); line.closeSubpath()
        case .weight:
            line.addRoundedRect(in: CGRect(x: 3, y: 3, width: 18, height: 18),
                                cornerSize: CGSize(width: 4, height: 4))
            move(7, 9); curve(9, 6.6, 15, 6.6, 17, 9)
            move(12, 13); to(14, 10.5)
        case .hydration:
            move(12, 2); curve(9, 6, 4.5, 10, 4.5, 14.5)
            curve(4.5, 24.5, 19.5, 24.5, 19.5, 14.5)
            curve(19.5, 10, 15, 6, 12, 2); line.closeSubpath()
            move(8.5, 14.5); curve(8.5, 16, 9.3, 17, 10.5, 17.6)
        case .caffeine:
            move(3, 8); to(17, 8); to(17, 12)
            curve(17, 21, 3, 21, 3, 12); line.closeSubpath()
            move(17, 9); curve(24, 7, 23, 15, 17, 14)
            move(3, 21); to(18, 21); move(8, 4); to(8, 2); move(12, 4); to(12, 2)
        case .mood:
            circle(12, 12, 9.5)
            circle(8.5, 10, 1.25, solid: true); circle(15.5, 10, 1.25, solid: true)
            move(8, 14.3); curve(10, 17.8, 14, 17.8, 16, 14.3)
        }
        return (line, fill)
    }
}
