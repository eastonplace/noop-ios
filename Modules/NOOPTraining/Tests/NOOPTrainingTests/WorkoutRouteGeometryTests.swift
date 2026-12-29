import MapKit
import Testing

@testable import NOOPTraining

struct WorkoutRouteGeometryTests {
    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func fix(_ second: Double, _ lon: Double, lat: Double = 0, segment: Int = 0, accuracy: Double = 3) -> TrainingPoint {
        TrainingPoint(date: base.addingTimeInterval(second), latitude: lat, longitude: lon,
                      segment: segment, accuracy: accuracy)
    }

    private func record(_ points: [TrainingPoint]) -> TrainingRecord {
        var run = TrainingRecord(id: UUID(), title: "", sport: "Running",
                                 start: base, end: base.addingTimeInterval(200_000))
        run.route = points
        return run
    }

    @Test func localOutlineKeepsGapsButNoMapPositionAndBoundsWork() async throws {
        let points = (0..<900).map { i in
            fix(Double(i), -73.986 + Double(i) * 0.00002, lat: 40.72, segment: i < 300 ? 0 : 1)
        }
        var run = record(points)
        let trace = try #require(await WorkoutOutline.make(run))
        #expect(trace.lines.count == 2)
        let all = trace.lines.flatMap { $0 }
        #expect(all.count < 250)
        #expect(all.allSatisfy { (-0.00001...1.00001).contains($0.x) && (-0.00001...1.00001).contains($0.y) })
        #expect(abs((all.first?.x ?? 1) - 0) < 0.00001)
        #expect(abs((all.last?.x ?? 0) - 1) < 0.00001)
        run.sport = "Treadmill"
        #expect(await WorkoutOutline.make(run) == nil)
        #expect(await WorkoutOutline.make(record([])) == nil)
    }

    @Test func disjointRunsStaySeparateEvenWhenSegmentIDsRepeat() throws {
        var run = record([
            fix(0, 0), fix(1, 0.00001),
            fix(2, 0.00002, segment: 1), fix(3, 0.00003, segment: 1),
            fix(4, 0.00004), fix(5, 0.00005),
            fix(6, 0.00006), fix(7, 0.00007), fix(8, 0.00008)
        ])
        run.workingPeriods = [
            DateInterval(start: base, duration: 5),
            DateInterval(start: base.addingTimeInterval(7), duration: 1)
        ]
        let plot = try WorkoutRouteGeometry(run)
        #expect(plot.lines.map(\.count) == [2, 2, 2, 2])
        #expect(abs(plot.lines[3][0].coordinate.longitude - 0.00007) < 1e-8)
    }

    @Test func pauseWithoutAnIntermediateFixStillBreaksTheLine() throws {
        var run = record([fix(0, 0), fix(1, 0.00001), fix(10, 0.00002), fix(11, 0.00003)])
        run.workingPeriods = [
            DateInterval(start: base, duration: 1),
            DateInterval(start: base.addingTimeInterval(10), duration: 1)
        ]
        #expect(try WorkoutRouteGeometry(run).lines.map(\.count) == [2, 2])
    }

    @Test func invalidFixesAndOutliersCannotStretchOrBridgeTheCourse() throws {
        for bad in [
            fix(2, .nan), fix(2, .infinity), fix(2, -181), fix(2, 0, lat: .nan), fix(2, 0, lat: 91),
            fix(2, 0, lat: 90), fix(2, 0, accuracy: -1), fix(2, 0, accuracy: 51), fix(2, 0, accuracy: .nan),
            fix(.nan, 0), fix(-1, 0), fix(200_001, 0), fix(2, -60)
        ] {
            let run = record([fix(0, 0), fix(1, 0.00001), bad, fix(3, 0.00003), fix(4, 0.00004)])
            let plot = try WorkoutRouteGeometry(run)
            #expect(plot.lines.map(\.count) == [2, 2])
            #expect(plot.bounds.width * plot.metersPerPoint < 5)
        }
    }

    @Test func importedTimeGapsAndTimestampResetsDoNotDrawChords() throws {
        let run = record([
            fix(0, 0), fix(120, 0.001), fix(241, 0.002), fix(242, 0.00201),
            fix(242, 0.00202), fix(243, 0.00203), fix(220, 0.00204), fix(221, 0.00205)
        ])
        #expect(try WorkoutRouteGeometry(run).lines.map(\.count) == [2, 2, 2, 2])
    }

    @Test func insufficientOrStationarySamplesNeverInventAPath() {
        for points in [
            [], [fix(0, 0)], [fix(0, 0), fix(1, 0)], [fix(0, 0), fix(1, 3)],
            [fix(0, 0), fix(200, 0.00001)], [fix(0, 0), fix(1, 0.00001, segment: 1)],
            [fix(0, 0), fix(1, 0), fix(2, 5, segment: 1), fix(3, 5, segment: 1)]
        ] {
            #expect(throws: WorkoutRouteGeometry.Failure.noPath) { try WorkoutRouteGeometry(record(points)) }
        }
    }

    @Test func datelineHasAShortLocalFrameInBothDirections() throws {
        for direction in [-1.0, 1.0] {
            let lon = direction * 179.9999
            let plot = try WorkoutRouteGeometry(record([fix(0, lon), fix(5, -lon)]))
            #expect((22...23).contains(plot.bounds.width * plot.metersPerPoint))
            #expect(abs(plot.finish.coordinate.longitude + lon) < 1e-7)
            #expect(plot.cameraRect.width * plot.metersPerPoint <= 101)
        }
    }

    @Test func laterLegAcrossDatelineCannotBecomeAWorldSpanningLine() throws {
        let plot = try WorkoutRouteGeometry(record([
            fix(0, 0), fix(1, 0.00001),
            fix(2, 179.9999, segment: 1), fix(4, -179.9999, segment: 1)
        ]))
        let leg = try #require(plot.lines.last)
        #expect((22...23).contains(abs(leg[1].x - leg[0].x) * plot.metersPerPoint))
    }

    @Test func projectionKeepsTrueAspectScaleAndOverlappingEndpoints() throws {
        let plot = try WorkoutRouteGeometry(record([
            fix(0, 0, lat: 60), fix(10, 0.002, lat: 60), fix(20, 0.002, lat: 60.001),
            fix(30, 0, lat: 60.001), fix(40, 0, lat: 60)
        ]))
        let frame = CGRect(x: 16, y: 14, width: 326, height: 142)
        let fit = plot.fit(in: frame, units: Units(metric: true))
        let a = fit.point(plot.start), b = fit.point(plot.lines[0][2])
        #expect(a == fit.point(plot.finish))
        #expect(abs((b.x - a.x) - (a.y - b.y)) < 0.01)
        #expect(abs(b.y - frame.minY) < 0.01)
        #expect(abs((a.x + b.x) / 2 - frame.midX) < 0.01)
        #expect(fit.scaleText.hasSuffix(" m"))
        #expect(abs(fit.scaleWidth * plot.metersPerPoint / fit.zoom - 50) < 0.01)
        let imperial = plot.fit(in: frame, units: Units(metric: false))
        #expect(imperial.scaleText.hasSuffix(" ft"))
        #expect(abs(imperial.scaleWidth * plot.metersPerPoint / imperial.zoom - 30.48) < 0.01)
    }

    @Test func veryLongTrackKeepsTurnsEndpointsAndPauseInBoundedStorage() throws {
        let points = (0..<100_000).map { i in
            fix(Double(i), Double(i) / 100_000, lat: i == 32_002 ? 0.0001 : 0, segment: i / 50_000)
        }
        let plot = try WorkoutRouteGeometry(record(points))
        #expect(plot.lines.count == 2)
        #expect(plot.lines.reduce(0) { $0 + $1.count } < 33_000)
        #expect(plot.lines[0].contains { abs($0.coordinate.latitude - 0.0001) < 1e-8 })
        #expect(abs(plot.start.coordinate.longitude) < 1e-8)
        #expect(abs(try #require(plot.lines[0].last).coordinate.longitude - 0.49999) < 1e-8)
        #expect(abs(plot.lines[1][0].coordinate.longitude - 0.5) < 1e-8)
        #expect(abs(plot.finish.coordinate.longitude - 0.99999) < 1e-8)
    }

    @Test func selectedDistanceInterpolatesAndNeverJoinsAcrossGaps() throws {
        let run = record([fix(0, 0), fix(10, 0.001), fix(20, 0.5, segment: 1), fix(30, 0.501, segment: 1)])
        let geometry = try WorkoutRouteGeometry(run)
        let leg = TrainingTrack.distance(run.route[0], run.route[1])
        let selected = geometry.segment((leg / 2)..<(1.5 * leg))
        try #require(selected.count == 2)
        #expect(abs(selected[0][0].coordinate.longitude - 0.0005) < 1e-8)
        #expect(abs(selected[0][1].coordinate.longitude - 0.001) < 1e-8)
        #expect(abs(selected[1][0].coordinate.longitude - 0.5) < 1e-8)
        #expect(abs(selected[1][1].coordinate.longitude - 0.5005) < 1e-8)
        #expect(geometry.segment(300..<310).isEmpty)
        #expect(geometry.segment(10..<10).isEmpty)
    }

    @Test func selectedDistanceStaysLocalAtDateLine() throws {
        let plot = try WorkoutRouteGeometry(record([fix(0, 179.999), fix(30, -179.999)]))
        let segment = try #require(plot.segment(80..<140).first)
        #expect(segment.count == 2)
        #expect(abs((segment[1].x - segment[0].x) * plot.metersPerPoint - 60) < 0.5)
    }

    @Test func fragmentedRecordingFailsClosedWithoutConnectingOrTruncatingSegments() {
        let points = (0..<1026).map { fix(Double($0), Double($0) / 100_000, segment: $0 / 2) }
        #expect(throws: WorkoutRouteGeometry.Failure.fragmented) { try WorkoutRouteGeometry(record(points)) }
    }
}
