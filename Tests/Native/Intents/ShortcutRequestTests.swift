#if targetEnvironment(simulator)
import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOP

@MainActor
struct ShortcutRequestTests {
    @Test func connectingStartsOnceAfterVerificationAndNeverDuplicatesAnAutomaticSync() async throws {
        let id = UUID()
        var phase = ShortcutSync.Phase.waiting(id)
        var starts = 0
        var verified = false
        let outcome = try await ShortcutSync.run(device: id, inspect: {
            defer { phase = .ready(id) }
            return phase
        }, verify: { verified = true }, start: {
            #expect(verified)
            starts += 1
            return true
        })
        #expect(outcome == .started)
        for next in [ShortcutSync.Phase.syncing(id), .completed(id)] {
            phase = .ready(id)
            let result = try await ShortcutSync.run(device: id, inspect: { phase },
                                                     verify: { phase = next }, start: { starts += 1; return true })
            #expect(result == (next == .syncing(id) ? .alreadyRunning : .completed))
        }
        #expect(starts == 1)
    }

    @Test func failedOrChangedAuthorizationCannotIssueACommand() async throws {
        let id = UUID()
        var starts = 0
        func request(_ phase: ShortcutSync.Phase, timeout: Duration = .seconds(8),
                     invalidated: ShortcutProblem? = nil) async throws {
            var checked = false
            _ = try await ShortcutSync.run(device: id, timeout: timeout, inspect: {
                if checked, let invalidated { throw invalidated }
                return phase
            }, verify: { checked = true }, start: { starts += 1; return true })
        }
        await #expect(throws: ShortcutProblem.connecting) { try await request(.waiting(id), timeout: .zero) }
        await #expect(throws: ShortcutProblem.strap) { try await request(.waiting(UUID())) }
        await #expect(throws: ShortcutProblem.strap) { try await request(.ready(UUID())) }
        for error in [ShortcutProblem.changed, .autoConnect, .isolated, .busy] {
            await #expect(throws: error) { try await request(.ready(id), invalidated: error) }
        }
        await #expect(throws: CancellationError.self) {
            _ = try await ShortcutSync.run(device: id, inspect: { .ready(id) },
                                            verify: { throw CancellationError() }, start: { starts += 1; return true })
        }
        #expect(starts == 0)
    }

    @Test func latestRouteSkipsPairsThatOnlySpanAPauseOrLostSignal() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let source = try await SourceSession.activate(Source(id: "gaps", model: "WHOOP 4.0"), in: store)
        func run(_ offset: Double, duration: Double = 60) -> TrainingRecord {
            let start = Date(timeIntervalSince1970: 1_755_000_000 + offset)
            let end = start.addingTimeInterval(duration)
            var record = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: start, end: end)
            record.route = [TrainingPoint(date: start, latitude: 1, longitude: 1, accuracy: 2),
                            TrainingPoint(date: end, latitude: 1, longitude: 1.001, accuracy: 2)]
            return record
        }
        let saved = run(0)
        var paused = run(120)
        paused.seconds = 20
        paused.workingPeriods = [DateInterval(start: paused.start, duration: 10),
                                 DateInterval(start: paused.end.addingTimeInterval(-10), duration: 10)]
        for record in [saved, paused, run(240, duration: 180)] { try await source.record(record) }
        let latest = try await ShortcutRoute.latest(in: source) { _ in nil }
        #expect(latest == saved)
        await store.close()
    }

    @Test func latestRouteIncludesOlderRowsAndDoesNotSplitTimestampTies() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let source = try await SourceSession.activate(Source(id: "routes", model: "WHOOP 4.0"), in: store)
        let base = Date(timeIntervalSince1970: 1_755_000_000)
        let routeID = try #require(UUID(uuidString: "00000000-0000-4000-8000-000000000001"))
        var run = TrainingRecord(id: routeID, title: "Run", sport: "Running", start: base,
                                 end: base.addingTimeInterval(60))
        run.route = [TrainingPoint(date: base, latitude: 1, longitude: 1, accuracy: 2),
                     TrainingPoint(date: run.end, latitude: 1, longitude: 1.001, accuracy: 2)]
        try await source.record(run)
        // Keep one exportable route at the oldest end of a group larger than
        // one page. More than 60 newer indoor sessions precede the group.
        for index in 0..<130 {
            let start = base.addingTimeInterval(Double(max(0, index - 64)) * 120)
            let item = StoredWorkout(id: UUID(), start: start, end: start.addingTimeInterval(60),
                                     sport: "Indoor", origin: "test")
            try await store.save(item, for: source.token)
        }
        let latest = try await ShortcutRoute.latest(in: source) { _ in nil }
        #expect(latest == run)
        let next = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4.0"), in: store)
        await #expect(throws: StorageError.staleSource) {
            try await ShortcutRoute.latest(in: source) { _ in nil }
        }
        await #expect(throws: ShortcutProblem.noRoute) {
            try await ShortcutRoute.latest(in: next) { _ in nil }
        }
        await store.close()
    }
}
#endif
