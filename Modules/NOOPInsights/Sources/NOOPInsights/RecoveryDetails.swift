#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPMetrics

struct MonitorView: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @State private var selected = Measure.restingHR
    private var row: Vital? { data.monitor.first { $0.field == selected } }

    var body: some View {
        DetailPage(title: "Health monitor") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Nightly signals").font(.subheadline.weight(.medium))
                Text(data.current.date.formatted(date: .complete, time: .omitted)).note()
                ForEach(data.monitor) { entry in
                    Button { selected = entry.field } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            Reading(entry.field.label, units.value(entry.value, entry.field, units: true),
                                    entry.field == selected ? Ink.tint(selected) : .white)
                            HStack(alignment: .firstTextBaseline) {
                                Text(description(entry)).font(.caption).foregroundStyle(Ink.muted)
                                Spacer()
                                if entry.field == selected {
                                    Image(systemName: "checkmark").font(.caption.weight(.medium)).accessibilityHidden(true)
                                }
                            }
                            if let band = entry.band, let value = entry.value {
                                RangeLine(range: band.lower...band.upper, value: value,
                                          domain: min(value, band.lower)...max(value, band.upper), color: Ink.tint(entry.field))
                            }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(entry.field == selected ? .isSelected : [])
                    Divider()
                }
                Text("Your usual range is the middle 80% of the previous 30 nights with at least 10 readings. Missing nights are skipped. This range describes your history and has no diagnostic cutoff.").note()
            }
            .panel()
            TrendPanel(selected, units: units, days: Array(data.days.suffix(31)), range: row?.band)
            if let drivers = data.current.report?.recoveryDrivers, !drivers.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("What moved Recovery").font(.subheadline.weight(.medium))
                    ForEach(drivers.sorted { abs($0.deviation * $0.weight) > abs($1.deviation * $1.weight) }, id: \.metric.rawValue) { item in
                        let effect = item.deviation * item.weight
                        Reading(name(item.metric), abs(effect) < 0.01 ? "Neutral" : effect > 0 ? "Raised" : "Lowered",
                                effect > 0 ? Color.white : Ink.muted)
                    }
                    Text("The strongest weighted inputs appear first. Direction shows how each input contributed to this saved score.").note()
                }
                .panel()
            }
        }
    }

    private func description(_ entry: Vital) -> String {
        if entry.value == nil { return "No reading for this night" }
        guard let band = entry.band, let position = entry.position else { return "\(entry.observations) of 10 prior readings" }
        let field = entry.field
        return position.rawValue + " · " + units.value(band.lower, field) + " to " + units.value(band.upper, field, units: true)
    }

    private func name(_ key: RecoveryDriver.Metric) -> String {
        switch key {
        case .hrv: "HRV"
        case .restingHR: "Resting heart rate"
        case .respiratoryRate: "Respiratory rate"
        case .skinTemperature: "Skin temperature"
        case .sleep: "Sleep"
        }
    }
}

struct VariationView: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @State private var span = 30

    var body: some View {
        DetailPage(title: "Heart rate variability") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Overnight HRV").font(.subheadline.weight(.medium))
                Text(units.value(data.current.value(.hrv), .hrv, units: true)).figure(.largeTitle).foregroundStyle(Color.white)
                if let trend = data.current.report?.hrvTrend {
                    Reading("Seven-night mean", "\(number(trend.baseline)) ms")
                    Reading("Reference band", "\(number(trend.low))–\(number(trend.high)) ms")
                    Text(trend.tier == .normal ? "Your recent mean is inside the reference band." :
                            trend.tier == .primed ? "Your recent mean is above the reference band." :
                            "Your recent mean is below the reference band.").note()
                    if trend.overreachingWatch {
                        Text("Your recent mean is below its longer average, with less night-to-night variation.")
                            .font(.subheadline)
                    }
                } else {
                    let nights = data.qualified.compactMap { $0.value(.hrv) }.count
                    Text("A saved trend needs at least 14 measured nights and a new HRV score. This period has \(nights) readings.").note()
                }
            }
            .panel()
            HistoryChoices(values: [14, 30, 90], selection: $span, label: { "\($0) days" })
                .accessibilityElement(children: .contain).accessibilityLabel("History")
            TrendPanel(.hrv, units: units, days: Array(data.days.suffix(span)))
            Text("NOOP uses differences between adjacent beat intervals during sleep to estimate RMSSD. The trend compares the geometric mean of seven measured nights to a longer personal reference. The Health monitor uses a separate range for single-night readings.").note()
        }
    }
}

struct ForecastView: View {
    let data: InsightSnapshot
    let units: DisplayUnits
    @State private var planned: Double?
    private var need: Double? { data.current.value(.sleepNeed) }

    var body: some View {
        DetailPage(title: "Recovery forecast") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Next morning").font(.subheadline.weight(.medium))
                if let need, let result = data.recovery(after: planned ?? need) {
                    Text("\(number(result.lower,0))–\(number(result.upper,0))%").figure(.largeTitle).foregroundStyle(Color.white)
                    RangeLine(range: result.lower...result.upper, value: result.estimate, domain: 0...100, color: .white)
                    Text("Estimated range · \(result.nights) recent scores").note()
                    Divider()
                    Reading("Planned sleep", Language.duration(minutes: planned ?? need), Ink.sleep)
                    Slider(value: Binding(get: { planned ?? (need / 15).rounded() * 15 }, set: { planned = $0 }),
                           in: 90...1080, step: 15)
                        .tint(.white)
                        .accessibilityLabel("Planned sleep")
                        .accessibilityValue(Language.duration(minutes: planned ?? need))
                    Reading("Sleep need", Language.duration(minutes: need))
                    Reading("Strain", units.value(data.current.value(.strain), .strain, units: true))
                    Button("Use sleep need") { planned = nil }.frame(minHeight: 44).disabled(planned == nil)
                } else {
                    Text("Waiting for enough history").figure()
                    Text("This scenario needs Recovery, Strain and sleep need for the selected day, plus five Recovery scores and five prior strain readings in the last two weeks.").note()
                }
            }
            .panel()
            TrendPanel(.recovery, units: units, days: Array(data.days.suffix(14)))
            Text("This preview combines recent Recovery, changes in strain and the sleep duration you choose. The range reflects recent variation and gets wider with less history. It has no guaranteed accuracy and never changes your scores or alarm.").note()
        }
    }
}

/// A point relative to a stated interval. A degenerate interval stays visible.
private struct RangeLine: View {
    let range: ClosedRange<Double>
    let value: Double
    let domain: ClosedRange<Double>
    let color: Color

    var body: some View {
        Canvas { context, size in
            let span = domain.upperBound - domain.lowerBound
            func x(_ input: Double) -> CGFloat {
                guard span > 0 else { return size.width / 2 }
                return 5 + (input - domain.lowerBound) / span * max(0, size.width - 10)
            }
            let y = size.height / 2
            let left = x(range.lowerBound), right = x(range.upperBound)
            context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(0.22)))
            context.fill(Path(roundedRect: CGRect(x: left, y: y - 2.5, width: max(1, right - left), height: 5),
                              cornerRadius: 2.5), with: .color(color.opacity(0.48)))
            let marker = Path(ellipseIn: CGRect(x: x(value) - 4, y: y - 4, width: 8, height: 8))
            context.fill(marker, with: .color(color))
            context.stroke(marker, with: .color(Ink.background), lineWidth: 1)
        }.frame(height: 12).accessibilityHidden(true)
    }
}
#endif
