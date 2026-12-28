#if os(iOS)
import Foundation
import HealthKit

extension AppleHealth {
    private func quantity(_ field: HealthFeed) throws -> HKQuantityType {
        guard HealthFeed.reads.contains(field), let type = field.types.first as? HKQuantityType else {
            throw HealthFailure.invalid
        }
        return type
    }

    private func filter(_ start: Date, _ end: Date?) -> NSPredicate {
        NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate), otherSources
        ])
    }

    func delta(_ field: HealthFeed, since: Date, cursor: Data?) async throws -> HealthDelta {
        let prior = try cursor.map { data -> HKQueryAnchor in
            guard let anchor = try NSKeyedUnarchiver.unarchivedObject(ofClass: HKQueryAnchor.self, from: data)
            else { throw HealthFailure.invalid }
            return anchor
        }
        let predicate = HKSamplePredicate.quantitySample(type: try quantity(field), predicate: filter(since, nil))
        let query = HKAnchoredObjectQueryDescriptor(predicates: [predicate], anchor: prior, limit: 512)
        let page = try await query.result(for: store)
        try Task.checkCancellation()
        let cursor = try NSKeyedArchiver.archivedData(withRootObject: page.newAnchor, requiringSecureCoding: true)
        return HealthDelta(touched: page.addedSamples.map(\.startDate), deletion: !page.deletedObjects.isEmpty,
                           cursor: cursor, more: page.addedSamples.count + page.deletedObjects.count >= 512)
    }

    func readings(_ fields: Set<HealthFeed>, from: Date, to: Date, current: Bool) async throws -> HealthReadings {
        let ticket = observation
        let own = HKSource.default().bundleIdentifier
        var result = HealthReadings()
        for field in fields.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard ticket == observation else { throw HealthFailure.session }
            try Task.checkCancellation()
            let start = current && field == .weight ? from.addingTimeInterval(-90 * 86400) : from
            let predicate = HKSamplePredicate.quantitySample(type: try quantity(field), predicate: filter(start, to))
            var reduction = Reduction(field)
            func collect(_ samples: [HKQuantitySample]) {
                for sample in samples where sample.startDate >= start && sample.startDate < to {
                    let revision = sample.sourceRevision
                    let source = Origin(bundle: revision.source.bundleIdentifier, product: revision.productType ?? "")
                    guard source.supported(own: own, model: sample.device?.model,
                                           manual: sample.metadata?[HKMetadataKeyWasUserEntered] as? Bool == true) else { continue }
                    let value = field.displayed(sample.quantity.doubleValue(for: field.unit))
                    reduction.add(Reading(value: value, date: sample.startDate, origin: source))
                }
            }
            if field == .dailyPulse {
                // Explicit one-day aggregate. Only a single page is retained.
                guard fields.count == 1, to.timeIntervalSince(from) <= 26 * 3600 else { throw HealthFailure.invalid }
                var anchor: HKQueryAnchor?
                var budget = PulseBudget()
                while true {
                    let query = HKAnchoredObjectQueryDescriptor(predicates: [predicate], anchor: anchor, limit: PulseBudget.page)
                    let page = try await query.result(for: store)
                    try Task.checkCancellation()
                    guard ticket == observation, page.deletedObjects.isEmpty else { throw HealthFailure.incomplete }
                    let more = try budget.consume(page.addedSamples.count)
                    collect(page.addedSamples)
                    if !more { break }
                    guard anchor != page.newAnchor else { throw HealthFailure.incomplete }
                    anchor = page.newAnchor
                }
            } else {
                let query = HKSampleQueryDescriptor(predicates: [predicate], sortDescriptors: [], limit: 4097)
                let samples = try await query.result(for: store)
                guard ticket == observation, samples.count <= 4096 else { throw HealthFailure.incomplete }
                collect(samples)
            }
            result.rows[field] = reduction.result
        }
        return result
    }
}
#endif
