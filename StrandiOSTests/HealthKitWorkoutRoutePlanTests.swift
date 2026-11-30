import Foundation
import HealthKit
import XCTest
import WorkoutRouteExport
import WhoopStore
@testable import NOOP

final class HealthKitWorkoutRoutePlanTests: XCTestCase {
    func testWorkoutReplayWaitsForRoutePermissionAfterAnExportAttempt() {
        for status in [HKAuthorizationStatus.notDetermined, .sharingDenied] {
            XCTAssertTrue(HealthKitRouteWritebackHistory.cleanupCanProceed(status: status, hasAttemptedWrite: false))
            XCTAssertFalse(HealthKitRouteWritebackHistory.cleanupCanProceed(status: status, hasAttemptedWrite: true))
        }
        XCTAssertTrue(HealthKitRouteWritebackHistory.cleanupCanProceed(status: .sharingAuthorized, hasAttemptedWrite: true))
    }

    func testRouteAttemptMarkerPersistsBeforeCleanupDependsOnPermission() throws {
        let suite = "health-route-history-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(HealthKitRouteWritebackHistory.hasAttemptedWrite(defaults: defaults))
        try HealthKitRouteWritebackHistory.recordAttempt(defaults: defaults)
        XCTAssertTrue(HealthKitRouteWritebackHistory.hasAttemptedWrite(defaults: defaults))
        try HealthKitRouteWritebackHistory.recordAttempt(defaults: defaults)
        XCTAssertTrue(HealthKitRouteWritebackHistory.hasAttemptedWrite(defaults: defaults))
    }

    private let start = 1_735_689_600
    private let owner = HistoricalCursorScope(deviceId: "strap-a", lineage: "lineage-a", cursorEpoch: 2)

    private func workout(source: String = "manual") -> WorkoutRow {
        .init(startTs: start, endTs: start + 200, sport: "Running", source: source,
              durationS: 200, energyKcal: nil, avgHr: nil, maxHr: nil, strain: nil,
              distanceM: 100, zonesJSON: nil, notes: nil)
    }

    private var points: [RecordedRoutePoint] {
        [.init(latitude: 40, longitude: -73, timestampMs: Int64(start) * 1_000, horizontalAccuracyM: 4),
         .init(latitude: 40.0001, longitude: -73, timestampMs: Int64(start + 10) * 1_000, horizontalAccuracyM: 5)]
    }

    private var route: WorkoutRoute {
        .init(segmentPolylines: [RouteMath.encode(points.map { .init($0.latitude, $0.longitude) })],
              distanceM: 100, pointSegments: [points], ownerScope: owner)
    }

    func testRouteOwnershipSurvivesPersistenceWithItsMeasurements() throws {
        let key = RouteStore.key(startTs: start, sport: "Running")
        let encoded = try XCTUnwrap(RouteStore.encodeMap([key: route]))
        let restored = try XCTUnwrap(RouteStore.decodeMap(encoded)[key])
        XCTAssertEqual(restored.ownerScope, owner)
        XCTAssertEqual(restored.pointSegments, [points])
        XCTAssertEqual(HealthKitBridge.workoutRoutePlans([workout()], routes: [key: restored],
            sourceOwners: [key: owner])[key], [points])
    }

    func testPlansOnlyMeasuredNOOPRouteForItsWorkoutKey() {
        let key = RouteStore.key(startTs: start, sport: "Running")
        XCTAssertEqual(HealthKitBridge.workoutRoutePlans([workout()], routes: [key: route], sourceOwners: [key: owner])[key], [points])
        XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout(source: "apple-health")], routes: [key: route], sourceOwners: [key: owner]).isEmpty)
        XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout()], routes: ["other": route], sourceOwners: [key: owner]).isEmpty)
    }

    func testAutomaticExportRequiresMatchingSourceLineageAndEpoch() {
        let key = RouteStore.key(startTs: start, sport: "Running")
        for wrongOwner in [
            HistoricalCursorScope(deviceId: "strap-b", lineage: owner.lineage, cursorEpoch: owner.cursorEpoch),
            HistoricalCursorScope(deviceId: owner.deviceId, lineage: "repaired-lineage", cursorEpoch: owner.cursorEpoch),
            HistoricalCursorScope(deviceId: owner.deviceId, lineage: owner.lineage, cursorEpoch: owner.cursorEpoch + 1),
        ] {
            XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout()], routes: [key: route],
                sourceOwners: [key: wrongOwner]).isEmpty)
        }
        var unowned = route
        unowned.ownerScope = nil
        XCTAssertTrue(unowned.hasExportableMeasurements, "Manual GPX/FIT export remains available")
        XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout()], routes: [key: unowned],
            sourceOwners: [key: owner]).isEmpty)
        XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout(source: "whoop")], routes: [key: route],
            sourceOwners: [key: owner]).isEmpty)
    }

    func testLegacyAndMismatchedMapsNeverGainGuessedRouteSamples() {
        let key = RouteStore.key(startTs: start, sport: "Running")
        let legacy = WorkoutRoute(polyline: route.polyline, distanceM: route.distanceM)
        XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout()], routes: [key: legacy], sourceOwners: [key: owner]).isEmpty)
        var corrupt = route
        corrupt.pointSegments = [[
            .init(latitude: 50, longitude: 10, timestampMs: Int64(start) * 1_000, horizontalAccuracyM: 5),
            .init(latitude: 50.001, longitude: 10, timestampMs: Int64(start + 10) * 1_000, horizontalAccuracyM: 5),
        ]]
        XCTAssertTrue(HealthKitBridge.workoutRoutePlans([workout()], routes: [key: corrupt], sourceOwners: [key: owner]).isEmpty)
    }
}
