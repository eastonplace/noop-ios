#if os(iOS)
    import SwiftUI
    import NOOPLogic

    /// The strip is proportional. The legend keeps even a few seconds in a zone easy to select.
    struct WorkoutZoneDistribution: View {
        let times: [Double]
        let maximum: Int?
        let active: Double
        @Binding var selection: Int?
        var compact = false
        var estimated = false
        @Environment(\.dynamicTypeSize) private var type

        private func color(_ index: Int) -> Color {
            if compact || selection == index { return Ink.zones[index] }
            return Color(white: 0.29 + Double(index) * 0.138)
        }

        var body: some View {
            if let data = ZoneDistribution(times: times, maximum: maximum) {
                VStack(alignment: .leading, spacing: 0) {
                    heading(data)
                    strip(data)
                    legend(data)
                    if !compact, data.missingSeconds(active: active) >= 1 {
                        Text("\(Units.clock(data.missingSeconds(active: active))) without a heart rate reading")
                            .font(.footnote).foregroundStyle(Ink.secondary)
                            .fixedSize(horizontal: false, vertical: true).padding(.top, 9)
                            .accessibilityIdentifier("workout.zones.unobserved")
                    }
                }
                .sensoryFeedback(.selection, trigger: selection)
            }
        }

        private func heading(_ data: ZoneDistribution) -> some View {
            let stacked = type >= .xxLarge
            let layout = stacked
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 8))
            return layout {
                if let selection, times.indices.contains(selection) {
                    Text(Self.name(selection))
                        .foregroundStyle(Ink.zones[selection]).fontWeight(.medium)
                    if let range = data.rangeLabel(selection) {
                        Text(range).foregroundStyle(Ink.secondary)
                    }
                    if !stacked { Spacer(minLength: 0) }
                    HStack(spacing: 8) {
                        Text(data.time(selection)).fontWeight(.medium)
                        Text(share(data, selection)).foregroundStyle(Ink.secondary)
                    }
                } else {
                    Text("Time in zones").fontWeight(.medium)
                    if !stacked { Spacer(minLength: 0) }
                    let duration = data.clock
                    Text(estimated ? "\(duration) estimated" : "\(duration) recorded").foregroundStyle(Ink.secondary)
                }
            }
            .font(.subheadline.monospacedDigit())
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("workout.zones.readout")
        }

        private func strip(_ data: ZoneDistribution) -> some View {
            GeometryReader { proxy in
                let width = proxy.size.width
                Canvas { context, size in
                    var start = 0.0
                    for index in data.times.indices where data.times[index] > 0 {
                        let end = start + size.width * data.share(index)
                        let rect = CGRect(x: start, y: 0, width: end - start, height: size.height)
                        let color = color(index)
                        context.fill(Path(rect), with: .color(selection == nil || selection == index ? color : color.opacity(0.36)))
                        if start > 0, end - start > 2 {
                            context.fill(Path(CGRect(x: start, y: 0, width: 1, height: size.height)), with: .color(.black))
                        }
                        start = end
                    }
                }
                .frame(height: compact ? 10 : 8)
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                .frame(height: 44)
                .contentShape(Rectangle())
                .overlay {
                    ChartTouches(tap: { point in
                        let zone = data.zone(at: point.x / max(1, width))
                        selection = selection == zone ? nil : zone
                    }, scrub: { _, point in
                        let zone = data.zone(at: point.x / max(1, width))
                        if selection != zone { selection = zone }
                    })
                }
            }
            .frame(height: 44)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Time in heart rate zones")
            .accessibilityHint("Swipe up or down to inspect each zone.")
            .accessibilityAdjustableAction { change in
                switch change {
                case .increment: selection = min(5, (selection ?? -1) + 1)
                case .decrement: selection = (selection ?? 6) == 0 ? nil : (selection ?? 6) - 1
                @unknown default: break
                }
            }
            .accessibilityValue(Text(verbatim: selection.map { description(data, $0) }
                ?? (estimated ? "All zones, \(data.clock) estimated" : "All zones, \(data.clock) recorded")))
            .accessibilityAction(named: "Show all zones") { selection = nil }
            .accessibilityIdentifier("workout.zones.strip")
        }

        private func legend(_ data: ZoneDistribution) -> some View {
            let count = type >= .accessibility3 ? 1 : type.isAccessibilitySize ? 2
                : type >= .xLarge || data.times.contains { $0 >= 3599.5 } ? 3 : 6
            return LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 0), spacing: 0), count: count), spacing: 10) {
                ForEach(data.times.indices, id: \.self) { index in
                    Button {
                        selection = selection == index ? nil : index
                    } label: {
                        VStack(spacing: 4) {
                            HStack(spacing: 4) {
                                Circle().fill(color(index)).frame(width: 6, height: 6)
                                Text(index == 0 ? "Rest" : "Z\(index)")
                                    .foregroundStyle(selection == index ? .white : Ink.secondary)
                            }.font(.caption)
                            Text(data.time(index)).font(.footnote.monospacedDigit())
                                .foregroundStyle(selection == index ? Ink.zones[index] : .white)
                        }
                        .lineLimit(1).minimumScaleFactor(0.78)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(description(data, index))
                    .accessibilityHint(selection == index ? "Show all zones" : "Inspect \(Self.name(index))")
                    .accessibilityAddTraits(selection == index ? .isSelected : [])
                    .accessibilityIdentifier("workout.zones.\(index)")
                }
            }
        }

        private static func name(_ index: Int) -> String { index == 0 ? "Rest" : "Zone \(index)" }

        private func share(_ data: ZoneDistribution, _ index: Int) -> String {
            let part = data.share(index)
            if part > 0 && part < 0.01 { return "<1%" }
            if part > 0.99 && part < 1 { return ">99%" }
            return part.formatted(.percent.precision(.fractionLength(0)))
        }

        private func description(_ data: ZoneDistribution, _ index: Int) -> String {
            guard times.indices.contains(index) else { return "All zones" }
            let time = estimated ? "Estimated \(data.time(index))" : data.time(index)
            return [Self.name(index), data.rangeLabel(index), time, share(data, index)].compactMap { $0 }.joined(separator: ", ")
        }
    }
#endif
