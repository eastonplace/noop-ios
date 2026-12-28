#if os(iOS)
import SwiftUI
import NOOPLogic

extension Color {
    static let breathBlue = Color(red: 75/255, green: 167/255, blue: 255/255)
}

func durationString(_ seconds: Double) -> String {
    let total = Int(min(31_536_000, max(0, seconds)))
    return String(format: "%02d:%02d", total / 60, total % 60)
}

struct PulseLabel: View {
    let pulse: Pulse
    var calm = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let current = Plan.fresh(pulse(), now: Date(), calm: calm)
            HStack(spacing: 6) {
                if current != nil {
                    Circle().fill(Color(red: 1, green: 0.14, blue: 0.26)).frame(width: 6, height: 6)
                }
                Text(current.map { "\($0) bpm" } ?? "No pulse")
                    .font(.subheadline).monospacedDigit()
                    .foregroundStyle(current == nil ? Color.secondary : .white)
            }.accessibilityElement(children: .ignore)
            .accessibilityLabel(current.map { "Heart rate \($0) beats per minute" } ?? "Waiting for heart rate")
        }
    }
}

/// A single cycle. Each phase occupies its share of the actual period.
struct RhythmTrace: View {
    let rhythm: Rhythm
    var expanded = false
    var body: some View {
        if !rhythm.phases.isEmpty {
            Canvas { context, size in
                guard rhythm.period > 0 else { return }
                var curve = Path()
                var elapsed = 0.0
                var full = rhythm.phases.first?.action == .exhale
                let top: CGFloat = 3, bottom = size.height - 3
                curve.move(to: CGPoint(x: 1, y: full ? top : bottom))
                for phase in rhythm.phases {
                    let start = curve.currentPoint ?? .zero
                    elapsed += phase.seconds
                    if phase.action == .inhale { full = true }
                    if phase.action == .exhale { full = false }
                    let end = CGPoint(x: 1 + (size.width - 2) * elapsed / rhythm.period, y: full ? top : bottom)
                    let mid = (start.x + end.x) / 2
                    curve.addCurve(to: end, control1: CGPoint(x: mid, y: start.y), control2: CGPoint(x: mid, y: end.y))
                }
                if expanded {
                    // Echo the selected timing below the guide. All contours
                    // meet at the same phase boundaries, with no extra cycles.
                    var echoes = Path()
                    for step in 1...12 {
                        let offset = Double(step) / 15
                        let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: 1 - offset,
                                                          tx: 0, ty: bottom * offset)
                        echoes.addPath(curve, transform: transform)
                    }
                    context.stroke(echoes, with: .color(Color(red: 0.43, green: 0.58, blue: 0.71)), lineWidth: 0.8)
                }
                context.stroke(curve, with: .color(.white), style: .init(lineWidth: expanded ? 2 : 1.4, lineCap: .round))
            }.accessibilityHidden(true)
        }
    }
}

struct DurationControl: View {
    @Binding var minutes: Int
    @State private var dragStart: Int?

    var body: some View {
        let duration = minutes == 0 ? "Open" : minutes == 1 ? "1 minute" : "\(minutes) minutes"
        HStack {
            Button { minutes = max(0, minutes - 1) } label: {
                Image(systemName: "minus").frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(minutes == 0).accessibilityLabel("Shorter")
            Text(duration)
                .font(.title3.monospacedDigit())
                .frame(maxWidth: .infinity, minHeight: 48)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { event in
                    let delta = event.translation
                    guard abs(delta.width) > abs(delta.height) else { return }
                    let start = dragStart ?? minutes
                    dragStart = start
                    minutes = min(30, max(0, start + Int((delta.width / 10).rounded())))
                }.onEnded { _ in dragStart = nil })
            Button { minutes = min(30, minutes + 1) } label: {
                Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
            }.disabled(minutes == 30).accessibilityLabel("Longer")
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Duration")
        .accessibilityValue(duration)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: minutes = min(30, minutes + 1)
            case .decrement: minutes = max(0, minutes - 1)
            @unknown default: break
            }
        }
    }
}

/// One vector drawing surface. Only this subtree redraws at animation cadence.
struct PacedOrb: View {
    let plan: Plan
    let time: ActiveTime
    let tempo: Double?
    let tick: ContinuousClock.Instant
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        TimelineView(.animation(minimumInterval: reduced ? 0.5 : 1/24, paused: time.paused)) { _ in
            let elapsed = time.seconds()
            let position = plan.position(elapsed)
            let fill = amplitude(elapsed, position)
            let title = time.paused ? "Paused" : plan.mode == .calm ? "Follow" : position.phase.title
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(ZStackLayout())
            layout {
                Canvas { context, size in
                    let width = min(size.width, size.height)
                    let center = CGPoint(x: size.width/2, y: size.height/2)
                    context.translateBy(x: center.x, y: center.y)
                    // The inner edge follows the phase. A quiet timer stays still.
                    let radius = width * (0.30 + 0.105 * fill)
                    let length = width * (0.125 - 0.055 * fill)
                    var rays = Path()
                    for index in 0..<120 {
                        let angle = Double(index) * .pi / 60
                        let outer = radius + length * (0.80 + 0.20 * cos(6 * angle))
                        let x = cos(angle), y = sin(angle)
                        rays.move(to: CGPoint(x: radius * x, y: radius * y))
                        rays.addLine(to: CGPoint(x: outer * x, y: outer * y))
                    }
                    context.stroke(rays, with: .color(Color(white: 0.82)), style: .init(lineWidth: 1.25, lineCap: .round))
                }.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
                VStack(spacing: 4) {
                    Text(title).font(.title3.weight(.medium))
                    if !time.paused {
                        if plan.mode == .calm, let tempo {
                            Text("\(Int(tempo.rounded())) bpm")
                        } else if position.phase.action != .rest {
                            Text("\(Int(position.remaining.rounded(.up)))").font(.title.weight(.medium))
                        }
                    }
                }
                .multilineTextAlignment(.center)
                .monospacedDigit()
                .foregroundStyle(.white)
                .frame(maxWidth: type.isAccessibilitySize ? .infinity : 150)
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: 380)
    }

    private func amplitude(_ elapsed: Double, _ position: Position) -> Double {
        guard !reduced else { return 0.85 }
        guard plan.mode == .calm else { return position.fill }
        let span = tick.duration(to: .now).components
        let t = Double(span.seconds) + Double(span.attoseconds) * 1e-18
        return 0.3 + 0.7 * exp(-max(0,t) * 5)
    }
}
#endif
