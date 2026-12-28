import Foundation
import NOOPLogic
import NOOPStorage

struct TrendCard: Codable, Sendable, Equatable {
    struct Reading: Codable, Sendable, Equatable, Identifiable {
        var id: String { day }
        let day: String
        let value: Double?
    }
    let measure: Measure
    let days: [Reading]

    init?(measure: Measure, through end: String, count: Int, rows: [DaySummary]) {
        guard (2...30).contains(count) else { return nil }
        let clock = DayClock(.gmt)
        guard let anchor = clock.start(end) else { return nil }
        var values = [String: Double]()
        for row in rows { values[row.day] = row.read(measure) }
        let points = (1-count...0).map { offset in
            let key = clock.key(clock.shifted(anchor, by: offset))
            return Reading(day: key, value: values[key])
        }
        guard points.compactMap(\.value).count >= 2 else { return nil }
        self.measure = measure
        self.days = points
    }
}

#if os(iOS)
import Charts
import SwiftUI

struct TrendPanel: View {
    let card: TrendCard
    @State private var selected: String?

    var body: some View {
        let highlight = selected.flatMap { key in card.days.first { $0.day == key } }
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack { title; Spacer(); detail(highlight) }
                VStack(alignment: .leading) { title; detail(highlight) }
            }
            Chart(card.days) { reading in
                if let value = reading.value {
                    BarMark(x: .value("Day", reading.day), y: .value(card.measure.label, value),
                            width: .ratio(0.58))
                        .cornerRadius(2)
                        .foregroundStyle(tint(value).opacity(selected == nil || reading.day == selected ? 1 : 0.36))
                        .accessibilityLabel(reading.day)
                        .accessibilityValue(card.measure.display(value))
                }
            }
            .chartXScale(domain: card.days.map(\.day))
            .chartXAxis(.hidden)
            .chartXSelection(value: $selected)
            .frame(height: 126)
            HStack {
                Text(card.days.first?.day ?? "")
                Spacer()
                Text(card.days.last?.day ?? "")
            }.font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
        }
        .padding(.vertical, 10)
    }

    private func tint(_ value: Double) -> Color {
        switch card.measure {
        case .sleep, .sleepMinutes, .rem, .deep, .sleepDebt: Color(red: 0.53, green: 0.67, blue: 0.78)
        case .heartRate, .restingHR: Color(red: 1, green: 0.14, blue: 0.26)
        case .strain, .trainingLoad: Color(red: 0, green: 0.62, blue: 1)
        case .recovery:
            switch RecoveryBand(value) {
            case .low: Color(red: 1, green: 0.14, blue: 0.26)
            case .moderate: Color(red: 1, green: 0.87, blue: 0.04)
            case .high: Color(red: 0.13, green: 0.84, blue: 0.29)
            case nil: Ink.muted
            }
        default: Color.white
        }
    }

    private var title: some View { Text(card.measure.label).font(.body.weight(.medium)) }
    private func detail(_ item: TrendCard.Reading?) -> some View {
        Text(item.map { "\($0.day) · \($0.value.map(card.measure.display) ?? "No reading")" } ?? "Touch a day")
            .font(.caption.monospacedDigit()).foregroundStyle(Ink.muted)
    }
}
#endif
