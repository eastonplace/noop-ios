import SwiftUI

/// One 22-point grid. The horizon and crescent bookend the day, the
/// offset plates and columns mirror the training and history screens.
struct TabDrawing: Shape {
    let tab: SectionTab
    let selected: Bool

    // Stroke and combine each pair once. The tab bar always draws at 22pt.
    private static let symbols = Dictionary(uniqueKeysWithValues: SectionTab.allCases.map {
        ($0, (idle: draw($0, selected: false), active: draw($0, selected: true)))
    })

    func path(in rect: CGRect) -> Path {
        guard let glyph = Self.symbols[tab] else { return Path() }
        let path = selected ? glyph.active : glyph.idle
        if rect == CGRect(x: 0, y: 0, width: 22, height: 22) { return path }
        let size = min(rect.width, rect.height)
        let transform = CGAffineTransform(translationX: rect.midX - size / 2, y: rect.midY - size / 2)
        return path.applying(transform.scaledBy(x: size / 22, y: size / 22))
    }

    private static func draw(_ tab: SectionTab, selected: Bool) -> Path {
        var lines = Path()
        var solid = Path()
        func line(_ x: Double, _ y: Double, _ endX: Double, _ endY: Double) {
            lines.move(to: CGPoint(x: x, y: y))
            lines.addLine(to: CGPoint(x: endX, y: endY))
        }
        switch tab {
        case .today:
            var sun = Path()
            sun.addArc(center: CGPoint(x: 11, y: 14), radius: 5, startAngle: .degrees(180),
                       endAngle: .degrees(360), clockwise: false)
            lines.addPath(sun)
            if selected { solid.addPath(sun) }
            line(1.5, 14, 20.5, 14)
            line(5.5, 18, 16.5, 18)
            line(11, 3.5, 11, 5.4)
            line(3.6, 6.6, 5, 8)
            line(18.4, 6.6, 17, 8)
        case .train:
            line(1, 11, 21, 11)
            for x in [3.4, 18.6] { line(x, 7.7, x, 14.3) }
            for x in [6.4, 15.6] { line(x, 5.6, x, 16.4) }
            if selected {
                for x in [3.4, 15.6] {
                    solid.addRoundedRect(in: CGRect(x: x, y: 7, width: 3, height: 8), cornerSize: CGSize(width: 1, height: 1))
                }
            }
        case .sleep:
            var moon = Path()
            moon.move(to: CGPoint(x: 9.6, y: 2.5))
            moon.addCurve(to: CGPoint(x: 19.4, y: 13.5), control1: CGPoint(x: 7, y: 9.3),
                          control2: CGPoint(x: 12.5, y: 15.4))
            moon.addCurve(to: CGPoint(x: 3, y: 11), control1: CGPoint(x: 16.6, y: 23.5),
                          control2: CGPoint(x: 3, y: 20.7))
            moon.addCurve(to: CGPoint(x: 9.6, y: 2.5), control1: CGPoint(x: 3, y: 6.7),
                          control2: CGPoint(x: 6.2, y: 3.2))
            moon.closeSubpath()
            if selected { solid = moon }
            lines = moon
        case .trends:
            for (i, y) in [14.0, 9.0, 12.0, 6.5, 3.5].enumerated() {
                let x = 3 + Double(i) * 4
                line(x, y, x, 18.5)
            }
        }
        let width = selected ? (tab == .trends ? 2.6 : 2.0) : 1.5
        let outline = lines.strokedPath(StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        return solid.isEmpty ? outline : solid.union(outline)
    }
}
