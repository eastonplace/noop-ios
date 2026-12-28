#if os(iOS)
import SwiftUI

/// Distances refer to the rubber-banded gap, not raw finger travel.
/// Only a direct drag can arm a refresh. Coasting back to the top cannot.
public struct RefreshPull: Equatable, Sendable {
    public init() {}

    public static let threshold: CGFloat = 72
    public private(set) var gap: CGFloat = 0
    public private(set) var dragging = false
    public private(set) var committed = false
    private var signaled = false

    public var armed: Bool { gap >= Self.threshold }
    public var fraction: CGFloat {
        committed ? 1 : min(1, max(0, (gap - 18) / (Self.threshold - 18)))
    }

    public mutating func begin() {
        self = Self()
        dragging = true
    }

    /// Return true for the first threshold crossing of this drag only.
    @discardableResult public mutating func track(_ distance: CGFloat) -> Bool {
        guard dragging || gap > 0 else { return false }
        gap = distance.isFinite ? max(0, distance) : 0
        guard dragging, armed, !signaled else { return false }
        signaled = true
        return true
    }

    public mutating func release(at distance: CGFloat) -> Bool {
        guard dragging else { return false }
        track(distance)
        dragging = false
        committed = armed
        return committed
    }
}

public extension View {
    /// Apply directly to one vertical ScrollView or List. System scrolling owns
    /// the gesture, including direction arbitration with charts and day swipes.
    func noopRefresh(active: Bool = true, busy: Bool = false, action: (@MainActor () async -> Void)?) -> some View {
        modifier(PullToRefresh(active: active, busy: busy, action: action))
    }
}

@MainActor
private struct PullToRefresh: ViewModifier {
    let active: Bool
    let busy: Bool
    let action: (@MainActor () async -> Void)?
    @Environment(\.scenePhase) private var phase
    @Environment(\.isEnabled) private var isEnabled
    @State private var pull = RefreshPull()
    @State private var signal = false
    @State private var running = false

    private var enabled: Bool { active && isEnabled && phase == .active && action != nil }
    private var canStart: Bool { enabled && !busy && !running }

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .scrollBounceBehavior(.always, axes: .vertical)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    max(0, -geometry.contentOffset.y - geometry.contentInsets.top)
                } action: { _, gap in
                    if enabled, pull.track(gap) { signal.toggle() }
                }
                .sensoryFeedback(.selection, trigger: signal)
                .onScrollPhaseChange { old, next, context in
                    guard enabled else { return }
                    if next == .interacting {
                        if canStart { pull.begin() } else { pull = RefreshPull() }
                    } else if old == .interacting && (next == .decelerating || next == .idle) {
                        let geometry = context.geometry
                        if pull.release(at: -geometry.contentOffset.y - geometry.contentInsets.top) {
                            start()
                        }
                    }
                    if next == .idle || next == .animating { pull = RefreshPull() }
                }
                .overlay(alignment: .top) {
                    if pull.gap > 22 {
                        PullRing(pull: pull)
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
                }
                .accessibilityActions {
                    if canStart { Button("Refresh") { start() } }
                }
                // A committed pull still tracks the rebound while work starts.
                .onChange(of: canStart) { _, available in
                    if !available && pull.dragging { pull = RefreshPull() }
                }
                .onChange(of: enabled) { _, active in if !active { pull = RefreshPull() } }
                .onDisappear { pull = RefreshPull() }
        } else if action != nil {
            content.refreshable { await refresh() }
        } else {
            content
        }
    }

    private func start() {
        guard canStart, let action else { return }
        running = true
        Task {
            defer { running = false }
            await action()
        }
    }

    private func refresh() async {
        guard canStart, let action, !Task.isCancelled else { return }
        running = true
        defer { running = false }
        await action()
    }
}

/// The ring stays inside the gap. The chart never moves independently
/// of the native scroll view, even when a read finishes during the rebound.
private struct PullRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let pull: RefreshPull

    var body: some View {
        let progress = pull.fraction
        ZStack {
            Circle().stroke(Color.white.opacity(0.20), lineWidth: 2.4)
            Circle().trim(from: 0, to: progress)
                .stroke(Color.white, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 23, height: 23)
        .scaleEffect(reduceMotion ? 1 : (0.78 + 0.22 * progress))
        .opacity(min(1, max(0, (pull.gap - 22) / 18)))
        .frame(height: pull.gap)
    }
}
#endif
