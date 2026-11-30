import XCTest
@testable import NOOP

@MainActor
final class BackgroundOffloadRescoreAdmissionTests: XCTestCase {
    private let completed = HistoricalPipelineRuntimeResult(
        admittedReceipts: 1, completedWork: 1, deferredWork: 0,
        pendingWork: 0, alreadyRunning: false)
    private let empty = HistoricalPipelineRuntimeResult(
        admittedReceipts: 0, completedWork: 0, deferredWork: 0,
        pendingWork: 0, alreadyRunning: false)

    func testSpacedReceiptRemainsPendingAndRunsAtBoundaryAfterRelaunch() async throws {
        let suite = "BackgroundOffloadRescoreAdmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var seconds = 1_000.0
        let first = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: seconds) })
        var pendingReceipts = 1
        var runs = 0
        var scheduled = 0
        let drain: () async -> HistoricalPipelineRuntimeResult = {
            pendingReceipts = 0
            runs += 1
            return self.completed
        }
        _ = await first.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: { scheduled += 1 }, log: { _ in }, operation: drain)
        XCTAssertEqual(runs, 1)

        seconds += 600
        pendingReceipts = 1
        let relaunched = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: seconds) })
        let outcome = await relaunched.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: { scheduled += 1 }, log: { _ in }, operation: drain)
        let deferred = outcome.result
        XCTAssertEqual(runs, 1)
        XCTAssertEqual(pendingReceipts, 1, "deferral must not consume or acknowledge committed receipts")
        XCTAssertEqual(deferred.deferredWork, 1)
        XCTAssertNil(deferred.pendingWork, "unread durable state must not be reported empty")
        XCTAssertEqual(HistoricalScoringBackgroundTaskRegistrar.completionDisposition(for: deferred), .retry)
        XCTAssertTrue(outcome.deferredForOffloadSpacing)
        XCTAssertFalse(outcome.shouldSignalBroadMaintenance(requested: true),
                       "a spaced offload must not run broad CPU work ahead of its unadmitted receipts")

        seconds += 1_200
        _ = await relaunched.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: { scheduled += 1 }, log: { _ in }, operation: drain)
        XCTAssertEqual(runs, 2)
        XCTAssertEqual(pendingReceipts, 0)
        XCTAssertEqual(scheduled, 3, "both active passes and the deferral must preserve the recovery wake")
    }

    func testForegroundGrantAndExplicitRepairBypassSpacing() async throws {
        let suite = "BackgroundOffloadRescoreAdmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let admission = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) })
        var runs = 0
        let drain: () async -> HistoricalPipelineRuntimeResult = { runs += 1; return self.completed }
        for (background, grant, trigger) in [
            (true, false, RescoreBackgroundPolicy.Trigger.offload),
            (false, false, .offload),
            (true, true, .offload),
            (true, false, .durablePipeline),
        ] {
            let outcome = await admission.run(isBackground: background, trigger: trigger, hasBackgroundGrant: grant,
                sourceContext: "source-A", scheduleFallback: {}, log: { _ in }, operation: drain)
            XCTAssertFalse(outcome.deferredForOffloadSpacing)
            XCTAssertTrue(outcome.shouldSignalBroadMaintenance(requested: true))
            XCTAssertFalse(outcome.shouldSignalBroadMaintenance(requested: false),
                           "a processing task's explicit maintenance exclusion stays effective")
        }
        XCTAssertEqual(runs, 4)
    }

    func testRunningPassKeepsTheCoalescedFollowupSignal() async throws {
        let suite = "BackgroundOffloadRescoreAdmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let admission = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) })
        var followupRan = false
        _ = await admission.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: {}, log: { _ in }) {
                _ = await admission.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
                    sourceContext: "source-A", scheduleFallback: {}, log: { _ in }) {
                        followupRan = true
                        return self.completed
                    }
                return self.completed
            }
        XCTAssertTrue(followupRan)
    }

    func testMaintenanceRuntimeOwnerKeepsOffloadFollowup() async throws {
        let suite = "BackgroundOffloadRescoreAdmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let admission = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) })
        _ = await admission.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: {}, log: { _ in }) { self.completed }
        var ran = false
        _ = await admission.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", runtimePassInProgress: true, scheduleFallback: {}, log: { _ in }) {
                ran = true
                return self.completed
            }
        XCTAssertTrue(ran, "a direct maintenance drain owns the same lossless gate")
    }

    func testSourceResetDuringAnEmptyPassDoesNotRestoreRetiredTimingMetadata() async throws {
        let suite = "BackgroundOffloadRescoreAdmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let admission = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) })
        _ = await admission.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: {}, log: { _ in }) { self.completed }
        _ = await admission.run(isBackground: false, trigger: .durablePipeline, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: {}, log: { _ in }) {
                admission.reset()
                return self.empty
            }
        XCTAssertNil(defaults.data(forKey: BackgroundOffloadRescoreAdmission.attemptKey))
    }

    func testEmptyLaunchDoesNotDelayFirstRealOffloadAndSourceReplacementBypassesOldClock() async throws {
        let suite = "BackgroundOffloadRescoreAdmissionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let admission = BackgroundOffloadRescoreAdmission(defaults: defaults, now: { Date(timeIntervalSince1970: 1_000) })
        _ = await admission.run(isBackground: true, trigger: .durablePipeline, hasBackgroundGrant: false,
            sourceContext: "source-A", scheduleFallback: {}, log: { _ in }) { self.empty }
        XCTAssertNil(defaults.data(forKey: BackgroundOffloadRescoreAdmission.attemptKey))
        var runs = 0
        for source in ["source-A", "source-B"] {
            _ = await admission.run(isBackground: true, trigger: .offload, hasBackgroundGrant: false,
                sourceContext: source, scheduleFallback: {}, log: { _ in }) {
                    runs += 1
                    return self.completed
                }
        }
        XCTAssertEqual(runs, 2)
    }
}
