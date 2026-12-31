import SwiftUI
import NOOPLogic
import NOOPPipeline

struct HeartPanel: View {
    @Environment(Hub.self) private var hub
    let data: DailyOverview
    var detail = false
    @State private var hours: Int?
    @State private var choosingRange = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func showRange(_ show: Bool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { choosingRange = show }
    }

    private func rangeName(_ hours: Int) -> String {
        hours == 0 ? "Full day" : hours == 1 ? "1 hour" : "\(hours) hours"
    }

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
                Button { showRange(!choosingRange) } label: {
                    HStack(spacing: 5) {
                        Text(visible == 0 ? "Day" : "\(visible)h")
                        Image(systemName: "chevron.down").imageScale(.small)
                            .rotationEffect(.degrees(choosingRange ? 180 : 0))
                    }.font(.caption.weight(.medium)).foregroundStyle(choosingRange ? Palette.ink : Palette.soft)
                        .frame(minWidth: 45, minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityLabel(choosingRange ? "Close heart rate range" : "Heart rate range")
                    .accessibilityValue(rangeName(visible))
                    .accessibilityIdentifier("heart.range")
            }
            if choosingRange {
                HStack(spacing: 0) {
                    ForEach([1, 2, 6, 0], id: \.self) { length in
                        Button {
                            hours = length
                            showRange(false)
                        } label: {
                            Text(length == 0 ? "Day" : "\(length)h")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(length == visible ? Palette.ink : Palette.soft)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .overlay(alignment: .bottom) {
                                    if length == visible { Capsule().frame(width: 25, height: 2) }
                                }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(rangeName(length))
                        .accessibilityAddTraits(length == visible ? .isSelected : [])
                        .accessibilityIdentifier("heart.range.\(length)")
                    }
                }.padding(.bottom, 8).transition(.opacity)
                    .accessibilityAction(.escape) { showRange(false) }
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
        .onChange(of: hub.tab) { _, _ in choosingRange = false }
        .onChange(of: hub.panel) { _, _ in choosingRange = false }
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
                    .accessibilityHint(hub.dashboard.current ? "Open live heart rate" : "Open heart rate")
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
           detail ? hub.panel == .measure(.heartRate) :
              (hub.tab == .today && hub.panel == nil && (hub.wrist.tools.alwaysLive || !hub.historyEnabled || latest == nil)),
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
                if selected == nil && hub.dashboard.current && stamp <= Date() {
                    TimelineView(.periodic(from: stamp, by: 60)) { tick in
                        let minutes = max(0, Int(tick.date.timeIntervalSince(stamp) / 60))
                        if minutes == 0 {
                            Text("Just now")
                        } else if minutes < 60 {
                            Text("\(minutes) min ago").monospacedDigit()
                        } else {
                            Text(stamp, format: .dateTime.hour().minute()).monospacedDigit()
                        }
                    }
                } else {
                    Text(stamp, format: .dateTime.hour().minute()).monospacedDigit()
                }
            }
        }
        .font(.caption).foregroundStyle(Palette.soft)
        .accessibilityElement(children: .combine)
    }
}
