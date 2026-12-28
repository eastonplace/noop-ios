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
    private let metrics = [Measure.sleep, .recovery, .strain]
    let target: Double?

    private func color(_ key: Measure) -> Color {
        key == .sleep ? .white : key.color(for: score(key))
    }

    private func score(_ key: Measure) -> Double? {
        let value = hub.dashboard.summary?.read(key)
        if key == .strain, let estimate = hub.dashboard.currentStrain { return estimate }
        return key == .recovery ? RecoveryBand.percent(value).map(Double.init) : value
    }

    var body: some View {
        if type.isAccessibilitySize {
            VStack(spacing: 12) {
                ForEach(metrics) { key in
                    action(key) {
                        HStack(spacing: 16) {
                            ring(key).frame(width: 84)
                            caption(key, centered: false)
                            Spacer()
                            Chev()
                        }
                    }
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 16) {
                ForEach(metrics) { key in
                    action(key) {
                        VStack(spacing: 10) {
                            ring(key)
                            caption(key)
                        }
                    }
                }
            }.padding(.vertical, 4)
        }
    }

    private func action<Content: View>(_ key: Measure, @ViewBuilder content: () -> Content) -> some View {
        Button { open(key) } label: { content().contentShape(.rect) }
            .buttonStyle(DialPress()).accessibilityLabel(label(key, score(key)))
            .accessibilityIdentifier("today.\(key.rawValue)")
    }

    private func caption(_ key: Measure, centered: Bool = true) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: key == .sleep ? "moon.fill" : key == .strain ? "bolt.fill" : "heart.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(color(key))
                    .accessibilityHidden(true)
                Text(key.label).font(.subheadline.weight(.medium))
            }
            Text(detail(key, score(key))).font(.footnote).monospacedDigit().foregroundStyle(Palette.soft)
        }.lineLimit(type.isAccessibilitySize ? nil : 1).minimumScaleFactor(0.7)
    }

    private func ring(_ key: Measure) -> some View {
        let value = score(key)
        let tint = color(key)
        return Color.clear.aspectRatio(1, contentMode: .fit).overlay {
            GeometryReader { geometry in
                let size = geometry.size.width
                ZStack {
                    Arc(value: value, metric: key, color: tint, width: size * 0.058)
                    Text(hub.units.value(value, key))
                        .font(.system(size: size * (key == .strain && !hub.units.strain100 ? 0.265 : 0.32),
                                      weight: .regular, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.72)
                        .foregroundStyle(value == nil ? Palette.soft : .white)
                        .padding(.horizontal, size * 0.10)
                }
            }
        }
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

private struct Arc: View {
    let value: Double?
    let metric: Measure
    let color: Color
    let width: CGFloat

    var body: some View {
        let progress = min(1, max(0, (value ?? 0) / (metric == .strain ? 21 : 100)))
        ZStack {
            Circle().stroke(color.opacity(value == nil ? 0.32 : 0.16),
                            style: StrokeStyle(lineWidth: width, dash: value == nil ? [3, 6] : []))
            if progress > 0 {
                Circle().trim(from: 0, to: progress)
                    .stroke(AngularGradient(colors: [color.opacity(metric == .sleep ? 1 : 0.54), color, color],
                                            center: .center, startAngle: .zero, endAngle: .degrees(360 * progress)),
                            style: StrokeStyle(lineWidth: width, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }.padding(width * 1.12)
        .overlay {
            if progress > 0 {
                let line = width * 0.21
                Circle().trim(from: 0, to: progress)
                    .stroke(color.opacity(0.84), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .padding(line / 2)
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}
