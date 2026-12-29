import NOOPLogic
import SwiftUI
import WidgetKit

/// Read-only illustrations. This type has no source, session, or publishing service.
enum SurfaceExample {
    static func widget(at date: Date, details: Bool, highScale: Bool = false, display: ClockDisplay? = nil) -> Glance {
        let clock = DayClock()
        let day = clock.key(date)
        guard details else {
            return Glance(day: day, updated: date, recovery: 84, strain: 12.6, sleep: 92, target: 14.8,
                          stress: 1.2, bpm: nil, measured: nil, battery: 78, highScale: highScale,
                          clockDisplay: display, batteryAt: date)
        }
        let bpm = [69, 71, 70, 68, 68, 70, 68, 71, 74, 72, 73, 74, 77, 80, 79, 77, 79, 75, 72, 71,
                   69, 71, 68, 70, 67, 67, 65, 66, 63, 65, 67, 66, 68, 67, 69, 68, 72, 73, 71, 69,
                   71, 67, 68, 67, 65, 64, 66, 63, 64, 62, 63, 62, 65, 64, 64, 62, 63, 65, 63, 62]
        let stress = [1.6, 1.9, 0.8, 1.4, 1.1, 2.2, 1.8, 1.4, 0.9, 1.6, 2.4, 1.9, 1.3, 1.2]
        let pulse = bpm.enumerated().map { SignalPoint(date.addingTimeInterval(Double($0.offset - 59) * 60), Double($0.element)) }
        let history = stress.enumerated().map { SignalPoint(clock.shifted(date, by: $0.offset - 13), $0.element) }
        let note = WidgetAdvice(title: "Morning brief", text: "Check your recent training load before adding intensity.",
                                evidence: "Recovery 84%  ·  Sleep 92%", generatedAt: date.addingTimeInterval(-1800),
                                expiresAt: date.addingTimeInterval(7200))
        return Glance(day: day, updated: date, recovery: 84, strain: 12.6, sleep: 92, target: 14.8,
                      stress: 1.2, bpm: 62, measured: date, battery: 78, highScale: highScale, hrv: 72, resting: 51,
                      trace: pulse, history: history, sync: date, coach: note, clockDisplay: display, batteryAt: date,
                      sleepMinutes: 513, sessions: [
                        .init(id: UUID(), title: "Upper body", strength: true, minutes: 42),
                        .init(id: UUID(), title: "Pickleball", strength: false, minutes: 30)
                      ])
    }

    static func activity(_ kind: SessionKind, at date: Date, details: Bool,
                         metric: Bool, display: ClockDisplay) -> ActivitySnapshot? {
        let status: LiveStatus
        switch kind {
        case .heart:
            guard details else { return nil }
            let levels = [75, 76, 75, 73, 72, 73, 76, 77, 77, 76, 75, 75, 76, 78, 79, 78]
            let pulse = levels.enumerated().map {
                SignalPoint(date.addingTimeInterval(Double($0.offset - levels.count + 1) * 3), Double($0.element))
            }
            status = LiveStatus(title: "Heart rate", asOf: date, bpm: levels.last, measuredAt: date,
                                trace: pulse, clockDisplay: display)
        case .workout:
            status = LiveStatus(title: details ? "Running" : "Workout", elapsed: 1_793, asOf: date,
                                bpm: details ? 146 : nil, measuredAt: details ? date : nil,
                                metric: metric, distance: details ? 5_100 : nil)
        case .lift:
            status = LiveStatus(title: details ? "Upper body" : "Lift",
                                detail: details ? "Bench press · Set 2 of 3" : "",
                                elapsed: 392, asOf: date, restUntil: date.addingTimeInterval(85))
        case .sync:
            status = LiveStatus(title: "Syncing WHOOP", detail: "14 blocks saved", elapsed: 38, asOf: date)
        }
        return ActivitySnapshot(id: UUID(), kind: kind, state: status, isStale: false, now: date)
    }
}

struct SurfacePreview: View {
    let widgets: Bool
    let units: DisplayUnits
    let display: ClockDisplay
    @State private var details: Bool
    @State private var date = Date()

    init(widgets: Bool = false, preferences: Preferences) {
        self.widgets = widgets
        units = preferences.value.units
        display = preferences.clockDisplay
        let policy = preferences.value.live
        _details = State(initialValue: widgets ? policy.sharesWidgetVitals : policy.details)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ChoiceRow("Preview detail", options: [false, true], selection: $details) { value in
                    if widgets { return value ? "With vitals" : "Scores only" }
                    return value ? "With details" : "Hide details"
                }
                SettingsHint("Examples only. Your sharing settings stay the same.")
                if widgets { widgetExamples } else { lockScreen }
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .canvas()
        .navigationTitle(widgets ? "Widget preview" : "Live Activity preview")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder private var lockScreen: some View {
        ForEach([SessionKind.heart, .workout, .lift, .sync], id: \.self) { kind in
            if let snapshot = SurfaceExample.activity(kind, at: date, details: details,
                                                      metric: units.metric, display: display) {
                ActivityFace(context: snapshot, frozen: true)
                    .allowsHitTesting(false)
                    .overlay { outline }
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("preview." + kind.rawValue)
            }
        }
        SettingsHint(details
            ? "One activity appears at a time. During a workout, elapsed time and rest take priority."
            : "Heart rate is hidden. Workouts show timing without names, distance or exercise details.")
    }

    private var widgetExamples: some View {
        let sample = SurfaceExample.widget(at: date, details: details, highScale: units.strain100, display: display)
        return VStack(alignment: .leading, spacing: 16) {
            Text("Home Screen").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader)
            face(.today, data: sample)
            if details {
                face(.pulse, data: sample)
            }
            face(.stress, data: sample)
            Text("Lock Screen").font(.body.weight(.medium)).accessibilityAddTraits(.isHeader).sectionRule(16)
            HStack(spacing: 23) {
                GlanceFace(kind: .today, family: .accessoryCircular, data: sample, date: date)
                    .frame(width: 60, height: 60)
                GlanceFace(kind: .today, family: .accessoryRectangular, data: sample, date: date)
                    .frame(width: 162, height: 60)
            }
            .frame(maxWidth: .infinity)
            .allowsHitTesting(false)
            SettingsHint("Widgets show saved readings. Use Live Activities for a live heart rate.")
        }.frame(maxWidth: 380)
    }

    private func face(_ kind: GlanceKind, data: Glance) -> some View {
        GlanceFace(kind: kind, family: .systemMedium, data: data, date: date)
            .padding(15).frame(maxWidth: 380).frame(height: 160)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .allowsHitTesting(false)
            .overlay { outline }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("preview." + kind.rawValue)
    }

    private var outline: some View {
        RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Palette.divider, lineWidth: 1)
            .accessibilityHidden(true)
    }
}
