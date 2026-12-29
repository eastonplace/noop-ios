import Foundation
import NOOPLogic

/// Pair a morning score with that night's sleep, or with the preceding civil day's strain.
/// Both observations must be in the selected window and after any baseline reset.
struct RecoveryComparison {
    enum Factor: String, CaseIterable { case sleep = "Sleep", strain = "Prior strain" }
    struct Sample: Identifiable {
        let id: String
        let date: Date
        let input: Double
        let recovery: Double
    }

    struct Group {
        let count: Int
        let mean: Double?

        init(_ values: [Double]) {
            count = values.count
            mean = count < 4 ? nil : values.reduce(0, +) / Double(count)
        }
    }

    let samples: [Sample]
    let cuts: [Double]
    let defaultIndex: Int

    init(data: InsightSnapshot, factor: Factor, days: Int, units: DisplayUnits) {
        let window = data.qualified.suffix(days)
        let observations = window.indices.compactMap { index -> Sample? in
            let day = window[index]
            guard let recovery = day.value(.recovery) else { return nil }
            let input: Double
            switch factor {
            case .sleep:
                guard let minutes = day.value(.sleepMinutes) else { return nil }
                input = minutes.rounded()
            case .strain:
                guard index > window.startIndex else { return nil }
                let prior = window[index - 1]
                guard data.clock.key(data.clock.shifted(day.date, by: -1)) == prior.id,
                      let strain = prior.value(.strain) else { return nil }
                // Group using the same precision and scale the wearer sees.
                let scale = units.strain100 ? 1.0 : 10.0
                input = (units.converted(strain, .strain) * scale).rounded() / scale
            }
            return Sample(id: day.id, date: day.date, input: input, recovery: recovery)
        }
        samples = observations
        let values = observations.map(\.input).sorted()
        // Every position on the slider moves at least one reading to the other group.
        let indices = values.indices.dropFirst().filter { values[$0] > values[$0 - 1] }
        cuts = indices.map { values[$0] }
        defaultIndex = indices.indices.min { abs(indices[$0] * 2 - values.count) < abs(indices[$1] * 2 - values.count) } ?? 0
    }

    func groups(at cutoff: Double) -> (below: Group, above: Group) {
        (Group(samples.compactMap { $0.input < cutoff ? $0.recovery : nil }),
         Group(samples.compactMap { $0.input >= cutoff ? $0.recovery : nil }))
    }
}
