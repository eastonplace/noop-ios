import Foundation

/// The weekly strip and its detail share the same local-day boundaries. Only
/// explicitly matched plan items advance progress. All recordings contribute time.
struct WeekBalance {
    enum Kind: String, CaseIterable {
        case lift = "Lifting", cardio = "Cardio", other = "Other"

        init(_ sport: String, isLift: Bool = false) {
            if isLift {
                self = .lift
                return
            }
            switch TrainingIndex.family(sport) {
            case "lift": self = .lift
            case "run", "walk", "cycle", "row", "hiit", "hiking", "elliptical", "open-water swim",
                 "pool swim", "skiing", "snowboarding", "dancing", "boxing", "soccer", "basketball",
                 "badminton", "tennis", "squash", "racquetball", "pickleball", "padel":
                self = .cardio
            default: self = .other
            }
        }
    }

    struct Day {
        var logged = Set<Kind>()
        var count = 0
        var pending = false
    }

    var days: [Date: Day] = [:]
    var seconds: [Kind: Double] = [:]
    var meters = 0.0
    var runMeters = 0.0
    var volumeKg = 0.0
    var completed = 0
    var scheduled = 0
    var workouts = 0
    var minutesPlanned: [Kind: Int] = [:]
    var unloggedDays = 0

    init(start: Date, records: ArraySlice<TrainingSummary>, plans: [TrainingPlan],
         active: UUID?, calendar: Calendar, now: Date = .now) {
        guard let end = calendar.date(byAdding: .day, value: 7, to: start) else { return }
        for record in records where start <= record.start && record.start < end {
            let date = calendar.startOfDay(for: record.start)
            let kind = Kind(record.sport, isLift: record.isLift)
            days[date, default: Day()].logged.insert(kind)
            days[date, default: Day()].count += 1
            workouts += 1
            if record.seconds.isFinite, record.seconds > 0 { seconds[kind, default: 0] += record.seconds }
            if record.meters.isFinite, record.meters > 0 { meters += record.meters }
            if kind == .cardio, TrainingIndex.family(record.sport) == "run",
               record.meters.isFinite, record.meters > 0 { runMeters += record.meters }
            if record.volumeKg.isFinite, record.volumeKg > 0 { volumeKg += record.volumeKg }
        }
        for plan in plans {
            let date = plan.scheduledDate(in: calendar)
            guard start <= date, date < end else { continue }
            scheduled += 1
            if plan.completedID != nil {
                completed += 1
            } else if plan.id != active {
                days[calendar.startOfDay(for: date), default: Day()].pending = true
            }
            if let minutes = plan.minutes, (1...1440).contains(minutes) {
                minutesPlanned[Kind(plan.sport ?? "lift"), default: 0] += minutes
            }
        }
        let today = calendar.startOfDay(for: now)
        for offset in 0..<7 {
            if let date = calendar.date(byAdding: .day, value: offset, to: start),
               date < today, (days[date]?.count ?? 0) == 0 { unloggedDays += 1 }
        }
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic

    extension WeekBalance.Kind {
        var tint: Color {
            switch self {
            case .lift: .white
            case .cardio: NOOPInk.comparison
            case .other: Ink.secondary
            }
        }
    }

    struct WeeklyBreakdown: View {
        let balance: WeekBalance
        let units: Units
        @State private var expanded = false
        @Environment(\.dynamicTypeSize) private var size

        private var sections: [WeekBalance.Kind] {
            WeekBalance.Kind.allCases.filter { balance.seconds[$0] != nil || balance.minutesPlanned[$0] != nil }
        }

        var body: some View {
            if balance.workouts > 0 || balance.scheduled > 0 {
                VStack(alignment: .leading, spacing: 0) {
                    Button { expanded.toggle() } label: {
                        HStack(spacing: 8) {
                            let layout = size >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) :
                                AnyLayout(HStackLayout(spacing: 14))
                            if expanded || balance.seconds.isEmpty { Text("Weekly breakdown").foregroundStyle(.white) }
                            layout {
                                ForEach(sections.filter { !expanded && balance.seconds[$0] != nil }, id: \.self) { kind in
                                    HStack(spacing: 5) {
                                        Circle().fill(kind.tint).frame(width: 6, height: 6)
                                        Text(kind.rawValue)
                                        Text(duration(kind)).foregroundStyle(.white)
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                            if balance.scheduled > 0 {
                                Text("\(balance.completed)/\(balance.scheduled) done")
                                    .accessibilityLabel("\(balance.completed) of \(balance.scheduled) planned workouts completed")
                            }
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .font(.footnote).foregroundStyle(Ink.secondary)
                        .frame(minHeight: 44).contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("train.week.summary")
                    .accessibilityHint(expanded ? "Hide weekly breakdown" : "Show weekly breakdown")
                    if expanded {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(sections, id: \.self) { kind in
                                VStack(spacing: 7) {
                                    HStack {
                                        Text(kind.rawValue).fontWeight(.medium)
                                        Spacer()
                                        Text(duration(kind))
                                        if let target = balance.minutesPlanned[kind] {
                                            Text("· \(Language.duration(minutes: Double(target))) planned")
                                                .foregroundStyle(Ink.secondary)
                                        }
                                    }
                                    GeometryReader { box in
                                        let scale = max(1, balance.seconds.values.max() ?? 0, Double(balance.minutesPlanned.values.max() ?? 0) * 60)
                                        let width = box.size.width
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(Ink.rule)
                                            Capsule().fill(kind.tint).frame(width: width * (balance.seconds[kind] ?? 0) / scale)
                                            if let target = balance.minutesPlanned[kind] {
                                                Capsule().fill(.white).frame(width: 2, height: 11)
                                                    .background(.black, in: Capsule().inset(by: -1.5))
                                                    .offset(x: (width - 2) * Double(target) * 60 / scale)
                                            }
                                        }.frame(height: 5)
                                    }.frame(height: 5).accessibilityHidden(true)
                                }
                            }
                            if !detail.isEmpty {
                                Text(detail).font(.footnote).foregroundStyle(Ink.secondary)
                            }
                        }
                        .font(.subheadline).padding(.vertical, 8)
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("train.week.details")
                    }
                }
                .monospacedDigit()
                .overlay(alignment: .bottom) { Divider() }
            }
        }

        private func duration(_ kind: WeekBalance.Kind) -> String {
            let seconds = balance.seconds[kind] ?? 0
            if seconds < 60 { return seconds > 0 ? "<1 min" : "0 min" }
            return Language.duration(minutes: seconds / 60)
        }

        private var detail: String {
            var parts = [String]()
            if balance.runMeters >= 10 {
                parts.append(units.distance(balance.runMeters) + " " + units.distanceUnit + " run")
            }
            if balance.unloggedDays > 0 {
                parts.append(balance.unloggedDays == 1 ? "1 day without a workout" : "\(balance.unloggedDays) days without workouts")
            }
            if balance.scheduled > 0 {
                parts.append("\(balance.completed) of \(balance.scheduled) planned workouts complete")
            }
            return parts.joined(separator: " · ")
        }
    }
#endif
