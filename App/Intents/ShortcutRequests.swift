import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPTraining

/// Inspect only the already selected radio. No discovery, connection requests,
/// queued commands or work surviving the invocation.
@MainActor
enum ShortcutSync {
    enum Phase: Equatable { case waiting(UUID), ready(UUID), syncing(UUID), completed(UUID) }
    enum Outcome: Equatable { case started, alreadyRunning, completed }

    static func run(device: UUID, timeout: Duration = .seconds(8),
                    inspect: () throws -> Phase, verify: @MainActor () async throws -> Void,
                    start: () -> Bool) async throws -> Outcome {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        try Task.checkCancellation()
        var phase = try inspect()
        while case .waiting(let id) = phase {
            guard id == device else { throw ShortcutProblem.strap }
            guard ContinuousClock.now < deadline else { throw ShortcutProblem.connecting }
            try await Task.sleep(until: min(deadline, ContinuousClock.now.advanced(by: .milliseconds(250))),
                                 clock: .continuous)
            try Task.checkCancellation()
            phase = try inspect()
        }
        guard phase == .ready(device) || phase == .syncing(device) || phase == .completed(device)
        else { throw ShortcutProblem.strap }
        // Source verification suspends. Inspect consent and the actual radio
        // again after it returns, with no suspension before submitting.
        try await verify()
        try Task.checkCancellation()
        switch try inspect() {
        case .syncing(device): return .alreadyRunning
        case .completed(device): return .completed
        case .ready(device):
            guard phase == .ready(device) else { throw ShortcutProblem.changed }
            guard ContinuousClock.now < deadline else { throw ShortcutProblem.connecting }
            guard start() else { throw ShortcutProblem.strap }
            return .started
        default: throw ShortcutProblem.strap
        }
    }
}

@MainActor
enum ShortcutRoute {
    /// Read headers newest first. Keep only one decoded workout at a time,
    /// and leave the entire oldest timestamp for the next page to avoid
    /// skipping ties where several imports share the same start.
    static func latest(in session: SourceSession,
                       fallback: @MainActor (UUID) async throws -> TrainingRecord?) async throws -> TrainingRecord {
        let epoch = Date(timeIntervalSince1970: 0)
        var before = Date()
        var limit = 64
        while before > epoch {
            try await session.check()
            let rows = try await session.store.workouts(from: epoch, to: before, source: session.id,
                                                        includePayload: false, limit: limit)
            guard let first = rows.first else { break }
            guard let last = rows.last, last.start < before else { throw ShortcutProblem.changed }
            let full = rows.count == limit
            if full, first.start == last.start {
                // A single oversized collision group is exceptional. Never
                // silently skip part of it and return an older route.
                guard limit < 10_000 else { throw ShortcutProblem.duplicateStarts }
                limit = min(10_000, limit * 2)
                continue
            }
            for row in rows.reversed() where !full || row.start > first.start {
                try Task.checkCancellation()
                before = row.start
                let record: TrainingRecord?
                if let saved = try await session.loadRecorded(row.id) { record = saved }
                else { record = try await fallback(row.id) }
                if let record, record.id == row.id, record.route.count >= 2,
                   try await TrainingRouteExport.hasRoute(in: record) {
                    try await session.check()
                    return record
                }
            }
            if !full { break }
            limit = 64
        }
        try await session.check()
        throw ShortcutProblem.noRoute
    }
}
