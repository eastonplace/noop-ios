import Foundation
import Testing

@testable import NOOPTraining

struct RouteExportBoundaryTests {
    private func at(_ seconds: Double) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    private func fix(_ time: Double, _ index: Int, segment: Int = 0) -> TrainingPoint {
        TrainingPoint(date: at(time), latitude: 0, longitude: Double(index) / 100_000,
                      segment: segment, accuracy: 2)
    }

    private func pulse(_ time: Double, _ bpm: Int) -> TrainingPulse {
        TrainingPulse(date: at(time), bpm: bpm, segment: 0)
    }

    private func record() -> TrainingRecord {
        TrainingRecord(id: UUID(), title: "", sport: "Running", start: at(0.2), end: at(140.5))
    }

    /// Compare both complete encodings, including FIT stop/start events, distances and active times,
    /// with a clean reference track whose segments and matching pulses are already explicit.
    @Test func pausedOutOfSessionAndLostFixIntervalsLeaveNoTraceOrExtraDistance() throws {
        var source = record()
        source.workingPeriods = [
            DateInterval(start: at(0.2), end: at(2.4)), DateInterval(start: at(10.5), end: at(140.5))
        ]
        source.route = [
            fix(0.1, -1), fix(0.3, 0), fix(2.3, 1), fix(5, 500), fix(10.6, 2),
            fix(12, 3), fix(139, 4), fix(140.3, 5), fix(140.8, 999)
        ]
        source.heartRate = [pulse(12, 139), pulse(0.1, 111), pulse(2.7, 112), pulse(10.1, 113), pulse(140.7, 114)]
        var reference = record()
        reference.route = [
            fix(0.3, 0), fix(2.3, 1), fix(10.6, 2, segment: 1), fix(12, 3, segment: 1),
            fix(139, 4, segment: 2), fix(140.3, 5, segment: 2)
        ]
        reference.heartRate = [pulse(12, 139)]
        for format in TrainingRouteExport.Format.allCases {
            let file = try TrainingRouteExport.data(for: source, format: format)
            #expect(try file == TrainingRouteExport.data(for: reference, format: format))
            if format == .gpx {
                let xml = String(decoding: file, as: UTF8.self)
                #expect(xml.components(separatedBy: "<trkseg>").count - 1 == 3)
                #expect(xml.components(separatedBy: "<trkpt ").count - 1 == 6)
                #expect(xml.components(separatedBy: "<gpxtpx:hr>").count - 1 == 1)
                #expect(xml.contains("<gpxtpx:hr>139</gpxtpx:hr>"))
            }
        }
    }

    @Test func pauseWithinOneSecondDoesNotBorrowPulseAcrossPeriods() throws {
        var run = record()
        run.workingPeriods = [
            DateInterval(start: at(0.2), end: at(2.2)), DateInterval(start: at(2.7), end: at(5))
        ]
        run.route = [fix(1, 0), fix(2.1, 1), fix(2.8, 2), fix(4, 3)]
        run.heartRate = [pulse(2.1, 120), pulse(2.8, 144)]
        var polluted = run
        polluted.heartRate.append(pulse(2.4, 172))
        for format in TrainingRouteExport.Format.allCases {
            let file = try TrainingRouteExport.data(for: run, format: format)
            #expect(try file == TrainingRouteExport.data(for: polluted, format: format))
            if format == .gpx {
                let xml = String(decoding: file, as: UTF8.self)
                let segments = xml.components(separatedBy: "<trkseg>")
                try #require(segments.count == 3)
                #expect(segments[1].contains("<gpxtpx:hr>120</gpxtpx:hr>"))
                #expect(segments[2].contains("<gpxtpx:hr>144</gpxtpx:hr>"))
            }
        }
    }

    @Test func legacyRecordsHonorExactGapThresholdAndBreakAtExcludedLocations() throws {
        var run = record()
        run.route = [fix(1, 0), fix(121, 1), fix(150, 15), fix(122, 2), fix(123, 3)]
        var reference = record()
        reference.route = [fix(1, 0), fix(121, 1), fix(122, 2, segment: 1), fix(123, 3, segment: 1)]
        for format in TrainingRouteExport.Format.allCases {
            let file = try TrainingRouteExport.data(for: run, format: format)
            #expect(try file == TrainingRouteExport.data(for: reference, format: format))
        }
    }

    @Test func regularLegacySamplingSurvivesButAnOutageStillBreaksTheTrack() throws {
        var run = record()
        run.end = at(1200)
        run.route = [fix(1, 0), fix(201, 1), fix(401, 2), fix(900, 3), fix(1100, 4)]
        let plot = try WorkoutRouteGeometry(run)
        #expect(plot.lines.map(\.count) == [3, 2])
        var reference = run
        reference.route[3] = fix(900, 3, segment: 1)
        reference.route[4] = fix(1100, 4, segment: 1)
        for format in TrainingRouteExport.Format.allCases {
            let file = try TrainingRouteExport.data(for: run, format: format)
            #expect(try file == TrainingRouteExport.data(for: reference, format: format))
        }

        var native = run
        native.recordedByNOOP = true
        var clocked = run
        clocked.workingPeriods = [DateInterval(start: run.start, end: run.end)]
        for source in [native, clocked] {
            #expect(throws: WorkoutRouteGeometry.Failure.noPath) { try WorkoutRouteGeometry(source) }
            #expect(throws: TrainingRouteExport.Failure.missing) {
                try TrainingRouteExport.data(for: source, format: .fit)
            }
        }
        run.route.insert(fix(2, 1), at: 1)
        #expect(try WorkoutRouteGeometry(run).lines.map(\.count) == [2])
    }

    @Test func unresolvedBoundariesCannotFallBackToTheFullWorkout() {
        for format in TrainingRouteExport.Format.allCases {
            var run = record()
            run.route = [fix(1, 0), fix(121.1, 1)]
            #expect(throws: TrainingRouteExport.Failure.missing) {
                try TrainingRouteExport.data(for: run, format: format)
            }
            run.route = [fix(1, 0), fix(2, 1)]
            run.workingPeriods = [DateInterval(start: at(3), end: at(6))]
            #expect(throws: TrainingRouteExport.Failure.missing) {
                try TrainingRouteExport.data(for: run, format: format)
            }
            run.workingPeriods = [
                DateInterval(start: at(1), end: at(4)), DateInterval(start: at(3), end: at(6))
            ]
            #expect(throws: TrainingRouteExport.Failure.invalid) {
                try TrainingRouteExport.data(for: run, format: format)
            }
        }
    }

    @Test func routeAvailabilityChecksTheWholeTrackBeforeConsent() async throws {
        var run = record()
        run.route = [fix(1, 0)]
        #expect(try await !TrainingRouteExport.hasRoute(in: run))
        run.route = [fix(1, 0), fix(2, 1, segment: 1)]
        #expect(try await !TrainingRouteExport.hasRoute(in: run))
        run.route = [fix(1, 0), fix(2, 1)]
        #expect(try await TrainingRouteExport.hasRoute(in: run))
        run.route.append(fix(2, 2))
        #expect(try await !TrainingRouteExport.hasRoute(in: run))
        run.route = [fix(1, 0), fix(140, 1)]
        #expect(try await !TrainingRouteExport.hasRoute(in: run))
        run.route = [fix(1, 0), fix(3, 1)]
        run.workingPeriods = [DateInterval(start: at(1), end: at(1.1)),
                              DateInterval(start: at(2.9), end: at(3))]
        #expect(try await !TrainingRouteExport.hasRoute(in: run))
    }
}
