#if targetEnvironment(simulator) && !NOOP_WIDGET
import NOOPLogic
import SwiftUI
import WidgetKit

/// Deterministic simulator fixtures. This file is excluded from the extension and device builds.
struct WidgetGallery: View {
    var initialPage = 0
    private let date = DayClock().occurrence(9 * 60 + 41, on: Date()) ?? Date()

    private var example: Glance {
        SurfaceExample.widget(at: date, details: true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                switch initialPage {
                case 7:
                    staleExamples(now: .now)
                case 5, 6:
                    activityExamples(now: .now)
                        .frame(width: initialPage == 6 ? 314 : 352)
                        .dynamicTypeSize(initialPage == 6 ? .xxxLarge : .large)
                case 1:
                    let sample = example
                    title("Small")
                    HStack(spacing: 18) {
                        face(.stress, .systemSmall, sample)
                        face(.coach, .systemSmall, sample)
                    }
                    title("Medium")
                    face(.pulse, .systemMedium, sample)
                    face(.stress, .systemMedium, sample)
                    face(.coach, .systemMedium, sample)
                case 2:
                    let sample = example
                    title("Lock Screen")
                    HStack(spacing: 21) {
                        face(.today, .accessoryCircular, sample)
                        face(.strain, .accessoryCircular, sample)
                        face(.today, .accessoryRectangular, sample)
                    }
                    face(.today, .accessoryInline, sample)
                    title("Vitals hidden")
                    face(.pulse, .systemMedium, protectedExample)
                    title("Waiting for sync")
                    face(.today, .systemMedium, nil)
                    title("StandBy")
                    HStack(spacing: 18) {
                        face(.today, .systemSmall, sample, standBy: true)
                        face(.pulse, .systemSmall, sample, standBy: true)
                    }
                case 3:
                    let sample = example
                    title("Scores only")
                    face(.today, .systemLarge, protectedExample)
                    title("Stale pulse")
                    HStack(spacing: 18) {
                        face(.pulse, .systemSmall, stale)
                        face(.stress, .systemSmall, protectedExample)
                    }
                    title("Readings hidden")
                    face(.today, .systemMedium, sample).redacted(reason: .privacy)
                case 4:
                    let sample = example
                    let compact = Glance(day: sample.day, updated: date, recovery: 100, strain: 21, sleep: 100,
                                        target: 19.8, stress: 1.2, bpm: 128, measured: date, battery: 100,
                                        highScale: true, hrv: 112, resting: 56,
                                        trace: sample.trace?.map { SignalPoint($0.at, $0.value + 66) },
                                        history: sample.history, coach: sample.coach, batteryAt: date)
                    title("Compact · XXXL")
                    HStack(spacing: 12) {
                        face(.today, .systemSmall, compact)
                        face(.pulse, .systemSmall, compact)
                    }
                    face(.today, .systemMedium, compact)
                    face(.today, .systemLarge, compact)
                    HStack(spacing: 12) {
                        face(.stress, .systemSmall, compact)
                        face(.coach, .systemSmall, compact)
                    }
                default:
                    let sample = example
                    title("Small")
                    HStack(spacing: 18) {
                        face(.today, .systemSmall, sample)
                        face(.pulse, .systemSmall, sample)
                    }
                    title("Medium")
                    face(.today, .systemMedium, sample)
                    title("Large")
                    face(.today, .systemLarge, sample)
                }
            }.padding(.vertical, 6).frame(maxWidth: .infinity)
        }
        .scrollIndicators(.hidden)
        .background(Color(red: 35 / 255, green: 35 / 255, blue: 38 / 255).ignoresSafeArea())
        .preferredColorScheme(.dark)
    }

    @ViewBuilder private func staleExamples(now: Date) -> some View {
        let rest = LiveStatus(title: "Full body", detail: "Barbell full squat · Set 2 of 3", elapsed: 440,
                              asOf: now.addingTimeInterval(-90), restUntil: now.addingTimeInterval(-5))
        title("Lock Screen")
        activity(.heart, LiveStatus(title: "Heart rate", asOf: now, bpm: 78, measuredAt: now), stale: true)
        activity(.sync, LiveStatus(title: "Syncing WHOOP", detail: "14 blocks saved", asOf: now), stale: true)
        activity(.lift, rest, stale: true)
        title("Expanded Island · Rest complete")
        ActivityFace(context: ActivitySnapshot(id: UUID(), kind: .lift, state: rest, isStale: true)).islandBottom
            .padding(.horizontal, 15).padding(.vertical, 6).background(.black, in: .capsule)
            .allowsHitTesting(false)
        title("Expired pulse")
        face(.pulse, .systemMedium, stale)
        title("Scores only · 100-point scale")
        let scaled = Glance(day: DayClock().key(date), updated: date, recovery: 84, strain: 12.6, sleep: 92,
                            target: 14.8, stress: 1.2, bpm: nil, measured: nil, battery: nil, highScale: true)
        face(.coach, .systemMedium, scaled)
    }

    @ViewBuilder private func activityExamples(now: Date) -> some View {
        let label = initialPage == 6 ? "Single-leg dumbbell Romanian deadlift" : "Barbell full squat"
        let detail = label + " · Set 2 of 3"
        let rest = LiveStatus(title: "Full body", detail: detail, elapsed: 392, asOf: now, restUntil: now.addingTimeInterval(85))
        let signal = [73, 75, 78, 79, 78, 76, 77, 78, 82, 86, 84, 83, 81, 80, 79, 78, 79, 77, 76, 77, 78, 79, 77, 78]
        let trace = signal.enumerated().map { SignalPoint(now.addingTimeInterval(Double($0.offset - 23)), Double($0.element)) }
        title("Lock Screen")
        activity(.heart, LiveStatus(title: "Heart rate", asOf: now, bpm: 78, measuredAt: now, trace: trace))
        activity(.sync, LiveStatus(title: "Syncing WHOOP", detail: "14 blocks saved", elapsed: 38, asOf: now))
        activity(.workout, LiveStatus(title: "Running", elapsed: 1793, asOf: now, bpm: 146, measuredAt: now, metric: false, distance: 5100))
        title("Lift")
        activity(.lift, LiveStatus(title: "Full body", detail: detail, elapsed: 3621, asOf: now, bpm: 138, measuredAt: now))
        activity(.lift, rest)
        activity(.lift, rest, stale: true)
        activity(.lift, LiveStatus(title: "Full body", detail: detail, paused: true, elapsed: 895, asOf: now))
        title("Expanded controls")
        ActivityFace(context: ActivitySnapshot(id: UUID(), kind: .lift, state: rest, isStale: false)).islandBottom
            .padding(.horizontal, 14).padding(.vertical, 6).background(.black, in: .capsule)
            .allowsHitTesting(false)
    }

    private func activity(_ kind: SessionKind, _ state: LiveStatus, stale: Bool = false) -> some View {
        ActivityFace(context: ActivitySnapshot(id: UUID(), kind: kind, state: state, isStale: stale))
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .allowsHitTesting(false)
    }

    private var stale: Glance {
        let stamp = date.addingTimeInterval(-901)
        return Glance(day: DayClock().key(date), updated: stamp, recovery: nil, strain: nil, sleep: nil,
                      target: nil, stress: nil, bpm: 62, measured: stamp, battery: nil, highScale: false,
                      trace: [SignalPoint(stamp, 62)])
    }

    private var protectedExample: Glance {
        SurfaceExample.widget(at: date, details: false)
    }

    private func title(_ label: String) -> some View {
        Text(label).font(.footnote.weight(.medium)).foregroundStyle(.white.opacity(0.72))
    }

    private func face(_ kind: GlanceKind, _ family: WidgetFamily, _ value: Glance?, standBy: Bool = false) -> some View {
        let view = GlanceFace(kind: kind, family: family, data: value, date: date, standBy: standBy)
        let narrow = initialPage == 4
        let width: CGFloat = family == .systemSmall ? (narrow ? 146 : 160) : (narrow ? 292 : 338)
        let height: CGFloat = family == .systemLarge ? (narrow ? 311 : 354) : (narrow ? 146 : 160)
        return Group {
            switch family {
            case .accessoryCircular: view.frame(width: 60, height: 60)
            case .accessoryRectangular: view.frame(width: 166, height: 60)
            case .accessoryInline: view.font(.subheadline).frame(width: 338, height: 24)
            default:
                view.padding(15)
                    .frame(width: width, height: height)
                    .dynamicTypeSize(narrow ? .xxxLarge : .large)
                    .background(.black, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
        .allowsHitTesting(false)
    }
}
#endif
