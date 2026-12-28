import SwiftUI
import NOOPLogic

extension View {
    func pullToUpdate(_ tab: SectionTab) -> some View {
        modifier(DayRefresh(tab: tab))
    }
}

private struct DayRefresh: ViewModifier {
    @Environment(Hub.self) private var hub
    let tab: SectionTab

    func body(content: Content) -> some View {
        let active = hub.tab == tab && hub.panel == nil && !hub.training.isPresented &&
            hub.ready && !hub.changingSource
        content.noopRefresh(active: active, busy: hub.refreshing) {
            guard hub.tab == tab, hub.panel == nil, !hub.training.isPresented else { return }
            await hub.refresh()
        }
    }
}

/// Keep the normal glyph's footprint. A short local read should never flash
/// the busy state. A strap transfer may outlive the pull by several seconds.
struct SyncIndicator<Resting: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var visible = false
    let active: Bool
    var size: CGFloat = 16
    @ViewBuilder let resting: () -> Resting

    var body: some View {
        let running = active && phase == .active
        resting()
            .opacity(visible ? 0 : 1)
            .overlay {
                if visible {
                    SyncOrbit(reduced: reduceMotion)
                        .frame(width: size, height: size)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .task(id: running) {
                if running {
                    do { try await Task.sleep(for: .milliseconds(150)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.14)) { visible = running }
            }
            .onDisappear { visible = false }
    }
}

/// Reserve a fixed footprint during a local read. Quick reads finish before
/// the arc appears, just like the status indicator in the header.
struct ReadProgress: View {
    let title: String
    let showsTitle: Bool
    let size: CGFloat

    init(_ title: String, showsTitle: Bool = true, size: CGFloat = 22) {
        self.title = title
        self.showsTitle = showsTitle
        self.size = size
    }

    var body: some View {
        VStack(spacing: 10) {
            SyncIndicator(active: true, size: size) {
                Color.clear.frame(width: size, height: size)
            }
            if showsTitle { Text(title).foregroundStyle(Palette.soft) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

/// The leading and trailing caps travel independently around a single track.
/// Core Animation interpolates both ends without a per-frame callback to SwiftUI.
struct SyncOrbit: UIViewRepresentable {
    let reduced: Bool

    func makeUIView(context: Context) -> Ring { Ring() }
    func updateUIView(_ view: Ring, context: Context) { view.reduced = reduced }

    final class Ring: UIView {
        private let track = CAShapeLayer()
        private let arc = CAShapeLayer()
        var reduced = false {
            didSet { if oldValue != reduced { updateMotion() } }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            for stroke in [track, arc] {
                stroke.fillColor = nil
                stroke.lineCap = .round
                stroke.strokeColor = UIColor.white.withAlphaComponent(stroke === arc ? 1 : 0.23).cgColor
                layer.addSublayer(stroke)
            }
            arc.strokeEnd = 0.72
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let side = min(bounds.width, bounds.height)
            guard side.isFinite, side > 0 else { return }
            let width = min(2, side * 0.115)
            let path = UIBezierPath(arcCenter: CGPoint(x: bounds.midX, y: bounds.midY),
                                    radius: (side - width) / 2, startAngle: -.pi / 2,
                                    endAngle: .pi * 1.5, clockwise: true)
            for stroke in [track, arc] {
                stroke.frame = bounds
                stroke.path = path.cgPath
                stroke.lineWidth = width
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateMotion()
        }

        private func updateMotion() {
            arc.removeAnimation(forKey: "transfer")
            guard window != nil, !reduced else { return }
            let turn = CABasicAnimation(keyPath: "transform.rotation.z")
            turn.fromValue = 0
            turn.toValue = 2 * Double.pi
            turn.timingFunction = CAMediaTimingFunction(name: .linear)
            let length = CAKeyframeAnimation(keyPath: "strokeEnd")
            length.values = [0.72, 0.25, 0.72]
            length.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 2)
            let orbit = CAAnimationGroup()
            orbit.duration = 1.45
            for motion in [turn, length] { motion.duration = orbit.duration }
            orbit.animations = [turn, length]
            orbit.repeatCount = .infinity
            arc.add(orbit, forKey: "transfer")
        }
    }
}
