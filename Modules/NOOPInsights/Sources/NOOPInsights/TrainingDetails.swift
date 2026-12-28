#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPMetrics

struct LoadView: View {
    let data: InsightSnapshot
    let units: DisplayUnits

    var body: some View {
        TrainingLoadDetail(series: data.trainingSeries, units: units)
    }
}

struct FitnessView: View {
    let history: FitnessHistory
    let units: DisplayUnits
    let profile: Personalization?
    let onProfile: (@MainActor () -> Void)?
    @State private var cursor: Int?
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .largeTitle) private var figure: CGFloat = 42

    var body: some View {
        DetailPage(title: "Fitness age & VO₂ max") {
            if let today = history.days.indices.last {
                let selected = cursor.flatMap { history.days.indices.contains($0) ? $0 : nil }
                let index = selected ?? today
                if history.lastAge != nil || history.lastOxygen != nil {
                    HStack(spacing: 10) {
                        Text(history.days[index].date, format: .dateTime.month(.abbreviated).day().year())
                            .foregroundStyle(Ink.muted)
                        Spacer()
                        if selected != nil {
                            Button("Latest") { cursor = nil }
                                .frame(minWidth: 44, minHeight: 44)
                                .accessibilityIdentifier("fitness.latest")
                        } else if !type.isAccessibilitySize { Text("Last 90 days").foregroundStyle(Ink.muted) }
                    }.font(.subheadline).frame(minHeight: 44)
                    if let age = history.lastAge {
                        section(.age, at: selected ?? age)
                    } else {
                        Text("No fitness age estimate in the last 90 days.").note()
                    }
                    if let oxygen = history.lastOxygen {
                        section(.oxygen, at: selected ?? oxygen)
                    } else {
                        Text("VO₂ max").font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                        Text(hasWaist ? "No saved VO₂ max estimate in these 90 days."
                             : "Add a waist measurement to your profile for a VO₂ max estimate.").note()
                    }
                    if let age = selected ?? history.lastAge, history.age[age] != nil,
                       let report = history.days[age].fitnessEstimate {
                        contributions(report)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Building your first estimate").font(.title2.weight(.medium))
                        Text("NOOP uses at least four days each of resting heart rate and strain from the previous week.").note()
                    }.accessibilityIdentifier("fitness.waiting")
                }
                let inputDay = selected ?? history.lastAge ?? history.lastOxygen ?? today
                if inputDay >= 7 { inputs(inputDay) }
                requirements(day: history.days[today].date)
                if let band = history.oxygenBand {
                    Text("The blue band shows the middle 80% of your \(band.count) VO₂ max estimates in this 90-day window.").note()
                }
                Text("These estimates use your profile, resting heart rate and activity. Fitness age stays between 20 and 80. A laboratory VO₂ max test can give a different result.").note()
            }
        }
    }

    private var hasWaist: Bool { (40...200).contains(profile?.waist ?? 0) }

    private func section(_ metric: FitnessField, at index: Int) -> some View {
        let age = metric == .age
        let data = age ? history.age : history.oxygen
        let current = data[index]
        let change = history.change(data, at: index)
        let row = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: 6))
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric.title).font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                if cursor == nil, index < data.count - 1 {
                    Text(history.days[index].date, format: .dateTime.month(.abbreviated).day())
                        .font(.footnote).foregroundStyle(Ink.muted)
                }
            }
            row {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(number(current)).font(.system(size: figure)).monospacedDigit()
                        .lineLimit(1).minimumScaleFactor(0.62).foregroundStyle(metric.color)
                    Text(metric.unit).font(.subheadline).foregroundStyle(Ink.muted)
                }
                if type < .xxLarge { Spacer(minLength: 0) }
                if let change {
                    VStack(alignment: type >= .xxLarge ? .leading : .trailing, spacing: 2) {
                        Text(abs(change) < 0.05 ? "No change" : number(change, signed: true))
                            .font(.body.monospacedDigit())
                        Text("vs 30 days ago").font(.caption).foregroundStyle(Ink.muted)
                    }
                } else if current == nil {
                    Text("No estimate").font(.footnote).foregroundStyle(Ink.muted)
                }
            }.accessibilityElement(children: .combine).accessibilityIdentifier("fitness.\(metric.rawValue).value")
            FitnessTimeline(history: history, metric: metric, values: data, index: index, cursor: $cursor)
            if age, let current, let years = profile?.years(on: history.days[index].date, clock: history.clock),
               (20...80).contains(years) {
                FitnessRuler(estimate: current, profile: years).padding(.top, 6)
            }
            if !age, let band = history.oxygenBand {
                let low = number(band.lower), high = number(band.upper)
                let range = low == high ? low : "\(low)–\(high)"
                row {
                    HStack(spacing: 7) {
                        Rectangle().fill(Ink.blue.opacity(0.35)).frame(width: 15, height: 10)
                        Text("Your usual range").foregroundStyle(Ink.muted)
                    }
                    if type < .xxLarge { Spacer(minLength: 0) }
                    Text(range).monospacedDigit()
                }
                .padding(.top, 6).font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Your usual range, \(range) mL/kg/min. Middle 80 percent of \(band.count) estimates in the last 90 days.")
                .accessibilityIdentifier("fitness.oxygen.range")
            }
        }
        .padding(.bottom, 18).overlay(alignment: .bottom) { InsightRule() }
    }

    private func contributions(_ report: FitnessEstimate) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What shaped your fitness age").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
            ForEach([Measure.restingHR, .strain]) { field in
                let years = field == .restingHR ? report.restingHRYears : report.activityYears
                let range = max(1, abs(report.restingHRYears), abs(report.activityYears))
                VStack(spacing: 5) {
                    Reading(field == .restingHR ? "Resting heart rate" : "Activity", number(years, signed: true) + " yr")
                    Canvas { context, size in
                        let center = size.width / 2
                        let offset = years / range * center
                        let bar = CGRect(x: min(center, center + offset), y: 3, width: abs(offset), height: 4)
                        context.fill(Path(roundedRect: bar, cornerRadius: 2), with: .color(field == .restingHR ? Ink.coral : Ink.blue))
                        context.fill(Path(CGRect(x: center - 0.5, y: 0, width: 1, height: size.height)), with: .color(.white))
                    }.frame(height: 10).accessibilityHidden(true)
                }
            }
            Text("Contributions before the 20–80 age limit.").font(.caption).foregroundStyle(Ink.muted)
        }.panel()
    }

    private func inputs(_ index: Int) -> some View {
        let days = history.inputs(through: index)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Previous 7 days").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
            if let first = days.first, let last = days.last {
                Text("\(first.date, format: .dateTime.month(.abbreviated).day()) – \(last.date, format: .dateTime.month(.abbreviated).day())")
                    .font(.footnote).foregroundStyle(Ink.muted)
            }
            ForEach([Measure.restingHR, .strain]) { metric in
                let count = days.compactMap { FitnessHistory.eligible($0, metric) }.count
                let name = metric == .strain ? "Strain" : "Resting heart rate"
                VStack(alignment: .leading, spacing: 7) {
                    Reading(name, "\(count)/7 days")
                    HStack(spacing: 5) {
                        ForEach(days) { day in
                            let value = FitnessHistory.eligible(day, metric)
                            VStack(spacing: 5) {
                                Capsule().fill(value == nil ? Color.white.opacity(0.13) : Ink.tint(metric)).frame(height: 4)
                                if !type.isAccessibilitySize {
                                    Text(units.value(value, metric)).font(.caption.monospacedDigit())
                                        .foregroundStyle(value == nil ? Ink.muted : Color.white)
                                        .lineLimit(1).minimumScaleFactor(0.65)
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(day.date, format: .dateTime.weekday().day()), \(name), \(value == nil ? "No reading" : units.value(value, metric, units: true))")
                        }
                    }
                }
            }
        }.panel()
    }

    private func requirements(day: Date) -> some View {
        let years = profile?.years(on: day, clock: history.clock)
        let sex = ["male", "female"].contains(profile?.sex.lowercased() ?? "")
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Profile").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                Spacer()
                if let onProfile {
                    Button("Edit profile", action: onProfile)
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                        .accessibilityIdentifier("fitness.edit")
                }
            }
            Reading("Age", years.map { (20...80).contains($0) ? "\($0) years" : "Outside 20–80" } ?? "Missing")
            Reading("Sex coefficient", sex ? "Available" : "Missing")
            Reading("Waist for VO₂ max", hasWaist ? "Available" : "Missing")
        }
        .padding(.bottom, 16).overlay(alignment: .bottom) { InsightRule() }
    }
}
#endif
