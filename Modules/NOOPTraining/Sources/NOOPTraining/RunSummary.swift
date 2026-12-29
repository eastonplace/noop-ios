#if os(iOS)
import SwiftUI
import NOOPLogic

/// Both the saved receipt and the reopened run use one scale and one selection.
/// The map and splits are derived independently of summary rendering.
struct RunHeader: View {
    let record: TrainingRecord
    let units: Units
    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 46
    @Environment(\.dynamicTypeSize) private var type
    @State private var splits: [RunSplit] = []
    @State private var selected: Int?

    private var focus: Range<Double>? {
        guard let selected, splits.indices.contains(selected) else { return nil }
        let start = Double(selected) * units.unitMeters
        return start..<(start + splits[selected].meters)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if !record.route.isEmpty {
                WorkoutRouteMap(record: record, units: units, focus: focus, height: 270)
                    .padding(.horizontal, -16).padding(.top, -16)
            }
            heading
            numbers
            if record.route.isEmpty {
                Text("No GPS route was saved for this run.")
                    .font(.footnote).foregroundStyle(Ink.secondary)
                    .accessibilityIdentifier("workout.run.noRoute")
            }
            if !splits.isEmpty {
                Divider()
                RunSplitList(splits: splits, units: units, selected: $selected)
            }
        }
        .task(id: units.metric) {
            selected = nil
            splits = []
            guard !record.route.isEmpty else { return }
            let result = await RunSplit.measure(record, units: units)
            if !Task.isCancelled { splits = result }
        }
    }

    private var heading: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                                     : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
        return layout {
            Text(record.title).font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(record.start, format: .dateTime.month(.abbreviated).day().hour().minute())
                .font(.footnote).foregroundStyle(Ink.secondary)
        }
    }

    @ViewBuilder private var numbers: some View {
        if record.meters >= 10, record.meters.isFinite {
            let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                         : AnyLayout(HStackLayout(alignment: .bottom, spacing: 10))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(units.distance(record.meters)).font(.system(size: size, weight: .regular)).tracking(-1.1)
                    Text("Distance · \(units.distanceUnit)").font(.caption).foregroundStyle(Ink.secondary)
                }
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.62)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine).accessibilityIdentifier("workout.run.distance")
                ReadingRow(spacing: 24) {
                    WorkoutNumber(units.pace(meters: record.meters, seconds: record.seconds), "Avg pace /\(units.distanceUnit)")
                        .accessibilityIdentifier("workout.run.pace")
                    WorkoutNumber(Units.clock(record.seconds), "Active time")
                        .accessibilityIdentifier("workout.run.duration")
                }
            }
        } else {
            ReadingRow {
                Reading(Units.clock(record.seconds), "Active time")
                if record.meters.isFinite, record.meters > 0 { Reading("\(Int(record.meters.rounded())) m", "Distance") }
            }
        }
    }

}

struct WorkoutNumber: View {
    let text: String
    let label: String

    init(_ text: String, _ label: String) {
        self.text = text
        self.label = label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.system(.title, design: .default, weight: .regular).monospacedDigit())
                .lineLimit(1).minimumScaleFactor(0.68)
            Text(label).font(.caption).foregroundStyle(Ink.secondary)
        }.accessibilityElement(children: .combine)
    }
}

private struct RunSplitList: View {
    let splits: [RunSplit]
    let units: Units
    @Binding var selected: Int?
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let fastest = splits.lazy.flatMap(\.profile).max() ?? 1
        VStack(alignment: .leading, spacing: 10) {
            let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading))
                                                   : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Text(units.metric ? "Kilometer splits" : "Mile splits")
                    .font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                if !type.isAccessibilitySize { Spacer() }
                if let selected, splits.indices.contains(selected) {
                    Text("\(name(selected)) · \(Units.clock(splits[selected].seconds.rounded())) active")
                        .foregroundStyle(NOOPInk.strain).accessibilityIdentifier("workout.split.selection")
                } else {
                    Text("Pace /\(units.distanceUnit)").foregroundStyle(Ink.secondary)
                }
            }.font(.footnote.monospacedDigit())
            ViewThatFits(in: .horizontal) {
                if splits.count <= 6 && type < .xxLarge {
                    HStack(spacing: 5) {
                        ForEach(splits.indices, id: \.self) { index in
                            split(index, fastest: fastest, scrolling: false)
                        }
                    }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(splits.indices, id: \.self) { index in
                            split(index, fastest: fastest, scrolling: true)
                        }
                    }
                }
            }
        }
    }

    private func name(_ i: Int) -> String {
        let split = splits[i]
        if split.meters < units.unitMeters { return "\(units.distance(split.meters)) \(units.distanceUnit)" }
        return "\(units.metric ? "Km" : "Mile") \(i + 1)"
    }

    private func split(_ i: Int, fastest: Double, scrolling: Bool) -> some View {
        let split = splits[i]
        let pace = units.pace(meters: split.meters, seconds: split.seconds)
        let on = selected == i
        let tint = on ? NOOPInk.strain : selected == nil ? Color.white : Ink.secondary
        return Button { selected = on ? nil : i } label: {
            VStack(spacing: 5) {
                Text(pace).font(.subheadline.weight(.medium)).foregroundStyle(tint)
                Canvas { context, size in
                    let values = split.profile.isEmpty ? [split.speed] : split.profile
                    let stride = size.width / Double(values.count)
                    let w = min(3, stride * 0.66)
                    for (index, speed) in values.enumerated() {
                        let h = max(2, min(1, speed / max(0.001, fastest)) * size.height)
                        let x = stride * (Double(index) + 0.5) - w / 2
                        let rect = CGRect(x: x, y: size.height - h, width: w, height: h)
                        context.fill(Path(roundedRect: rect, cornerRadius: w / 2),
                                     with: .color(on ? NOOPInk.strain : selected == nil ? .white : NOOPInk.comparison))
                    }
                }.frame(height: 38)
                Text(split.meters < units.unitMeters ? units.distance(split.meters) : (i + 1).formatted())
                    .font(.caption).foregroundStyle(on ? tint : Ink.secondary)
            }
            .monospacedDigit().lineLimit(1)
            .padding(.horizontal, 1).frame(minWidth: 50, maxWidth: scrolling ? nil : .infinity)
            .fixedSize(horizontal: scrolling, vertical: false).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name(i))
        .accessibilityValue("\(pace) per \(units.distanceUnit), \(Units.clock(split.seconds.rounded())) active")
        .accessibilityHint(on ? "Show the full run" : "Highlight this split on the route")
        .accessibilityAddTraits(on ? .isSelected : [])
        .accessibilityIdentifier("workout.run.split.\(i)")
    }
}
#endif
