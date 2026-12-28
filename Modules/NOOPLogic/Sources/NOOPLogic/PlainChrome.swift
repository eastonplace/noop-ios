#if os(iOS)
import SwiftUI
import UIKit

public extension ToolbarContent {
    /// Keep the native toolbar layout and hit regions without a glass surround.
    func plainChrome() -> some ToolbarContent { FlatItem(item: self) }
}

// Keep the OS-specific builder local. Exposing its erased return type in a
// public toolbar signature breaks optimized linking on the iOS 27 SDK.
private struct FlatItem<Content: ToolbarContent>: ToolbarContent {
    let item: Content
    var body: some ToolbarContent {
        if #available(iOS 26.0, *) {
            item.sharedBackgroundVisibility(.hidden)
        } else {
            item
        }
    }
}

public struct PlainBarIcon: View {
    private let name, label: String
    public init(_ name: String, label: String) { self.name = name; self.label = label }
    public var body: some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .accessibilityLabel(label)
    }
}

public extension View {
    /// Only for a pushed destination. Sheet roots keep their own Close or Done.
    @ViewBuilder func plainBackButton() -> some View {
        if #available(iOS 26.0, *) {
            modifier(PlainBackButton())
        } else {
            self
        }
    }
}

private struct PlainBackButton: ViewModifier {
    @Environment(\.dismiss) private var dismiss
    func body(content: Content) -> some View {
        content.navigationBarBackButtonHidden()
            .background { BackGesture().frame(width: 0, height: 0).accessibilityHidden(true) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { PlainBarIcon("chevron.backward", label: "Back") }
                        .accessibilityIdentifier("BackButton")
                }.plainChrome()
            }
    }
}

/// SwiftUI disables edge navigation for a custom back control. Restore only
/// the native edge gesture, scoped to the top destination while it is visible.
private struct BackGesture: UIViewControllerRepresentable {
    final class Host: UIViewController, UIGestureRecognizerDelegate {
        private weak var edge: UIGestureRecognizer?
        private weak var previous: (any UIGestureRecognizerDelegate)?
        private var wasEnabled = false

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let stack = navigationController, stack.viewControllers.count > 1,
                  let edge = stack.interactivePopGestureRecognizer, edge.delegate !== self else { return }
            self.edge = edge
            previous = edge.delegate
            wasEnabled = edge.isEnabled
            edge.delegate = self
            edge.isEnabled = true
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if let edge, edge.delegate === self {
                edge.delegate = previous
                if edge.state == .possible { edge.isEnabled = wasEnabled }
            }
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let stack = navigationController, stack.viewControllers.count > 1,
                  stack.transitionCoordinator == nil, stack.presentedViewController == nil else { return false }
            return true
        }
    }

    func makeUIViewController(context: Context) -> Host { Host() }
    func updateUIViewController(_ controller: Host, context: Context) {}
}
#endif
