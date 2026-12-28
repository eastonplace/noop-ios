import Foundation
import NOOPPipeline
import NOOPStorage

/// One opaque owner for every Health sync ID, route, and review lookup.
/// Keep the original library's deployed keys. A restored copy never claims
/// them, even if both libraries contain the same profile and workout UUID.
struct HealthScope: Sendable {
    let prefix: String
    var workoutPrefix: String { prefix + ".workout." }

    init(_ session: SourceSession) {
        if let library = session.store.restoredLibraryID {
            prefix = "noop3.r." + Data((library + "." + session.id).utf8).contentID
        } else {
            prefix = "noop3." + Data(session.id.utf8).contentID
        }
    }

    func workoutID(_ key: String) -> UUID? {
        let owner = workoutPrefix
        guard key.hasPrefix(owner) else { return nil }
        return UUID(uuidString: String(key.dropFirst(owner.count)))
    }
}

/// One day of dense data, including a possible extra hour at a time change.
struct PulseBudget {
    static let page = 512
    private var remaining = 192 * page

    mutating func consume(_ count: Int) throws -> Bool {
        guard (0...Self.page).contains(count), count <= remaining else { throw HealthFailure.incomplete }
        remaining -= count
        return count == Self.page
    }
}

struct SharedWorkout: Sendable, Identifiable, Equatable {
    let id: UUID
    let start, end: Date
    let repeated: Bool

    enum Status: String, Sendable {
        case matched = "Times match"
        case changed = "Times differ"
        case missing = "No local match"
        case repeated = "Multiple Health entries"
    }

    func status(local: DateInterval?) -> Status {
        guard !repeated else { return .repeated }
        guard let local else { return .missing }
        return abs(start.timeIntervalSince(local.start)) < 1 && abs(end.timeIntervalSince(local.end)) < 1
            ? .matched : .changed
    }
}

struct WorkoutComparison: Sendable, Identifiable {
    let id: UUID
    let start: Date
    let status: SharedWorkout.Status
}

#if os(iOS)
import HealthKit

extension AppleHealth {
    func sharedWorkouts(from start: Date, to end: Date, scope: HealthScope) async throws -> [SharedWorkout] {
        let predicate = NSCompoundPredicate(andPredicateWithSubpredicates: [
            HKQuery.predicateForObjects(from: HKSource.default()),
            HKQuery.predicateForSamples(withStart: start, end: end, options: .strictStartDate)
        ])
        let query = HKSampleQueryDescriptor(predicates: [.workout(predicate)], sortDescriptors: [], limit: 257)
        let ticket = observation
        let rows = try await query.result(for: store)
        guard ticket == observation, rows.count <= 256 else { throw HealthFailure.incomplete }
        var found = [UUID: SharedWorkout]()
        for row in rows where row.startDate >= start && row.startDate < end {
            guard let key = row.metadata?[HKMetadataKeySyncIdentifier] as? String,
                  let id = scope.workoutID(key) else { continue }
            found[id] = SharedWorkout(id: id, start: row.startDate, end: row.endDate, repeated: found[id] != nil)
        }
        return found.values.sorted { $0.start > $1.start }
    }
}
#endif
