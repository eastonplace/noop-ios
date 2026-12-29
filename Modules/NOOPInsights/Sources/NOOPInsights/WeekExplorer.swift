#if os(iOS)
import SwiftUI
import NOOPLogic

struct WeekExplorer: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @ScaledMetric(relativeTo: .largeTitle) private var scoreSize: CGFloat = 41
    @State private var chosen: Measure?
    @State private var focus: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var type

    private var pair: WeekPair {
        let field = chosen ?? data.pairs.first(where: { $0.mean != nil })?.field ?? .recovery
        return data.pairs.first(where: { $0.field == field }) ?? WeekPair(field: field, week: [], prior: [])
    }

    var body: some View {
        let selected = pair
        let field = selected.field
        let week = Array(data.days.suffix(7))
        let prior = data.days.dropLast(7).suffix(7)
        let active = week.first { $0.id == focus }
        let previous = active.flatMap { earlier($0, in: prior) }
        let top = field == .recovery ? 100 : field == .strain ? 21 : max(1, (selected.week + selected.prior).max() ?? 1)
        VStack(alignment: .leading, spacing: 10) {
            ViewThatFits(in: .horizontal) {
                HStack { metricMenu(field); Spacer(); review(field) }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading) { metricMenu(field); review(field) }
            }
            if selected.mean != nil || !selected.prior.isEmpty {
                summary(selected, active, previous)
                HStack(alignment: .bottom, spacing: 0) {
                    ForEach(week) { day in
                        column(day, prior: earlier(day, in: prior), field: field, top: top)
                    }
                }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: field)
                if let active {
                    dayContext(active, selected: field)
                    Button { focus = nil } label: {
                        Label("Show weekly averages", systemImage: "arrow.uturn.backward")
                            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                    }.accessibilityIdentifier("insights.reset")
                } else {
                    HStack {
                        if selected.week.count == 7, field == .recovery {
                            let high = selected.week.filter { RecoveryBand($0) == .high }.count
                            Text("High recovery on \(high) of 7 days")
                        } else {
                            Text("\(selected.week.count) of 7 days recorded")
                        }
                        Spacer()
                        Text("Tap a day to compare")
                    }.font(.footnote).foregroundStyle(Ink.muted).frame(minHeight: 44)
                }
            } else {
                Text("No \(field.label.lowercased()) readings in these two weeks. Try another measure or sync your WHOOP.").note()
            }
        }
        .padding(.bottom, 6).overlay(alignment: .bottom) { InsightRule() }
    }

    private func dayContext(_ day: InsightDay, selected: Measure) -> some View {
        let fields: [Measure] = [.recovery, .sleepMinutes, .strain, .hrv, .restingHR, .steps]
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(spacing: 12))
            : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            ForEach(fields.filter { $0 != selected && day.value($0) != nil }.prefix(3)) { metric in
                Button { chosen = metric } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 4) {
                            Text(metric.label)
                            Image(systemName: "chevron.right").font(.caption2)
                        }.font(.footnote).foregroundStyle(Ink.muted)
                        Text(units.value(day.value(metric), metric, units: true))
                            .figure(.body).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .accessibilityHint("Compare this measure for the selected day")
                .accessibilityIdentifier("insights.context." + metric.rawValue)
            }
        }
        .padding(.top, 10).overlay(alignment: .top) { InsightRule() }
    }

    private func earlier(_ day: InsightDay, in prior: ArraySlice<InsightDay>) -> InsightDay? {
        let key = data.clock.key(data.clock.shifted(day.date, by: -7))
        return prior.first { $0.id == key }
    }

    private func metricMenu(_ field: Measure) -> some View {
        NOOPMenu("Weekly measure") {
            ForEach(data.pairs) { item in
                NOOPOption(item.field.label, selected: item.field == field) { chosen = item.field }
            }
        } label: {
            HStack(spacing: 7) {
                Text(field.label).font(.title3.weight(.medium))
                Image(systemName: "chevron.down").font(.caption.weight(.medium)).foregroundStyle(Ink.muted)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.accessibilityIdentifier("insights.metric")
    }

    private func review(_ field: Measure) -> some View {
        NavigationLink {
            WeeklyView(data: data, units: units, field: field).plainBackButton()
        } label: {
            HStack(spacing: 6) {
                Text("Weekly review")
                Image(systemName: "chevron.right").font(.caption)
            }.font(.subheadline.weight(.medium)).foregroundStyle(Ink.muted).frame(minHeight: 44)
        }.accessibilityIdentifier("insights.review")
    }

    private func summary(_ pair: WeekPair, _ active: InsightDay?, _ earlier: InsightDay?) -> some View {
        let current = active == nil ? pair.mean : active?.value(pair.field)
        let last = active == nil ? (pair.prior.isEmpty ? nil : pair.prior.reduce(0,+) / Double(pair.prior.count))
            : earlier?.value(pair.field)
        let delta = active == nil ? pair.change : current.flatMap { c in last.map { c - $0 } }
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: 10))
        return layout {
            VStack(alignment: .leading, spacing: 4) {
                if let active {
                    Text(active.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day()).note()
                } else {
                    Text("Avg · \(data.clock.shifted(data.current.date, by: -6), format: .dateTime.month(.abbreviated).day()) – \(data.current.date, format: .dateTime.month(.abbreviated).day())").note()
                }
                Text(units.value(current, pair.field, units: true))
                    .font(.system(size: scoreSize, weight: .regular)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .accessibilityIdentifier("insights.value")
            }
            if !type.isAccessibilitySize { Spacer(minLength: 0) }
            VStack(alignment: type.isAccessibilitySize ? .leading : .trailing, spacing: 5) {
                if let delta {
                    Text(pair.field == .recovery ? number(delta, delta == delta.rounded() ? 0 : 1, signed: true) + " pts"
                         : units.value(delta, pair.field, signed: true, units: true))
                        .font(.body.monospacedDigit().weight(.medium))
                        .foregroundStyle(color(pair.field, current))
                } else {
                    Text(active == nil ? "Need 4 days per week" : "No comparison").note()
                }
                HStack(spacing: 5) {
                    Circle().fill(Color(white: 0.46)).frame(width: 7, height: 7)
                    Text(active == nil ? "Last week" : (earlier?.date.formatted(.dateTime.month(.abbreviated).day()) ?? "Last week"))
                    Text(units.value(last, pair.field, units: true)).monospacedDigit()
                }.font(.footnote).foregroundStyle(Ink.muted)
            }
        }
    }

    private func color(_ metric: Measure, _ reading: Double?) -> Color {
        switch metric {
        case .recovery:
            switch RecoveryBand(reading) {
            case .high: Color(red: 0.1, green: 0.84, blue: 0.33)
            case .moderate: Color(red: 1, green: 0.85, blue: 0.08)
            case .low: Ink.coral
            case nil: Ink.muted
            }
        case .sleepMinutes: .white
        case .hrv: .mint
        case .steps: .orange
        default: Ink.tint(metric)
        }
    }

    private func column(_ day: InsightDay, prior: InsightDay?, field: Measure, top: Double) -> some View {
        let now = day.value(field)
        let last = prior?.value(field)
        let selected = focus == day.id
        return Button {
            focus = selected ? nil : day.id
        } label: {
            VStack(spacing: 9) {
                VStack(spacing: 7) {
                    Text(units.value(now, field))
                        .font(.caption.monospacedDigit().weight(.medium))
                        .lineLimit(1).minimumScaleFactor(0.65)
                        .dynamicTypeSize(...DynamicTypeSize.xLarge)
                    HStack(alignment: .bottom, spacing: 3) {
                        bar(last, top, Color(white: 0.43), 7)
                        bar(now, top, color(field, now), 14)
                    }
                    .frame(height: 92, alignment: .bottom)
                }
                .frame(maxWidth: .infinity, alignment: .bottom)
                .frame(height: 119, alignment: .bottom)
                .overlay(alignment: .bottom) { InsightRule() }
                Text(day.date, format: .dateTime.weekday(.narrow)).font(.footnote.weight(.medium))
                    .foregroundStyle(selected ? .white : Ink.muted)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
            .opacity(focus == nil || selected ? 1 : 0.54)
            .frame(maxWidth: .infinity).padding(.vertical, 8)
            .background(.white.opacity(selected ? 0.10 : 0), in: .rect(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .accessibilityLabel(day.date.formatted(date: .complete, time: .omitted))
        .accessibilityValue("\(units.value(now, field, units: true)), last week \(units.value(last, field, units: true))")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("insights.day.\(day.id)")
    }

    @ViewBuilder private func bar(_ value: Double?, _ top: Double, _ tint: Color, _ width: CGFloat) -> some View {
        if let value {
            RoundedRectangle(cornerRadius: 3).fill(tint.gradient)
                .frame(width: width, height: max(2, min(1, value / top) * 92))
        } else {
            Image(systemName: "minus").font(.system(size: 8)).foregroundStyle(Ink.muted).frame(width: width)
        }
    }
}
#endif
