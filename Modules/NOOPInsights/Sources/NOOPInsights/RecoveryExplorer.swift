#if os(iOS)
import SwiftUI
import Charts
import NOOPLogic

struct RecoveryExplorer: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @State private var factor = RecoveryComparison.Factor.sleep
    @State private var days = 30
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recovery patterns").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                Spacer()
                NOOPMenu("Look back") {
                    ForEach([30, 90], id: \.self) { n in
                        NOOPOption("\(n) days", selected: n == days) { days = n }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(days) days")
                        Image(systemName: "chevron.down").font(.caption2)
                    }.font(.subheadline).foregroundStyle(Ink.muted).frame(minHeight: 44)
                }.accessibilityIdentifier("insights.window")
            }
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout(spacing: 2))
            layout {
                ForEach(RecoveryComparison.Factor.allCases, id: \.self) { item in
                    Button { factor = item } label: {
                        Label(item.rawValue, systemImage: item == .sleep ? "moon.fill" : "bolt.fill")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .foregroundStyle(factor == item ? .white : Ink.muted)
                            .background(factor == item ? NOOPInk.track : NOOPInk.panel, in: .rect(cornerRadius: 9))
                            .contentShape(Rectangle())
                    }
                    .accessibilityAddTraits(factor == item ? .isSelected : [])
                    .accessibilityIdentifier(item == .sleep ? "insights.sleep" : "insights.strain")
                }
            }
            .padding(3).background(NOOPInk.panel, in: .rect(cornerRadius: 12))
            let values = RecoveryComparison(data: data, factor: factor, days: days, units: units)
            if values.samples.count < 8 || values.cuts.isEmpty {
                Text(factor == .sleep ? "Compare at least eight mornings with recovery scores and different amounts of sleep."
                     : "Compare at least eight recovery scores with different strain readings from the day before.").note()
                Text("\(values.samples.count) matching days in this period").note()
            } else {
                RecoverySplitChart(comparison: values, factor: factor, units: units)
                    .id("\(factor.rawValue)-\(days)")
            }
        }.panel()
    }
}

private struct RecoverySplitChart: View {
    let comparison: RecoveryComparison
    let factor: RecoveryComparison.Factor
    let units: DisplayUnits
    @State private var selection: Double?
    @State private var showingDays = false
    @Environment(\.dynamicTypeSize) private var type
    private let left = Color.white
    private var right: Color { factor == .sleep ? NOOPInk.night : NOOPInk.strain }

    private func index(for target: Double?) -> Int {
        let cuts = comparison.cuts
        guard let target else { return comparison.defaultIndex }
        return cuts.indices.min { abs(cuts[$0] - target) < abs(cuts[$1] - target) } ?? comparison.defaultIndex
    }

    private func format(_ input: Double) -> String {
        factor == .sleep ? Language.duration(minutes: input) : number(input, units.strain100 ? 0 : 1)
    }

    var body: some View {
        let cuts = comparison.cuts
        let current = index(for: selection)
        let split = cuts[current]
        let groups = comparison.groups(at: split)
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
            AnyLayout(HStackLayout(spacing: 18))
        VStack(alignment: .leading, spacing: 12) {
            layout {
                reading("Under \(format(split))", groups.below, left, square: false)
                reading("\(format(split)) or more", groups.above, right, square: true)
            }
            graph(split, below: groups.below.mean, above: groups.above.mean)
            HStack {
                Button { selection = cuts[max(0, current - 1)] } label: {
                    Image(systemName: "minus").frame(width: 44, height: 44).contentShape(Rectangle())
                }.disabled(current == 0).accessibilityLabel("Lower cutoff").accessibilityIdentifier("insights.minus")
                Spacer(minLength: 4)
                VStack(spacing: 3) {
                    Text(factor == .sleep ? "Sleep cutoff" : "Prior strain cutoff").font(.caption).foregroundStyle(Ink.muted)
                    Text(format(split)).figure(.body).accessibilityIdentifier("insights.cutoff")
                }
                Spacer(minLength: 4)
                Button { selection = cuts[min(cuts.count - 1, current + 1)] } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
                }.disabled(current == cuts.count - 1).accessibilityLabel("Raise cutoff").accessibilityIdentifier("insights.plus")
            }.background(NOOPInk.panel, in: .rect(cornerRadius: 12))
            if let low = groups.below.mean, let high = groups.above.mean {
                let gap = high - low
                let phrase = abs(gap) < 0.05 ? "about the same" : "\(number(abs(gap))) points " + (gap > 0 ? "higher" : "lower")
                let context = factor == .sleep ? "after at least \(format(split)) of sleep" :
                    "after days with strain of \(format(split)) or more"
                Text("Recovery averaged \(phrase) \(context).").font(.subheadline)
                    .accessibilityIdentifier("insights.difference")
            } else {
                Text("Each side needs four readings to compare averages. Move the cutoff to include more days.").note()
            }
            Text("Drag the divider to compare mornings. Lines show averages. A pattern alone can’t tell you the cause.")
                .font(.footnote).foregroundStyle(Ink.muted)
            Button { showingDays = true } label: {
                HStack {
                    Text("Review mornings")
                    Spacer()
                    Text(comparison.samples.count.formatted()).foregroundStyle(Ink.muted)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.muted)
                }
                .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier("insights.mornings")
        }
        .sheet(isPresented: $showingDays) {
            MorningHistory(comparison: comparison, factor: factor, split: split, format: format,
                           left: left, right: right)
        }
    }

    private func reading(_ title: String, _ group: RecoveryComparison.Group, _ tint: Color, square: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: square ? 1 : 4).fill(tint).frame(width: 8, height: 8).accessibilityHidden(true)
                Text(title).font(.subheadline)
            }
            Text(group.mean.map { number($0) + "%" } ?? "—").figure().foregroundStyle(tint)
            Text(group.count == 1 ? "1 morning" : "\(group.count) mornings").font(.footnote).foregroundStyle(Ink.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func graph(_ split: Double, below: Double?, above: Double?) -> some View {
        let inputs = comparison.samples.map(\.input)
        let low = inputs.min() ?? 0, high = inputs.max() ?? 1
        let padding = max((high - low) * 0.04, 0.01)
        return VStack(spacing: 3) {
            Chart {
                if let below {
                    RuleMark(xStart: .value("Start", low - padding), xEnd: .value("End", split),
                             y: .value("Average", below))
                        .lineStyle(StrokeStyle(lineWidth: 1.5)).foregroundStyle(left.opacity(0.7))
                        .accessibilityHidden(true)
                }
                if let above {
                    RuleMark(xStart: .value("Start", split), xEnd: .value("End", high + padding),
                             y: .value("Average", above))
                        .lineStyle(StrokeStyle(lineWidth: 1.5)).foregroundStyle(right.opacity(0.7))
                        .accessibilityHidden(true)
                }
                ForEach(comparison.samples) { sample in
                    PointMark(x: .value(factor.rawValue, sample.input), y: .value("Recovery", sample.recovery))
                        .foregroundStyle((sample.input < split ? left : right).opacity(0.88))
                        .symbol(sample.input < split ? BasicChartSymbolShape.circle : BasicChartSymbolShape.square)
                        .symbolSize(36)
                        .accessibilityLabel(sample.id)
                        .accessibilityValue("\(format(sample.input)), recovery \(units.value(sample.recovery, .recovery, units: true))")
                }
                RuleMark(x: .value("Cutoff", split))
                    .lineStyle(StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .foregroundStyle(.white)
                    .annotation(position: .overlay) {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(.black)
                            .frame(width: 25, height: 19).background(.white, in: Capsule())
                            .allowsHitTesting(false).accessibilityHidden(true)
                    }
            }
            .chartXAxis(.hidden)
            .chartYAxis {
                AxisMarks(position: .trailing, values: [0, 50, 100]) { tick in
                    AxisGridLine().foregroundStyle(.white.opacity(0.18))
                    AxisValueLabel { if let v = tick.as(Int.self) { Text("\(v)%").foregroundStyle(Ink.muted) } }
                }
            }
            .chartXScale(domain: (low - padding)...(high + padding))
            .chartYScale(domain: -3...103)
            // Share the horizontal scrub behavior of Fitness and Training load.
            // Vertical motion belongs to the page, even directly over the handle.
            .chartOverlay { proxy in
                GeometryReader { geometry in
                    if let anchor = proxy.plotFrame {
                        let plot = geometry[anchor]
                        let pick: (CGPoint) -> Void = { point in
                            guard plot.width > 0 else { return }
                            let x = min(max(point.x, 0), plot.width)
                            guard let value = proxy.value(atX: x, as: Double.self), value.isFinite else { return }
                            let next = comparison.cuts[index(for: value)]
                            if selection != next { selection = next }
                        }
                        ChartTouches(tap: pick, scrub: { _, point in pick(point) })
                            .frame(width: plot.width, height: plot.height)
                            .position(x: plot.midX, y: plot.midY)
                    }
                }
            }
            .frame(height: 138)
            .accessibilityIdentifier("insights.scatter")
            HStack {
                Text(format(low))
                Spacer()
                Text(format(high))
            }.font(.caption).foregroundStyle(Ink.muted).padding(.trailing, 36)
        }
    }
}
private struct MorningHistory: View {
    let comparison: RecoveryComparison
    let factor: RecoveryComparison.Factor
    let split: Double
    let format: (Double) -> String
    let left, right: Color
    @State private var higher = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let matches = comparison.samples.reversed().filter { ($0.input >= split) == higher }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(factor == .sleep ? "Time asleep and recovery on waking" : "Previous day’s strain and recovery the next morning").note()
                    let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
                    layout {
                        groupButton(false, "Under " + format(split), left)
                        groupButton(true, format(split) + " or more", right)
                    }
                    HStack {
                        Text("Morning")
                        Spacer()
                        Text(factor.rawValue)
                        Text("Recovery").frame(minWidth: 82, alignment: .trailing)
                    }.font(.footnote).foregroundStyle(Ink.muted)
                    LazyVStack(spacing: 0) {
                        ForEach(matches) { sample in
                            InsightRule()
                            let row = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                : AnyLayout(HStackLayout())
                            row {
                                Text(sample.date, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                                if !type.isAccessibilitySize { Spacer() }
                                Text(format(sample.input)).foregroundStyle(higher ? right : left)
                                Text(number(sample.recovery, 0) + "%").frame(minWidth: 82, alignment: type.isAccessibilitySize ? .leading : .trailing)
                            }
                            .font(.body.monospacedDigit()).frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }.padding(20)
            }
            .background(Ink.background.ignoresSafeArea())
            .navigationTitle("Review mornings").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }.preferredColorScheme(.dark)
    }

    private func groupButton(_ group: Bool, _ title: String, _ tint: Color) -> some View {
        Button { higher = group } label: {
            Text(title).font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
                .foregroundStyle(higher == group ? tint : Ink.muted)
                .background(higher == group ? tint.opacity(0.16) : Color(white: 0.06), in: .rect(cornerRadius: 10))
        }
        .accessibilityAddTraits(higher == group ? .isSelected : [])
        .accessibilityIdentifier(group ? "mornings.higher" : "mornings.lower")
    }
}
#endif
