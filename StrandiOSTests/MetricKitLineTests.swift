import XCTest
@testable import NOOP

final class MetricKitLineTests: XCTestCase {
    private let utc = TimeZone(secondsFromGMT: 0)!
    private let begin = Date(timeIntervalSince1970: 1_790_035_200)

    func testDailyReportUsesOnlyReportedMeasurements() {
        var day = MetricKitLine.Day(begin: begin, end: begin.addingTimeInterval(86_400), appVersion: "2.1.0")
        day.foreground = 4_320
        day.background = 34_800
        day.cpu = 372
        day.peakMemoryBytes = 180 * 1_048_576
        day.diskWriteBytes = 1_536 * 1_048_576
        day.hangs = 3
        day.exits = [.init(reason: "normal", count: 4), .init(reason: "CPU limit", count: 1),
                     .init(reason: "crash", count: 0)]
        XCTAssertEqual(MetricKitLine.day(day, timeZone: utc),
                       "MetricKit day 2026-09-22 00:00 → 2026-09-23 00:00 (NOOP 2.1.0): "
                       + "foreground 1h 12m, background 9h 40m, CPU 6m 12s, peak memory 180 MB, "
                       + "disk writes 1.5 GB, hangs 3, exits: normal 4, CPU limit 1")
    }

    func testMissingMeasurementsDoNotBecomeZeros() {
        let day = MetricKitLine.Day(begin: begin, end: begin.addingTimeInterval(86_400), appVersion: "2.1.0")
        XCTAssertEqual(MetricKitLine.day(day, timeZone: utc),
                       "MetricKit day 2026-09-22 00:00 → 2026-09-23 00:00 (NOOP 2.1.0): no metrics reported")
    }

    func testMeasuredZeroAndNoExitsAreKept() {
        var day = MetricKitLine.Day(begin: begin, end: begin, appVersion: "2.1.0")
        day.cpu = 0
        day.hangs = 0
        day.exits = []
        XCTAssertTrue(MetricKitLine.day(day, timeZone: utc).hasSuffix("CPU 0s, hangs 0, exits: none"))
    }

    func testMixedAppVersionsAreLabelled() {
        var day = MetricKitLine.Day(begin: begin, end: begin, appVersion: "2.1.0")
        day.includesMultipleAppVersions = true
        XCTAssertTrue(MetricKitLine.day(day, timeZone: utc).contains("NOOP 2.1.0, multiple app versions"))
    }

    func testDiagnosticNamesTheReportVersionAndKind() {
        XCTAssertEqual(MetricKitLine.diagnostic("CPU exception", appVersion: "2.0.4", at: begin,
                                                detail: "48s of CPU in 1m 0s", timeZone: utc),
                       "MetricKit CPU exception (NOOP 2.0.4, reported 2026-09-22 00:00): 48s of CPU in 1m 0s")
    }

    func testDiagnosticDetailStaysOnOneBoundedLine() {
        let result = MetricKitLine.diagnostic("crash", appVersion: "2.1.0", at: begin,
                                               detail: "line one\r\nline two " + String(repeating: "x", count: 2_000),
                                               timeZone: utc)
        XCTAssertFalse(result.contains("\n"))
        XCTAssertFalse(result.contains("\r"))
        XCTAssertLessThan(result.count, 700)
        XCTAssertTrue(result.contains("line one  line two"))
    }

    func testDurationAndSizeFormatting() {
        XCTAssertEqual(MetricKitLine.duration(2.44), "2.4s")
        XCTAssertEqual(MetricKitLine.duration(3), "3s")
        XCTAssertEqual(MetricKitLine.duration(48), "48s")
        XCTAssertEqual(MetricKitLine.duration(372), "6m 12s")
        XCTAssertEqual(MetricKitLine.duration(34_800), "9h 40m")
        XCTAssertEqual(MetricKitLine.bytes(180 * 1_048_576), "180 MB")
        XCTAssertEqual(MetricKitLine.bytes(1_536 * 1_048_576), "1.5 GB")
    }

    func testInvalidAndExtremeMeasurementsCannotTrap() {
        for value in [Double.nan, .infinity, -.infinity, -1, .greatestFiniteMagnitude, Double(Int.max)] {
            XCTAssertEqual(MetricKitLine.duration(value), "?")
        }
        for value in [Double.nan, .infinity, -.infinity, -1] {
            XCTAssertEqual(MetricKitLine.bytes(value), "?")
        }
        XCTAssertFalse(MetricKitLine.bytes(.greatestFiniteMagnitude).isEmpty)
    }
}
