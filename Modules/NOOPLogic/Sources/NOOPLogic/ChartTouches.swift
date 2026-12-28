#if os(iOS)
import SwiftUI
import UIKit

/// The chart owns taps and horizontal scrubs. Reject a vertical pan before it
/// begins so that the parent scroll view can take the same touch, even if it
/// starts directly on a data point. The SwiftUI plot owns VoiceOver actions.
public struct ChartTouches: UIViewRepresentable {
    let tap: (CGPoint) -> Void
    let scrub: (_ start: CGPoint, _ point: CGPoint) -> Void
    let ended: () -> Void

    public init(tap: @escaping (CGPoint) -> Void,
                scrub: @escaping (_ start: CGPoint, _ point: CGPoint) -> Void,
                ended: @escaping () -> Void = {}) {
        self.tap = tap
        self.scrub = scrub
        self.ended = ended
    }

    public func makeCoordinator() -> Handler { Handler(self) }

    public func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isAccessibilityElement = false
        let target = context.coordinator
        let pan = UIPanGestureRecognizer(target: target, action: #selector(Handler.pan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = target
        view.addGestureRecognizer(pan)
        view.addGestureRecognizer(UITapGestureRecognizer(target: target, action: #selector(Handler.tap(_:))))
        return view
    }

    public func updateUIView(_ uiView: UIView, context: Context) { context.coordinator.events = self }

    @MainActor public final class Handler: NSObject, UIGestureRecognizerDelegate {
        var events: ChartTouches
        private var initial = CGPoint.zero

        init(_ events: ChartTouches) { self.events = events }

        public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            initial = touch.location(in: gestureRecognizer.view)
            return true
        }

        public func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            let p = recognizer.location(in: recognizer.view)
            return abs(p.x - initial.x) > abs(p.y - initial.y)
        }

        public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }

        @objc func tap(_ sender: UITapGestureRecognizer) {
            events.tap(sender.location(in: sender.view))
        }

        @objc func pan(_ sender: UIPanGestureRecognizer) {
            let location = sender.location(in: sender.view)
            switch sender.state {
            case .began, .changed:
                events.scrub(initial, location)
            case .ended:
                events.scrub(initial, location)
                events.ended()
            case .cancelled, .failed:
                events.ended()
            default: break
            }
        }
    }
}
#endif
