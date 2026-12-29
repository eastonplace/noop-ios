import NOOPLogic
import SwiftUI
import WidgetKit

extension GlanceKind {
    func url(for data: Glance?, family: WidgetFamily, state: GlanceState = .normal, date: Date? = nil) -> URL? {
        if state == .preview { return nil }
        if state == .setup || (self == .pulse && data != nil && data?.history == nil && data?.trace == nil) {
            return URL(string: "noop://widgets")
        }
        if self == .pulse, let data, data.pulse(at: date ?? data.updated) == nil {
            return URL(string: "noop://device")
        }
        if data == nil && self != .coach { return URL(string: "noop://device") }
        if (self == .today && family == .accessoryCircular && data?.recovery == nil)
            || (self == .strain && data?.strain == nil) {
            return URL(string: "noop://today")
        }
        return switch self {
        case .today: URL(string: family == .accessoryCircular ? "noop://trends/recovery" : "noop://today")
        case .strain: URL(string: "noop://trends/strain")
        case .stress: URL(string: "noop://trends/stress")
        case .coach: URL(string: "noop://coach")
        case .pulse: URL(string: "noop://heart")
        }
    }
}

enum GlanceState: Sendable { case normal, setup, preview }

/// The extension and simulator gallery share every layout, including the Lock Screen.
struct GlanceFace: View {
    let kind: GlanceKind
    let family: WidgetFamily
    let data: Glance?
    let date: Date
    let standBy: Bool
    let state: GlanceState

    init(kind: GlanceKind, family: WidgetFamily, data: Glance?, date: Date,
         standBy: Bool = false, state: GlanceState = .normal) {
        self.kind = kind
        self.family = family
        self.data = state == .normal ? data : nil
        self.date = date
        self.standBy = standBy
        self.state = state
    }

    @Environment(\.locale) private var locale
    private var preview: Bool { state == .preview }
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.redactionReasons) private var redaction

    private var units: DisplayUnits { DisplayUnits(strain100: data?.highScale == true) }
    private var small: Bool { family == .systemSmall }
    private var large: Bool { family == .systemLarge }
    private var privateVitals: Bool { data?.history == nil && data?.trace == nil }
    private var pulse: SignalPoint? { privateVitals ? nil : data?.pulse(at: date) }

    var body: some View {
        Group {
            if redaction.contains(.privacy) {
                Image(systemName: "lock.fill").accessibilityLabel("Readings hidden")
            } else {
                switch family {
                case .accessoryCircular:
                    dial(kind == .strain ? .strain : .recovery, compact: true)
                case .accessoryInline where state == .setup:
                    Text("Set up NOOP widgets")
                case .accessoryInline:
                    Text("Recovery \(units.value(data?.recovery, .recovery, units: true)) · Strain \(units.value(data?.strain, .strain))")
                case .accessoryRectangular:
                    HStack(spacing: 5) {
                        dial(.sleep, compact: true)
                        dial(.recovery, compact: true)
                        dial(.strain, compact: true)
                    }
                default:
                    switch kind {
                    case .today, .strain:
                        if small { smallToday }
                        else {
                            GeometryReader { proxy in
                                if family == .systemMedium, kind == .today, let data {
                                    recoveryOverview(data, size: proxy.size)
                                } else { today(in: proxy.size) }
                            }
                        }
                    case _ where state == .setup:
                        message("Set up widgets", "Tap to choose what to share from NOOP.")
                    case .stress: stress
                    case .coach: coach
                    case .pulse: heart
                    }
                }
            }
        }
        .foregroundStyle(Tint.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .lineLimit(1)
        .minimumScaleFactor(0.76)
        .environment(\.locale, (data?.clockDisplay ?? .system).locale(locale))
    }

    private func dial(_ key: Measure, compact: Bool = false) -> some View {
        let score = key == .strain ? data?.strain : key == .sleep ? data?.sleep : RecoveryBand.percent(data?.recovery).map(Double.init)
        let ink: Color = if compact || mode != .fullColor { Tint.ink }
        else if key == .recovery { Tint.recovery(score) }
        else if key == .sleep { Tint.sleep }
        else { Color(red: 0, green: 0.62, blue: 1) }
        return WidgetDial(key: key, score: score, units: units, ink: ink, compact: compact)
    }

    private var smallToday: some View {
        VStack(spacing: 5) {
            dial(.recovery)
            if data == nil && !preview {
                Text(state == .setup ? "Set up widgets" : "Open NOOP").font(.caption.weight(.medium)).opacity(0.72)
            } else if !standBy && type <= .xLarge {
                HStack(spacing: 6) {
                    secondaryScore(.sleep, data?.sleep)
                    Rectangle().fill(.white.opacity(0.28)).frame(width: 1, height: 13)
                    secondaryScore(.strain, data?.strain)
                }
                .font(.subheadline.weight(.medium)).monospacedDigit()
            }
        }
    }

    private func secondaryScore(_ key: Measure, _ value: Double?) -> some View {
        HStack(spacing: 4) {
            Image(systemName: key.symbol).font(.caption.weight(.medium)).widgetAccentable()
            Text(units.value(value, key, units: key == .sleep)).layoutPriority(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(key.label), \(units.value(value, key, units: true))")
    }

    /// Missing scores should lead to Today, where sharing and sync are recoverable.
    @ViewBuilder private func route(_ path: String, available: Bool = true, @ViewBuilder label: () -> some View) -> some View {
        #if NOOP_WIDGET
        if available, data != nil, let destination = URL(string: "noop://\(path)") {
            Link(destination: destination, label: label).buttonStyle(.plain)
        } else { label() }
        #else
        label()
        #endif
    }

    private func recoveryOverview(_ sample: Glance, size: CGSize) -> some View {
        let width = min(size.width * 0.34, size.height * 0.77)
        let score = RecoveryBand.percent(sample.recovery).map(Double.init)
        let color = mode == .fullColor ? Tint.recovery(score) : Tint.ink
        let sessions = privateVitals ? [] : (sample.sessions ?? [])
        return HStack(spacing: size.width * 0.065) {
            route("trends/recovery", available: score != nil) {
                VStack(spacing: 0) {
                    ScoreDial(metric: .recovery, value: score, units: units, size: width,
                              color: color, recoveryLabel: true)
                    Spacer(minLength: 1)
                    if !privateVitals {
                        HStack(alignment: .firstTextBaseline, spacing: 4) {
                            Text("HRV").font(.caption.weight(.medium))
                            Text(units.value(sample.hrv, .hrv)).font(.body.weight(.medium))
                            if sample.hrv != nil { Text("ms").font(.caption).foregroundStyle(Tint.muted) }
                        }
                    } else {
                        Text(date, format: .dateTime.month(.abbreviated).day()).font(.caption)
                    }
                }
                .frame(width: width)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Recovery \(units.value(score, .recovery)), \(!privateVitals ? "HRV " + units.value(sample.hrv, .hrv, units: true) : "")")
            }
            VStack(spacing: 0) {
                route("sleep", available: sample.sleep != nil) {
                    scoreRow(.sleep, sample.sleep, detail: privateVitals ? nil : sample.sleepMinutes.map { Language.duration(minutes: $0) },
                             fraction: sample.sleep.map { $0 / 100 })
                }
                route("trends/strain", available: sample.strain != nil) {
                    let target = sample.target.flatMap { $0 > 0 ? $0 : nil }
                    scoreRow(.strain, sample.strain, detail: target.map { (size.width < 290 ? "Goal " : "Target ") + units.value($0, .strain) },
                             fraction: target.flatMap { goal in sample.strain.map { $0 / goal } })
                }
                ForEach(sessions.prefix(2)) { item in
                    route("workout/\(item.id.uuidString)") {
                        HStack(spacing: 6) {
                            SportArtwork(sport: item.strength ? "Strength" : item.title, dimension: min(22, size.height * 0.16), routine: item.title)
                            Text(item.title).font(.caption.weight(.medium)).truncationMode(.tail)
                            Spacer(minLength: 1)
                            Text("\(item.minutes) min").font(.caption).foregroundStyle(Tint.muted).layoutPriority(1)
                        }
                        .frame(height: size.height * 0.195).contentShape(Rectangle())
                        .accessibilityElement(children: .combine)
                    }
                }
                if sessions.count < 2 {
                    HStack(spacing: 5) {
                        if sample.recovery == nil && sample.sleep == nil { Text("Sleep pending") }
                        else {
                            Image(systemName: "arrow.clockwise").accessibilityLabel("Updated")
                            Text(sample.updated, style: .time)
                        }
                        Spacer(minLength: 1)
                        if let level = sample.bandLevel(at: date) {
                            ChargeLevel(level: level).frame(width: 16, height: 8)
                            Text("\(level)%")
                        }
                    }.font(.caption2).foregroundStyle(Tint.muted).frame(height: size.height * 0.195)
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func scoreRow(_ key: Measure, _ value: Double?, detail: String?, fraction: Double?) -> some View {
        let sleep = key == .sleep
        let color = sleep || mode != .fullColor ? Tint.ink : Color(red: 0, green: 0.62, blue: 1)
        return VStack(spacing: 4) {
            HStack(spacing: 4) {
                Image(systemName: sleep ? "moon.fill" : "bolt.fill").font(.caption2).foregroundStyle(color)
                Text(key.label).font(.footnote.weight(.medium)).layoutPriority(1)
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundStyle(Tint.muted)
                        .minimumScaleFactor(0.8).allowsTightening(true)
                }
                Spacer(minLength: 0)
                Text(units.value(value, key)).font(.title2).monospacedDigit().layoutPriority(1)
            }
            GeometryReader { box in
                Capsule().fill(.white.opacity(0.16))
                if let fraction {
                    Capsule().fill(color).frame(width: box.size.width * min(1, max(0, fraction))).widgetAccentable()
                }
            }.frame(height: 3.4)
        }.frame(maxHeight: .infinity).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func today(in size: CGSize) -> some View {
        let tight = size.width < 285 || type > .xLarge
        let spacing: CGFloat = large ? (tight ? 7 : 13) : (tight ? 3 : 6)
        return VStack(spacing: spacing) {
            HStack(spacing: 7) {
                Text(date, format: .dateTime.weekday(tight ? .abbreviated : .wide).month(.abbreviated).day())
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 2)
                if let data {
                    Text(data.updated, style: .time).opacity(0.7).accessibilityLabel("Updated \(data.updated, style: .time)")
                    if !(large && privateVitals), let battery = data.bandLevel(at: date) {
                        HStack(spacing: 3) {
                            ChargeLevel(level: battery).frame(width: 19, height: 9)
                            Text("\(battery)%")
                        }.accessibilityElement(children: .ignore).accessibilityLabel("Band battery \(battery) percent")
                    }
                } else if !large && !preview {
                    Text(state == .setup ? "Set up widgets" : "Open NOOP to sync").opacity(0.72)
                }
            }
            .font(.caption.weight(.medium))
            HStack(spacing: tight ? 6 : 10) {
                route("sleep", available: data?.sleep != nil) { dial(.sleep) }
                route("trends/recovery", available: data?.recovery != nil) { dial(.recovery) }
                route("trends/strain", available: data?.strain != nil) { dial(.strain) }
            }
            .frame(maxHeight: large ? min(111, size.height * 0.345) : .infinity)
            if large {
                hairline
                if let target = data?.target, target > 0, let strain = data?.strain {
                    route("trends/strain") { strainProgress(strain, target) }
                }
                if privateVitals {
                    Spacer(minLength: 0)
                    if let data {
                        route("trends/stress") {
                            VStack(spacing: 7) {
                                HStack {
                                    Text("Daily stress")
                                    Spacer(minLength: 4)
                                    Text("\(units.value(data.stress, .stress)) / 3").monospacedDigit()
                                }.font(.subheadline.weight(.medium))
                                stressScale
                            }
                        }
                        Spacer(minLength: 0)
                        hairline
                        route("device") {
                            HStack {
                                if let level = data.bandLevel(at: date) { Text("Band \(level)%") }
                                Spacer(minLength: 4)
                                if let sync = data.sync {
                                    Text("Synced \(sync, style: .relative) ago").opacity(0.74)
                                } else { Text("Waiting for sync").opacity(0.74) }
                            }.font(.subheadline.weight(.medium))
                        }
                    } else {
                        if preview {
                            message("Daily overview", "Strain target, recent heart rate and daily stress.")
                        } else {
                            message(state == .setup ? "Set up widgets" : "Waiting for scores",
                                    state == .setup ? "Tap to choose what to share from NOOP." : "Open NOOP to sync your band.")
                        }
                        Spacer(minLength: 0)
                    }
                } else {
                    if let pulse {
                        route("heart") {
                            HStack(spacing: 14) {
                                VStack(alignment: .leading, spacing: 3) {
                                    pulseValue(pulse, size: 26)
                                    Text(pulse.at, style: .time).font(.caption).opacity(0.72)
                                }
                                pulseGraph
                            }
                        }
                    } else {
                        Spacer(minLength: 0)
                        route("trends/stress") { stressGraph }
                    }
                    hairline
                    HStack(spacing: 10) {
                        vital(.hrv, data?.hrv)
                        vital(.restingHR, data?.resting)
                        if type <= .xLarge { vital(.stress, data?.stress) }
                    }
                }
            }
        }
    }

    private var hairline: some View { Rectangle().fill(.white.opacity(0.24)).frame(height: 0.5) }

    private func vital(_ key: Measure, _ value: Double?) -> some View {
        route("trends/\(key.rawValue)", available: value != nil) {
            VStack(alignment: .leading, spacing: 3) {
                Text(key.label).font(.caption.weight(.medium)).opacity(0.72)
                Text(units.value(value, key, units: true)).font(.body.weight(.medium)).monospacedDigit()
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
        }
    }

    private func strainProgress(_ strain: Double, _ target: Double) -> some View {
        VStack(spacing: 7) {
            HStack {
                Text("Strain target")
                Spacer(minLength: 2)
                Text("\(units.value(strain, .strain)) / \(units.value(target, .strain))").monospacedDigit()
            }.font(.subheadline.weight(.medium))
            GeometryReader { proxy in
                Capsule().fill(.white.opacity(0.19))
                    .overlay(alignment: .leading) {
                        Capsule().fill(Tint.ink).widgetAccentable()
                            .frame(width: proxy.size.width * min(1, max(0, strain / target)))
                    }
            }.frame(height: 5)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Strain \(units.value(strain, .strain)) of \(units.value(target, .strain))")
    }

    private func heading(_ title: String, _ symbol: String, at stamp: Date? = nil) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).widgetAccentable().accessibilityHidden(true)
            Text(title)
            Spacer(minLength: 0)
            if let stamp { Text(stamp, style: .time).font(.caption).opacity(0.72) }
        }.font(.subheadline.weight(.medium))
    }

    private func message(_ title: String, _ hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.body.weight(.medium))
            Text(hint).font(.caption).opacity(0.78).lineLimit(3)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var heart: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Heart rate", "heart.fill", at: small ? nil : pulse?.at)
            Spacer(minLength: 0)
            if let pulse {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        pulseValue(pulse, size: standBy ? 54 : small ? 36 : 43)
                        if small { Text(pulse.at, style: .time).font(.caption).opacity(0.76) }
                    }
                    if !small {
                        Spacer(minLength: 0)
                        pulseGraph
                    }
                }
                if small && !standBy { pulseGraph }
                else { Spacer(minLength: 0) }
            } else {
                if preview { message("— bpm", "Most recent reading and one-hour trend") }
                else if data == nil { message("No readings", "Open NOOP to sync.") }
                else if privateVitals { message("Vitals hidden", "Tap to manage widget sharing.") }
                else { message("No recent pulse", "Tap to check your connection.") }
                Spacer(minLength: 0)
            }
        }
    }

    private func pulseValue(_ point: SignalPoint, size: CGFloat) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(units.value(point.value, .heartRate)).font(.system(size: size, weight: .medium))
                .monospacedDigit().contentTransition(.numericText())
            Text("bpm").font(.caption.weight(.medium)).opacity(0.76)
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(units.value(point.value, .heartRate)) beats per minute")
    }

    @ViewBuilder private var pulseGraph: some View {
        let points = data?.recentTrace(at: date) ?? []
        if points.count > 1, let low = points.min(by: { $0.value < $1.value }),
           let high = points.max(by: { $0.value < $1.value }) {
            VStack(spacing: 5) {
                MiniTrace(points: points, gap: 180, color: Tint.ink).widgetAccentable()
                if family == .systemMedium {
                    HStack {
                        Text("Low \(units.value(low.value, .heartRate))")
                        Spacer(minLength: 4)
                        Text("High \(units.value(high.value, .heartRate))")
                    }.font(.caption.weight(.medium)).opacity(0.76)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Last hour, low \(units.value(low.value, .heartRate)), high \(units.value(high.value, .heartRate)) beats per minute")
        } else {
            Text("Waiting for trend").font(.caption).opacity(0.72)
        }
    }

    private var stress: some View {
        VStack(alignment: .leading, spacing: 6) {
            heading("Stress", "waveform.path", at: small ? nil : data?.updated)
            Spacer(minLength: 0)
            if preview { message("— / 3", "Daily average and two-week trend") }
            else if data == nil { message("No readings", "Open NOOP to sync.") }
            else {
                HStack(spacing: 20) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(units.value(data?.stress, .stress)).font(.system(size: standBy ? 52 : small && type > .xLarge ? 32 : 40, weight: .medium))
                            .monospacedDigit().contentTransition(.numericText())
                        Text("/ 3").font(.subheadline).opacity(0.72)
                    }
                    if !small { stressGraph }
                }
                if small && !standBy { stressGraph }
            }
            if data == nil || !small || standBy { Spacer(minLength: 0) }
        }
    }

    private var stressScale: some View {
        GeometryReader { proxy in
            let fraction = min(1, max(0, (data?.stress ?? 0) / 3))
            HStack(spacing: 4) {
                ForEach(0..<3) { _ in Capsule().fill(.white.opacity(0.27)) }
            }
            .overlay(alignment: .leading) {
                if data?.stress != nil {
                    Circle().fill(.white).frame(width: 10, height: 10)
                        .offset(x: (proxy.size.width - 10) * fraction)
                }
            }
        }.frame(height: 5).accessibilityHidden(true)
    }

    @ViewBuilder private var stressGraph: some View {
        if privateVitals {
            VStack(spacing: 8) {
                stressScale
                HStack {
                    Text("0")
                    Spacer()
                    Text("3")
                }.font(.caption2).opacity(0.72)
            }
        } else {
            let window = StressWindow(history: data?.history ?? [], today: date)
            if let summary = window.summary {
                let bars = StressHistory(values: window.values).frame(maxHeight: 60)
                ViewThatFits(in: .vertical) {
                    VStack(spacing: 4) {
                        bars.frame(idealHeight: small && type <= .xLarge ? 18 : 24)
                        HStack {
                            Text(small ? "14 days" : "Daily stress · 14 days")
                            Spacer(minLength: 2)
                            Text("Today")
                        }.font(.caption2.weight(.medium)).opacity(0.76)
                    }
                    bars
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(summary)
            } else {
                Text("No recent trend").font(.caption).opacity(0.72)
            }
        }
    }

    private var coach: some View {
        let advice = data?.advice(at: date)
        return VStack(alignment: .leading, spacing: 5) {
            heading("Coach", "text.bubble.fill", at: small ? nil : advice?.generatedAt ?? data?.updated)
            Spacer(minLength: 0)
            if let advice {
                if type <= .xLarge {
                    Text(advice.title).font(.body.weight(.medium)).lineLimit(small ? 2 : 1)
                }
                Text(advice.text).font(type > .xLarge ? .footnote : .subheadline)
                    .lineLimit(small ? 5 : 3).opacity(0.86).layoutPriority(1)
                if !small && !advice.evidence.isEmpty && type <= .xLarge {
                    Spacer(minLength: 0)
                    Text(advice.evidence).font(.caption).opacity(0.7)
                }
            } else if let brief = data?.brief {
                Text(brief).font(small ? .subheadline.weight(.medium) : .title3.weight(.medium)).lineLimit(small ? 5 : 3)
            } else {
                message("Daily brief", preview ? "Training targets and daily scores" : "Open Coach to review today’s readings.")
            }
        }
    }
}

private struct WidgetDial: View {
    let key: Measure
    let score: Double?
    let units: DisplayUnits
    let ink: Color
    let compact: Bool

    var body: some View {
        VStack(spacing: 3) {
            GeometryReader { proxy in
                let side = min(proxy.size.width, proxy.size.height)
                ScoreDial(metric: key, value: score, units: units, size: side, color: ink, compactLabel: compact)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            if !compact {
                Text(key.label).font(.caption.weight(.medium)).dynamicTypeSize(...DynamicTypeSize.xLarge).opacity(0.85)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(key.label), \(units.value(score, key, units: true))")
    }
}

/// Use calendar-day slots. Missing days stay blank even across daylight-saving changes.
/// The spoken range and the bars use the same calendar days. A gap isn't a zero.
struct StressWindow {
    let values: [Double?]

    init(history: [SignalPoint], today: Date) {
        let clock = DayClock()
        let end = clock.start(of: today)
        var values = [Double?](repeating: nil, count: 14)
        for point in history.suffix(14) where (0...3).contains(point.value) {
            let start = clock.start(of: point.at)
            if let days = clock.calendar.dateComponents([.day], from: start, to: end).day, (0..<14).contains(days) {
                values[13 - days] = point.value
            }
        }
        self.values = values
    }

    var summary: String? {
        let readings = values.compactMap { $0 }
        guard let low = readings.min(), let high = readings.max() else { return nil }
        let units = DisplayUnits()
        let range = low == high ? units.value(low, .stress) : "\(units.value(low, .stress)) to \(units.value(high, .stress))"
        return "Daily stress, \(range) out of 3. Measured on \(readings.count) of 14 days."
    }
}

private struct StressHistory: View {
    let values: [Double?]

    var body: some View {
        GeometryReader { proxy in
            HStack(alignment: .bottom, spacing: proxy.size.width * 0.026) {
                ForEach(values.indices, id: \.self) { index in
                    let entry = values[index]
                    Capsule().fill(.white.opacity(entry == nil ? 0 : index == 13 ? 1 : 0.55))
                        .frame(height: max(2, proxy.size.height * min(1, max(0, (entry ?? 0) / 3))))
                        .widgetAccentable(index == 13)
                }
            }.frame(height: proxy.size.height, alignment: .bottom)
        }
    }
}
