#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct RunHeader: View {
        var record: TrainingRecord
        var units: Units
        @ScaledMetric(relativeTo: .title) private var size: CGFloat = 42
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            VStack(alignment: .leading, spacing: 15) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.title).font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)
                        Text(record.start, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                            .font(.subheadline).foregroundStyle(Ink.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !type.isAccessibilitySize { SportArtwork(sport: record.sport, dimension: 46) }
                }
                if !record.route.isEmpty {
                    WorkoutRouteMap(record: record, units: units)
                }
                if record.meters >= 10, record.meters.isFinite {
                    let layout = type >= .xxLarge
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                        : AnyLayout(HStackLayout(alignment: .bottom, spacing: 12))
                    layout {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text(units.distance(record.meters))
                                .font(.system(size: size, weight: .regular))
                            Text(units.distanceUnit).font(.body).foregroundStyle(Ink.secondary)
                        }
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.62)
                        .accessibilityElement(children: .combine).accessibilityIdentifier("workout.run.distance")
                        if type < .xxLarge { Spacer(minLength: 0) }
                        ReadingRow(spacing: 18) {
                            RunValue(Units.clock(record.seconds), "Active time")
                                .accessibilityIdentifier("workout.run.duration")
                            RunValue(units.pace(meters: record.meters, seconds: record.seconds),
                                     "Avg pace /\(units.distanceUnit)")
                                .accessibilityIdentifier("workout.run.pace")
                        }.padding(.bottom, 1)
                    }
                } else {
                    ReadingRow {
                        Reading(Units.clock(record.seconds), "Active time")
                        if record.meters.isFinite, record.meters > 0 { Reading("\(Int(record.meters.rounded())) m", "Distance") }
                    }
                }
                if record.route.isEmpty {
                    Text("No GPS route was saved for this run.")
                        .font(.footnote).foregroundStyle(Ink.secondary)
                        .accessibilityIdentifier("workout.run.noRoute")
                }
            }
        }
    }

    private struct RunValue: View {
        var number: String
        var label: String
        init(_ number: String, _ label: String) {
            self.number = number
            self.label = label
        }
        var body: some View {
            VStack(alignment: .leading, spacing: 3) {
                Text(number).font(.title3.weight(.medium).monospacedDigit())
                    .lineLimit(1).minimumScaleFactor(0.68)
                Text(label).font(.caption).foregroundStyle(Ink.secondary)
            }.accessibilityElement(children: .combine)
        }
    }

    struct RunSplitList: View {
        let splits: [RunSplit]
        let units: Units
        @State private var expanded = false
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            TrainingSection {
                HStack {
                    Text("Splits").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Kicker("Pace /\(units.distanceUnit)")
                }
                let fastest = splits.lazy.map(\.speed).max() ?? 1
                VStack(spacing: 0) {
                    ForEach(0..<(expanded ? splits.count : min(6, splits.count)), id: \.self) { i in
                        row(i, split: splits[i], fastest: fastest)
                    }
                    if splits.count > 6 {
                        Button(expanded ? "Show fewer" : "All \(splits.count) splits") { expanded.toggle() }
                            .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    }
                }
            }
        }

        private func row(_ index: Int, split: RunSplit, fastest: Double) -> some View {
            let partial = split.meters < units.unitMeters
            let label = partial ? units.distance(split.meters) : (index + 1).formatted()
            let pace = units.pace(meters: split.meters, seconds: split.seconds)
            let layout = type.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 5))
                : AnyLayout(HStackLayout(spacing: 13))
            return layout {
                Text(partial ? "\(label) \(units.distanceUnit)" : "\(units.metric ? "Km" : "Mile") \(label)")
                    .foregroundStyle(Ink.secondary).frame(minWidth: type.isAccessibilitySize ? nil : 64, alignment: .leading)
                GeometryReader { proxy in
                    Capsule().fill(Ink.rule)
                    Capsule().fill(.white).frame(width: proxy.size.width * min(1, split.speed / fastest))
                }.frame(height: 5)
                Text(pace).frame(minWidth: type.isAccessibilitySize ? nil : 52, alignment: .trailing)
            }
            .frame(minHeight: 32).padding(.vertical, type.isAccessibilitySize ? 8 : 0)
            .font(.subheadline.monospacedDigit())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(partial ? "Last \(label) \(units.distanceUnit)" : "\(units.metric ? "Kilometer" : "Mile") \(label)")
            .accessibilityValue("\(pace) per \(units.distanceUnit), \(Units.clock(split.seconds.rounded())) active")
            .accessibilityIdentifier("workout.run.split.\(index)")
        }
    }
#endif
