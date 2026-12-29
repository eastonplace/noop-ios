import SwiftUI
import NOOPLogic
import NOOPPipeline

struct SleepWeekPanel: View {
    @Environment(Hub.self) private var hub
    let session: SourceSession
    let page: DayPage
    @State private var result: SleepWeek?
    @State private var loaded: Int?
    @State private var failed = false

    var body: some View {
        let revision = hub.dashboard.revision
        VStack(alignment: .leading, spacing: 15) {
            if let result {
                if result.nights.filter({ $0.bed != nil }).count >= 2 {
                    SleepTiming(week: result).sectionRule()
                }
                if let debt = result.nights.last?.debt {
                    DebtReview(week: result, current: debt).sectionRule()
                }
            } else if failed {
                Button("Retry sleep history") { failed = false }.frame(minHeight: 44)
            }
        }
        .background {
            if loaded != revision && !failed {
                VisibleTask(tab: .sleep, id: revision) {
                    let date = hub.dashboard.day, clock = hub.clock
                    guard page.key == clock.key(date), !hub.changingSource else { return }
                    do {
                        let value = try await SleepWeek.load(session: session, page: page, ending: date, clock: clock)
                        guard !Task.isCancelled, hub.dashboard.revision == revision, hub.source?.token == session.token,
                              hub.source?.store === session.store, hub.dashboard.day == date, !hub.changingSource else { return }
                        result = value
                        loaded = revision
                    } catch {
                        guard !Task.isCancelled, hub.dashboard.revision == revision else { return }
                        result = nil
                        failed = true
                    }
                }
            }
        }
        .onChange(of: revision) { _, _ in failed = false }
    }
}

private struct SleepTiming: View {
    @Environment(Hub.self) private var hub
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let week: SleepWeek
    @State private var focus: String?

    private var selected: SleepWeek.Night? {
        week.nights.first { $0.id == focus && $0.bed != nil }
    }

    /// Use a fixed GMT date only to format an already-local wall time.
    private func stamp(_ minute: Double?) -> String {
        guard let minute else { return "—" }
        let time = Date(timeIntervalSince1970: minute.rounded() * 60)
        return time.formatted(Date.FormatStyle(date: .omitted, time: .shortened, timeZone: .gmt).showingTime(in: locale))
    }

    private func tick(_ hour: Int) -> String {
        let hour = (hour % 24 + 24) % 24
        if locale.hourCycle == .zeroToTwentyThree || locale.hourCycle == .oneToTwentyFour {
            return String(format: "%02d", hour)
        }
        return String(hour % 12 == 0 ? 12 : hour % 12) + (hour < 12 ? "a" : "p")
    }

    var body: some View {
        let slots = week.nights
        let low = Double(slots.compactMap(\.bed).min() ?? 0) / 60
        let high = Double(slots.compactMap(\.wake).max() ?? 8 * 60) / 60
        let step = max(1, Int(ceil((high - low + 1) / 4)))
        let first = Int(floor((high + low) / 2)) - 2 * step
        let span = 4 * step
        let lower = max(Int(ceil(high)) - span, min(first, Int(floor(low))))
        let active = selected
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Sleep consistency").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if active != nil {
                    Button("Average") { focus = nil }.font(.subheadline).frame(minHeight: 44)
                        .accessibilityIdentifier("sleep.week.reset")
                } else {
                    Text("7 nights").captionLabel().frame(minHeight: 44)
                }
            }
            if let night = active, let bed = night.bed, let wake = night.wake {
                FlexibleRow {
                    Stat(title: "Bedtime", value: stamp(Double(bed)))
                    Stat(title: "Wake time", value: stamp(Double(wake)))
                    Stat(title: "Asleep", value: Language.duration(minutes: night.asleep))
                }.accessibilityIdentifier("sleep.week.selection")
            } else if week.averageBed != nil {
                FlexibleRow {
                    Stat(title: "Avg bedtime", value: stamp(week.averageBed))
                    Stat(title: "Avg wake", value: stamp(week.averageWake))
                    Stat(title: "Avg asleep", value: Language.duration(minutes: week.averageAsleep))
                }
            } else {
                Text("Four recorded nights will show your average schedule.").captionLabel()
            }
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(0..<5) { i in
                        if i > 0 { Spacer(minLength: 0) }
                        Text(tick(lower + i * span / 4))
                    }
                }.font(.caption2.monospacedDigit()).foregroundStyle(Palette.faint)
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .padding(.leading, labelWidth).padding(.trailing, timeWidth).frame(height: 25).accessibilityHidden(true)
                ForEach(slots) { night in
                    row(night, lower: lower, span: span, active: active?.id == night.id)
                }
            }
            if let night = active {
                Button {
                    if night.id == hub.dashboard.page?.key { focus = nil }
                    else { hub.select(night.day) }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(night.day, format: .dateTime.weekday(.wide).month().day())
                                .font(.subheadline.weight(.medium))
                            Text(nightDetail(night)).captionLabel()
                        }
                        Spacer()
                        if night.id != hub.dashboard.page?.key { Text("View night").font(.footnote); Chev() }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("sleep.week.open")
            } else {
                Text("Bars show time in bed. Tap a night to inspect it.").captionLabel()
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("sleep.week")
    }

    private var labelWidth: CGFloat { type.isAccessibilitySize ? 64 : 44 }
    private var timeWidth: CGFloat { type.isAccessibilitySize ? 0 : 74 }

    private func nightDetail(_ night: SleepWeek.Night) -> String {
        let duration = Language.duration(minutes: night.inBed) + " in bed"
        guard let average = week.averageBed, let bed = night.bed else { return duration }
        let change = Double(bed) - average.rounded()
        if change == 0 { return duration + " · Usual bedtime" }
        return duration + " · Bedtime " + Language.duration(minutes: abs(change)) + (change < 0 ? " earlier" : " later")
    }

    private func row(_ night: SleepWeek.Night, lower: Int, span: Int, active: Bool) -> some View {
        let length = Language.duration(minutes: night.asleep)
        let latest = focus == nil && night.id == week.nights.last?.id
        let bright = latest || active
        let tint = bright ? Color.white : Palette.sleep
        let date = night.day.formatted(.dateTime.weekday(.abbreviated))
        return Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { focus = active ? nil : night.id }
        } label: {
            HStack(spacing: 0) {
                Text(date).font(.subheadline.weight(bright ? .semibold : .regular))
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(width: labelWidth, alignment: .leading)
                Canvas { context, size in
                    func x(_ minute: Double) -> CGFloat {
                        size.width * (minute / 60 - Double(lower)) / Double(span)
                    }
                    for i in 0...4 {
                        let position = size.width * CGFloat(i) / 4
                        let grid = CGRect(x: position, y: 0, width: 0.65, height: size.height)
                        context.fill(Path(grid), with: .color(Palette.divider))
                    }
                    if let bed = night.bed, let wake = night.wake {
                        let rect = CGRect(x: x(Double(bed)), y: size.height / 2 - 7,
                                          width: x(Double(wake)) - x(Double(bed)), height: 14)
                        context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(tint.opacity(bright ? 1 : 0.86)))
                    }
                    for value in [week.averageBed, week.averageWake].compactMap({ $0 }) {
                        var guide = Path()
                        guide.move(to: CGPoint(x: x(value), y: 0))
                        guide.addLine(to: CGPoint(x: x(value), y: size.height))
                        context.stroke(guide, with: .color(.white.opacity(0.56)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    }
                }.frame(height: 44)
                if timeWidth > 0 {
                    Text(length).font(.footnote.monospacedDigit())
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .frame(width: timeWidth, alignment: .trailing)
                }
            }.frame(minHeight: 44).foregroundStyle(bright ? Palette.ink : Palette.soft).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(night.bed == nil)
        .accessibilityIdentifier("sleep.week." + night.id)
        .accessibilityLabel(night.day.formatted(.dateTime.weekday(.wide).month().day()))
        .accessibilityValue(night.bed == nil ? "No times" :
            "\(stamp(night.bed.map(Double.init))) to \(stamp(night.wake.map(Double.init))), \(length) asleep")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct DebtReview: View {
    @Environment(Hub.self) private var hub
    let week: SleepWeek
    let current: Double

    var body: some View {
        let peak = max(1, week.nights.compactMap(\.debt).max() ?? 0)
        Button { hub.panel = .measure(.sleepDebt) } label: {
            FlexibleRow(spacing: 16) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("Sleep debt").font(.body.weight(.medium))
                        Chev()
                    }
                    Text(Language.duration(minutes: current)).numeric(27)
                    if let prior = week.nights.first, let debt = prior.debt {
                        let delta = current.rounded() - debt.rounded()
                        let when = prior.day.formatted(.dateTime.weekday(.wide))
                        Text(delta == 0 ? "Same as \(when)" : "\(Language.duration(minutes: abs(delta))) \(delta > 0 ? "more" : "less") than \(when)")
                            .captionLabel()
                    } else {
                        Text("Recorded sleep debt").captionLabel()
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                HStack(alignment: .bottom, spacing: 6) {
                    ForEach(week.nights) { night in
                        let latest = night.id == week.nights.last?.id
                        VStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(latest ? Palette.sleep : Palette.soft.opacity(0.43))
                                .frame(height: max(1, (night.debt ?? 0) / peak * 44))
                                .opacity(night.debt == nil ? 0 : 1)
                            Text(night.day, format: .dateTime.weekday(.narrow)).font(.caption2)
                                .foregroundStyle(latest ? Palette.ink : Palette.soft)
                        }.frame(maxWidth: .infinity)
                    }
                }.frame(maxWidth: .infinity).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("sleep.week.debt")
    }
}
