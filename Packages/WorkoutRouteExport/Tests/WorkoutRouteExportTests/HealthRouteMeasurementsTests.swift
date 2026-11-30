import XCTest
@testable import WorkoutRouteExport

final class HealthRouteMeasurementsTests: XCTestCase {
    private func point(_ seconds: Int64, accuracy: Double? = 5) -> RecordedRoutePoint {
        .init(latitude: 40 + Double(seconds) / 100_000, longitude: -73,
              timestampMs: seconds * 1_000, horizontalAccuracyM: accuracy)
    }

    func testPreservesPauseSegmentsAndClipsToEditedWorkoutBounds() {
        let source = [[point(100), point(110), point(120)], [point(200), point(210), point(220)]]
        let segments = HealthRouteMeasurements.segments(source, workoutStart: 110, workoutEnd: 210)
        XCTAssertEqual(segments, [[point(110), point(120)], [point(200), point(210)]])
    }

    func testUnknownAccuracyBreaksTheLineWithoutInventingMeasurements() {
        let source = [[point(100), point(110), point(120, accuracy: nil), point(130), point(140)]]
        XCTAssertEqual(HealthRouteMeasurements.segments(source, workoutStart: 100, workoutEnd: 140),
                       [[point(100), point(110)], [point(130), point(140)]])
    }

    func testRejectsBadTimelinesAndSegmentsTooShortToDraw() {
        XCTAssertTrue(HealthRouteMeasurements.segments([[point(110), point(100)]],
            workoutStart: 100, workoutEnd: 200).isEmpty)
        XCTAssertTrue(HealthRouteMeasurements.segments([[point(100), point(110)]],
            workoutStart: 105, workoutEnd: 200).isEmpty)
        XCTAssertTrue(HealthRouteMeasurements.segments([[point(100), point(110)]],
            workoutStart: .nan, workoutEnd: 200).isEmpty)
    }

    func testFingerprintChangesForMeasurementsAndSegmentBoundaries() {
        let first = [[point(100), point(110)], [point(120), point(130)]]
        XCTAssertNotEqual(HealthRouteMeasurements.fingerprintFields(first),
                          HealthRouteMeasurements.fingerprintFields([first.flatMap { $0 }]))
        let changed = [[point(100, accuracy: 6), point(110)], first[1]]
        XCTAssertNotEqual(HealthRouteMeasurements.fingerprintFields(first),
                          HealthRouteMeasurements.fingerprintFields(changed))
    }
}
