import SwiftUI
import NOOPLogic

private struct DialPress: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.76 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

struct Scores: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .caption2) private var iconSize: CGFloat = 8
    private let metrics = [Measure.sleep, .recovery, .strain]
    let target: Double?

    var body: some View {
        if type.isAccessibilitySize {
            VStack(spacing: 12) {
                ForEach(metrics) { key in
                    tile(key)
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 18) {
                ForEach(metrics) { key in
                    tile(key)
                        .containerRelativeFrame(.horizontal) { span, _ in
                            let side = max(0, span - 2 * (16 + 18)) / 3.18
                            return key == .recovery ? side * 1.18 : side
                        }
                }
            }
        }
    }

    private func tile(_ key: Measure) -> some View {
        let saved = hub.dashboard.summary?.read(key)
        let value = key == .strain ? hub.dashboard.currentStrain ?? saved : saved
        let score = key == .recovery ? RecoveryBand.percent(value).map(Double.init) : value
        let tint: Color = key == .sleep ? .white : key.color(for: score)
        let stacked = !type.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 16))
        return Button { open(key) } label: {
            layout {
                if stacked {
                    Color.clear.aspectRatio(1, contentMode: .fit).overlay {
                        GeometryReader { geometry in
                            ScoreDial(metric: key, value: score, units: hub.units, size: geometry.size.width,
                                      color: tint)
                        }
                    }
                } else {
                    ScoreDial(metric: key, value: score, units: hub.units, size: 84, color: tint)
                }
                VStack(alignment: stacked ? .center : .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Image(systemName: key == .sleep ? "moon.fill" : key == .recovery ? "heart.fill" : "bolt.fill")
                            .font(.system(size: iconSize, weight: .medium))
                            .foregroundStyle(tint)
                            .accessibilityHidden(true)
                        Text(key.label).font(.subheadline.weight(.medium))
                    }
                    Text(detail(key, score)).font(.footnote).monospacedDigit().foregroundStyle(Palette.soft)
                }
                .lineLimit(stacked ? 1 : nil).minimumScaleFactor(0.72)
                .fixedSize(horizontal: false, vertical: true)
                if !stacked {
                    Spacer()
                    Chev()
                }
            }.contentShape(Rectangle())
        }.buttonStyle(DialPress())
        .accessibilityLabel(label(key, score)).accessibilityIdentifier("today.\(key.rawValue)")
    }

    private func detail(_ key: Measure, _ n: Double?) -> String {
        if key == .strain, hub.dashboard.currentStrain != nil { return "Live estimate" }
        if key == .strain, let target { return "Goal \(hub.units.value(target, .strain))" }
        guard let n else { return "No score" }
        if key == .recovery { return RecoveryBand(n)?.rawValue ?? "No score" }
        if key == .strain { return n < 10 ? "Light" : n < 14 ? "Moderate" : n < 18 ? "High" : "Very high" }
        return hub.dashboard.summary?.totalSleepMin.map { Language.duration(minutes: $0) } ?? hub.units.value(n, key, units: true)
    }

    private func label(_ metric: Measure, _ value: Double?) -> String {
        guard let value else { return "\(metric.label), Not available" }
        let reading = hub.units.value(value, metric, units: true)
        let context = detail(metric, value)
        return "\(metric.label), \(reading)" + (context == reading ? "" : ", \(context)")
    }
    private func open(_ metric: Measure) {
        if metric == .sleep { hub.tab = .sleep }
        else { hub.panel = .measure(metric) }
    }
}
