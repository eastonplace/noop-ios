#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPMetrics

/// The preview and the expanded chart share one source-scoped snapshot.
struct NightlySignals: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @State private var expanded: Measure?
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink {
                MonitorView(data: data, units: units).plainBackButton()
            } label: {
                HStack {
                    Text("Nightly signals").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.muted)
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityHint("Open health monitor")
            .accessibilityIdentifier("insights.monitor")
            Text(data.resolvedCount == 0 ? "Building your personal ranges" :
                "\(data.inside) of \(data.resolvedCount) in your usual range").note()
            ForEach(data.monitor) { entry in
                let field = entry.field
                let active = expanded == field
                let tint = accent(entry)
                InsightRule()
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) {
                        expanded = active ? nil : field
                    }
                } label: {
                    HStack(spacing: 12) {
                        let row = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
                            AnyLayout(HStackLayout(spacing: 12))
                        row {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(field.label).font(.subheadline.weight(.medium))
                                Text(status(entry)).font(.footnote).foregroundStyle(tint)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            TracePreview(samples: data.qualified.suffix(14).map { $0.value(field) },
                                         range: entry.band, tint: tint)
                                .frame(width: type >= .xxLarge ? nil : 72, height: 32)
                            Text(units.value(entry.value, field, units: true))
                                .font(.body.monospacedDigit()).fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: type >= .xxLarge ? nil : 83, alignment: .trailing)
                        }
                        Image(systemName: active ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.medium)).foregroundStyle(Ink.muted)
                    }
                    .frame(minHeight: 49).contentShape(Rectangle())
                }
                .accessibilityIdentifier("insights.signal." + field.rawValue)
                .accessibilityHint(active ? "Collapse history" : "Show the last 30 nights")
                if active {
                    if let band = entry.band {
                        let low = units.value(band.lower, field)
                        let high = units.value(band.upper, field, units: true)
                        Text("Usual range  ·  \(low) to \(high)  ·  \(band.count) prior nights")
                            .font(.footnote).foregroundStyle(Ink.muted)
                            .accessibilityIdentifier("insights.band")
                    }
                    TrendPanel(field, units: units, days: Array(data.qualified.suffix(30)), range: entry.band)
                        .id(field)
                }
            }
            Text("Mini charts cover 14 nights. Shading shows the middle 80% of your readings from the prior 30 nights.")
                .font(.footnote).foregroundStyle(Ink.muted).padding(.top, 4)
        }.panel()
    }

    private func status(_ entry: Vital) -> String {
        guard entry.value != nil else { return "No reading" }
        guard let position = entry.position else { return "\(entry.observations) of 10 prior nights" }
        switch position {
        case .usual: return "In range"
        case .high: return "Above usual"
        case .low: return "Below usual"
        }
    }

    private func accent(_ entry: Vital) -> Color {
        switch entry.position {
        case .usual: .white
        case .high, .low: NOOPInk.caution
        case nil: Ink.muted
        }
    }
}

private struct TracePreview: View {
    let samples: [Double?]
    let range: PersonalBand?
    let tint: Color

    var body: some View {
        Canvas { context, size in
            let values = samples.compactMap { $0 }
            guard let low = values.min(), let high = values.max() else { return }
            let minY = min(low, range?.lower ?? low)
            let maxY = max(high, range?.upper ?? high)
            let step = (size.width - 8) / 13
            func y(_ v: Double) -> CGFloat {
                guard maxY > minY else { return size.height / 2 }
                return 4 + (maxY - v) / (maxY - minY) * (size.height - 8)
            }
            if let range {
                let box = CGRect(x: 0, y: y(range.upper), width: size.width, height: max(1, y(range.lower) - y(range.upper)))
                context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(tint.opacity(0.12)))
            }
            var path = Path()
            for (i, value) in samples.enumerated() {
                guard let value else { continue }
                let point = CGPoint(x: size.width - 4 - CGFloat(samples.count - 1 - i) * step, y: y(value))
                let start = i == 0 || samples[i - 1] == nil
                if start { path.move(to: point) } else { path.addLine(to: point) }
                let current = i == samples.count - 1
                if current || (start && samples[i + 1] == nil) {
                    let radius: CGFloat = current ? 2.6 : 1.2
                    let box = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
                    context.fill(Path(ellipseIn: box), with: .color(tint))
                }
            }
            context.stroke(path, with: .color(tint), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }.accessibilityHidden(true)
    }
}

struct LoadPreview: View {
    let series: TrainingLoadSeries
    let units: DisplayUnits
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Training load").font(.title3.weight(.medium))
                Spacer()
                if let ratio = series.current.load?.ratio {
                    Text(number(ratio, 2) + "×").figure(.headline).foregroundStyle(Ink.blue)
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.muted)
            }
            if let load = series.current.load {
                bar("7 days", load.acute, Ink.blue)
                bar("42 days", load.chronic, .white)
                if let ratio = load.ratio {
                    let percent = Int((100 * (ratio - 1)).rounded())
                    Text(percent == 0 ? "Your recent load matches your longer average." :
                        "Your recent load is \(abs(percent))% \(percent > 0 ? "above" : "below") your 42-day average.").note()
                }
            } else {
                Text(series.state == .missingDay ? "No strain recorded for this date." :
                    "Comparisons start after 14 days with strain readings.").note()
            }
        }.padding(.vertical, 6).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }

    private func bar(_ label: String, _ value: Double, _ tint: Color) -> some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text(label).font(.subheadline).frame(minWidth: 62, alignment: .leading)
            GeometryReader { geo in
                Capsule().fill(.white.opacity(0.12))
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: geo.size.width * min(1, max(0, value / 21)))
                    }
            }.frame(height: 7).accessibilityHidden(true)
            Text(units.value(value, .strain)).font(.body.monospacedDigit()).frame(minWidth: 44, alignment: .trailing)
        }
    }
}
#endif
