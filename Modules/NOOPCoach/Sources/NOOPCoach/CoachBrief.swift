import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

/// Short, deterministic widget copy. No source ID, model text, imported labels,
/// notes, history or free-form instructions can cross this boundary.
public struct CoachBrief: Equatable, Sendable {
    public let day: String
    public let evening: Bool
    public var title: String { evening ? "Evening brief" : "Morning brief" }
    public let text: String
    public let evidence: String
    public let generatedAt: Date
    public let expiresAt: Date

    /// Call from the app only after checking surface permissions. Clear any
    /// previous result on nil, failure, revocation or a change of source.
    public static func current(in session: SourceSession, now: Date = .now,
                               clock: DayClock = .init(), units: DisplayUnits = .init()) async throws -> Self? {
        let options = try await CoachStore.shared.options(session)
        guard options.personal, options.widgetBrief == true,
              try await !session.store.requiresReconnect() else { return nil }
        let revision = try await session.store.editRevision(source: session.id)
        let key = clock.key(now)
        guard let row = try await session.store.days(from: key, through: key, source: session.id).first,
              let result = make(row, now: now, clock: clock, units: units) else { return nil }
        try await LocalTools(session: session, clock: clock, training: nil, preferences: options).verify(revision)
        guard try await !session.store.requiresReconnect() else { return nil }
        try await session.check()
        return result
    }

    static func make(_ row: DaySummary, now: Date, clock: DayClock, units: DisplayUnits = .init()) -> Self? {
        let start = clock.start(of: now)
        guard row.day == clock.key(now), let cutoff = clock.occurrence(17 * 60, on: start) else { return nil }
        if let name = row.timeZoneID, name != clock.calendar.timeZone.identifier { return nil }
        if let stamp = row.metrics["asOf"] {
            guard (start.timeIntervalSince1970...now.timeIntervalSince1970).contains(stamp) else { return nil }
        }
        let evening = now >= cutoff
        guard let copy = BriefCopy(row, evening: evening, units: units, now: now, clock: clock),
              copy.action.count <= 68, copy.evidence.count <= 44 else { return nil }
        let end = evening ? clock.shifted(start, by: 1) : cutoff
        return Self(day: row.day, evening: evening, text: copy.action, evidence: copy.evidence,
                    generatedAt: now, expiresAt: min(copy.planExpiry ?? end, end))
    }
}

/// Keep thresholds on 0…21. Convert only the displayed strain and target.
/// Missing measurements are never treated as zero or borrowed from another day.
struct BriefCopy {
    let action: String
    let evidence: String

    private(set) var planExpiry: Date?

    init?(_ day: DaySummary, evening: Bool, units: DisplayUnits = .init(), now: Date = .now, clock: DayClock = .init()) {
        func value(_ metric: Measure, in range: ClosedRange<Double>) -> Double? {
            day.read(metric).flatMap { range.contains($0) ? $0 : nil }
        }
        let recovery = value(.recovery, in: 0...100)
        let strain = value(.strain, in: 0...21)
        let target = day.metrics["target"].flatMap { (0.1...21).contains($0) ? $0 : nil }
        let minutes = value(.sleepMinutes, in: 1...1_440)
        let score = value(.sleep, in: 0...100)
        let need = value(.sleepNeed, in: 180...840)
        let rest = minutes.map { "Sleep " + Language.duration(minutes: $0) }
            ?? score.map { "Sleep " + Measure.sleep.display($0) }
        let readiness = recovery.map { "Recovery " + Measure.recovery.display($0) }
        let load = strain.map { "Strain " + units.value($0, .strain) }
        let goal = target.map { "Target " + units.value($0, .strain) }
        guard recovery != nil || rest != nil || strain != nil else { return nil }

        if evening {
            evidence = [load, strain == nil ? nil : goal, rest, readiness].compactMap { $0 }.prefix(2).joined(separator: " · ")
            if let strain, let target, strain > target * 1.10 {
                action = "Strain is above range. Leave time to wind down."
            } else if let strain, let target, strain >= target * 0.85 {
                action = "Strain is in range. Leave time to wind down."
            } else if let plan = day.tonight(at: now, clock: clock) {
                planExpiry = plan.expires
                action = "Estimated sleep need tonight · \(Language.duration(minutes: Double(plan.minutes)))"
            } else if let strain, let target, strain < target * 0.85 {
                action = "Strain is below range. No need to chase it tonight."
            } else if strain == nil {
                action = "Strain is missing. Sync before reviewing your day."
            } else {
                action = "Review your last activity and set a wind-down time."
            }
        } else {
            evidence = [readiness, rest, load].compactMap { $0 }.prefix(2).joined(separator: " · ")
            let band = RecoveryBand(recovery)
            if band == .low {
                action = "Recovery is low. Consider an easier session."
            } else if let minutes, let need, minutes < need - 30 {
                action = "Sleep fell short of need. Keep your workout flexible."
            } else if recovery == nil {
                action = "Recovery is missing. Sync before planning your session."
            } else if band == .moderate {
                action = "Start with an easy warm-up, then check how you feel."
            } else {
                action = "Check your recent training load before adding intensity."
            }
        }
    }
}
