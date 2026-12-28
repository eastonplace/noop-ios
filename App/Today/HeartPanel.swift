import SwiftUI
import NOOPLogic
import NOOPPipeline

struct HeartPanel: View {
    @Environment(Hub.self) private var hub
    let data: DailyOverview
    var detail = false
    @State private var hours: Int?

    var body: some View {
        let start = hub.dashboard.day
        let end = hub.dashboard.current ? max(start.addingTimeInterval(60), Date()) : hub.clock.shifted(start, by: 1)
        let visible = hours ?? (hub.dashboard.current && !detail ? 2 : 0)
        let left = visible == 0 ? start : max(start, end.addingTimeInterval(-Double(visible) * 3600))
        let pulse = visible == 0 ? data.pulse : data.pulse.since(left)
        VStack(alignment: .leading, spacing: detail ? 4 : 0) {
            HStack {
                if detail {
                    SurfaceTitle("Heart rate")
                } else {
                    Button { hub.panel = .measure(.heartRate) } label: {
                        HStack(spacing: 8) {
                            Text("Heart rate").font(.body.weight(.medium))
                            Chev()
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("today.heartRate")
                }
                Spacer()
                Menu {
                    Picker("Heart rate range", selection: Binding(get: { visible }, set: { hours = $0 })) {
                        Text("Full day").tag(0)
                        Text("6 hours").tag(6)
                        Text("2 hours").tag(2)
                        Text("1 hour").tag(1)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(visible == 0 ? "Day" : "\(visible)h")
                        Image(systemName: "chevron.down").imageScale(.small)
                    }.font(.caption.weight(.medium)).foregroundStyle(Palette.soft)
                        .frame(minWidth: 45, minHeight: 44).contentShape(Rectangle())
                }.accessibilityLabel("Heart rate range")
                    .accessibilityValue(visible == 0 ? "Full day" : visible == 1 ? "1 hour" : "\(visible) hours")
                    .accessibilityIdentifier("heart.range")
            }
            if pulse.series.isEmpty {
                if hub.dashboard.current && hub.wrist.connected {
                    HeartValue(selected: nil, latest: nil, detail: detail)
                }
                if !data.pulse.series.isEmpty {
                    Button { hours = 0 } label: {
                        Text("Show the full day").font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                    Text("No synced readings in this range.").font(.caption).foregroundStyle(Palette.soft)
                } else {
                    Text("Wear your WHOOP and sync to see your heart rate chart.")
                        .font(.subheadline).foregroundStyle(Palette.soft).padding(.vertical, 9)
                }
            } else {
                HeartChart(pulse: pulse, span: left...end, detail: detail)
                    .id(visible)
            }
        }
        .sectionRule(detail ? 5 : 2)
    }
}

private struct HeartChart: View {
    @Environment(Hub.self) private var hub
    let pulse: PulseOverview
    let span: ClosedRange<Date>
    let detail: Bool
    @State private var cursor: SignalPoint?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let inline = !detail && type <= .large
        let reading = HeartValue(selected: pulse.series.retained(cursor),
                                 latest: pulse.series.last, detail: detail)
        VStack(alignment: .leading, spacing: detail ? 9 : 6) {
            if detail {
                reading
            } else {
                HStack(spacing: 12) {
                    Button { hub.panel = .measure(.heartRate) } label: {
                        reading.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Open heart rate")
                    .accessibilityIdentifier("today.heartReading")
                    if inline { statistics(stacked: true) }
                }
            }
            SignalPlot(metric: .heartRate, data: pulse.series, span: span, height: detail ? 178 : 110,
                       hourly: true, tickCount: 4, selection: $cursor)
            if !inline { statistics(stacked: false).padding(.top, 3) }
        }
    }

    private func statistics(stacked: Bool) -> some View {
        let low = hub.units.value(pulse.minimum, .heartRate)
        let mean = hub.units.value(pulse.mean, .heartRate)
        let high = hub.units.value(pulse.maximum, .heartRate)
        return FlexibleRow(spacing: 14) {
            number(low, "Low", stacked: stacked)
            number(mean, "Avg", stacked: stacked)
            number(high, "Peak", stacked: stacked)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "Low \(low), average \(mean), peak \(high) beats per minute"))
    }

    private func number(_ value: String, _ title: String, stacked: Bool) -> some View {
        let layout = stacked ? AnyLayout(VStackLayout(spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 4))
        return layout {
            Text(verbatim: value).font(.subheadline.weight(.medium)).monospacedDigit()
            Text(title).font(.caption).foregroundStyle(Palette.soft)
        }
        .frame(minWidth: stacked ? 34 : nil)
        .lineLimit(1).minimumScaleFactor(0.82)
    }
}

private struct HeartValue: View {
    @Environment(Hub.self) private var hub
    @Environment(\.dynamicTypeSize) private var type
    let selected: SignalPoint?
    let latest: SignalPoint?
    let detail: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if selected == nil, hub.wrist.connected, hub.dashboard.current, hub.foreground, !hub.training.isPresented,
           detail ? hub.panel == .measure(.heartRate) : (hub.tab == .today && hub.panel == nil),
           let expiry = hub.wrist.heart.expiresAt, expiry > Date() {
            // Observation updates on arrival. The single tick only retires a
            // silent feed. A previous timeline tick can predate the new BPM.
            TimelineView(.explicit([expiry])) { _ in
                if let active = hub.wrist.heart.bpm(at: Date()) {
                    value(Double(active), live: true)
                } else if let latest {
                    value(latest.value, live: false)
                }
            }
        } else if let point = selected ?? latest {
            value(point.value, live: false)
        }
    }
    private func value(_ bpm: Double, live: Bool) -> some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 3))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 7))
        return layout {
            Reading(metric: .heartRate, value: bpm, size: 38)
                .contentTransition(live && !reduceMotion ? .numericText(value: bpm) : .identity)
                .animation(live && !reduceMotion ? .easeOut(duration: 0.16) : nil, value: bpm)
            if live {
                HStack(spacing: 5) {
                    Circle().fill(Palette.coral).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text("Live").foregroundStyle(Palette.ink)
                }
            } else if let stamp = (selected ?? latest)?.at {
                Text(stamp, format: .dateTime.hour().minute())
                    .lineLimit(1).monospacedDigit().fixedSize(horizontal: true, vertical: false)
            }
        }
        .font(.caption).foregroundStyle(Palette.soft)
        .accessibilityElement(children: .combine)
    }
}
