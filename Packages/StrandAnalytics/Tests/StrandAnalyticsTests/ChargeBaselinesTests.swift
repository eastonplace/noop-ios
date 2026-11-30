import XCTest
@testable import StrandAnalytics

final class ChargeBaselinesTests: XCTestCase {
    private let cfg = Baselines.hrvCfg
    private let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    private func key(_ day: Int) -> String {
        formatter.string(from: Date(timeIntervalSince1970: 1_767_225_600 + Double(day) * 86_400))
    }
    private func nights(_ days: Range<Int>, value: Double = 55) -> [(day: String, value: Double?)] {
        days.map { (key($0), Optional(value)) }
    }
    private func history(imported: [(day: String, value: Double?)] = [],
                         own: [(day: String, value: Double?)] = [],
                         day: Int = 50, epoch: Double = 0) -> ChargeBaselines.History {
        ChargeBaselines.Series(imported: imported, own: own)
            .history(asOf: key(day), cfg: cfg, baselineEpoch: epoch)
    }

    func testOldImportsHaveNoWeightInCurrentBaseline() {
        let own = nights(47..<50)
        XCTAssertEqual(history(imported: nights(0..<20, value: 160), own: own), history(own: own))
        XCTAssertEqual(history(own: own).baseline.nValid, 3)
    }

    func testFourteenOwnNightsRemoveEveryImportedValue() {
        let own = nights(36..<50)
        let result = history(imported: nights(30..<50, value: 140), own: own)
        XCTAssertEqual(result, history(own: own))
        XCTAssertEqual(result.ownValidNights, 14)
        XCTAssertFalse(result.seededByImport)
    }

    func testThirteenOwnNightsStillUseImportedValuesOnSharedDays() {
        let result = history(imported: nights(40..<50, value: 90), own: nights(37..<50))
        XCTAssertEqual(result.ownValidNights, 13)
        XCTAssertTrue(result.seededByImport)
        XCTAssertEqual(result.dayKeys, (37..<50).map(key))
        XCTAssertEqual(result.values, [55, 55, 55] + Array(repeating: Optional(90), count: 10))
    }

    func testImportedNilFieldsAreFilledByMeasuredValues() {
        let result = history(imported: [(key(47), nil), (key(48), 80)],
                             own: [(key(47), 55), (key(48), 60), (key(49), nil)])
        XCTAssertEqual(result.dayKeys, (47..<50).map(key))
        XCTAssertEqual(result.values, [55, 80, nil])
    }

    func testCurrentAndFutureNightsCannotChangeTheBaseline() {
        let imported = nights(30..<50, value: 80)
        let own = nights(44..<50)
        let before = history(imported: imported, own: own)
        let after = history(imported: imported + nights(50..<80, value: 200),
                            own: own + nights(50..<80, value: 20))
        XCTAssertEqual(before, after)
    }

    func testWindowIncludesExactlyTwentyOnePrecedingCalendarDays() {
        let result = history(own: nights(0..<80))
        XCTAssertEqual(result.dayKeys, (29..<50).map(key))
        XCTAssertEqual(result.baseline.nValid, 21)
    }

    func testFullHistoryRepairMatchesSmallPassForEveryTargetDay() {
        let full = ChargeBaselines.Series(imported: nights(0..<18, value: 85), own: nights(10..<100))
        for day in 11..<100 {
            let bounded = ChargeBaselines.Series(
                imported: nights(0..<18, value: 85)
                    .filter { $0.day >= key(max(0, day - 21)) && $0.day < key(day) },
                own: nights(max(10, day - 21)..<day))
            XCTAssertEqual(full.history(asOf: key(day), cfg: cfg, baselineEpoch: 0),
                           bounded.history(asOf: key(day), cfg: cfg, baselineEpoch: 0), "day \(day)")
        }
    }

    func testLongGapRestartsCalibrationForBothSources() {
        let result = history(imported: nights(0..<20), own: nights(10..<29))
        XCTAssertTrue(result.dayKeys.isEmpty)
        XCTAssertFalse(result.baseline.usable)
        XCTAssertEqual(result.baseline.nValid, 0)
    }

    func testInvalidOwnNightsDoNotTriggerTheImportHandoff() {
        var own = nights(36..<50)
        own[0].value = 999
        let result = history(imported: nights(40..<50, value: 80), own: own)
        XCTAssertEqual(result.ownValidNights, 13)
        XCTAssertTrue(result.seededByImport)
    }

    func testManualRecalibrationKeepsHistoricalScoresOnTheirOriginalSide() throws {
        let epoch = try XCTUnwrap(formatter.date(from: key(45))).timeIntervalSince1970 + 14 * 3_600
        let own = nights(20..<55)
        for day in [40, 44, 45] {
            XCTAssertEqual(history(own: own, day: day, epoch: epoch), history(own: own, day: day))
        }
        XCTAssertEqual(history(own: own, day: 46, epoch: epoch).baseline.nValid, 0)
        XCTAssertEqual(history(own: own, day: 50, epoch: epoch).baseline.nValid, 4)
    }

    func testPreEpochOwnNightsCannotTriggerHandoffAfterRecalibration() throws {
        let epoch = try XCTUnwrap(formatter.date(from: key(47))).timeIntervalSince1970
        let result = history(imported: nights(47..<50, value: 90), own: nights(20..<50), epoch: epoch)
        XCTAssertEqual(result.ownValidNights, 3)
        XCTAssertTrue(result.seededByImport)
        XCTAssertEqual(result.dayKeys, (47..<50).map(key))
    }

    func testLaterManualResetCannotEraseActiveRegimeForHistoricalDay() throws {
        let regime = try XCTUnwrap(formatter.date(from: "2026-11-01")).timeIntervalSince1970
        let manual = try XCTUnwrap(formatter.date(from: "2026-11-20")).timeIntervalSince1970 + 14 * 3_600
        let series = ChargeBaselines.Series(
            imported: [("2026-10-31", 150)],
            own: [("2026-11-01", 55), ("2026-11-04", 60), ("2026-11-20", 65), ("2026-11-21", 70)])
        func result(_ day: String) -> ChargeBaselines.History {
            series.history(asOf: day, cfg: cfg,
                           baselineEpoch: ChargeBaselines.effectiveHRVEpoch(
                            asOf: day, manualEpoch: manual, regimeEpoch: regime))
        }
        XCTAssertEqual(result("2026-11-05").dayKeys, ["2026-11-01", "2026-11-04"])
        XCTAssertFalse(result("2026-11-05").seededByImport)
        // The manual reset's date is still before its midday epoch at the day-key midnight.
        XCTAssertEqual(result("2026-11-20").dayKeys, ["2026-11-01", "2026-11-04"])
        XCTAssertTrue(result("2026-11-21").dayKeys.isEmpty)
        XCTAssertEqual(result("2026-11-22").dayKeys, ["2026-11-21"])
        XCTAssertEqual(ChargeBaselines.effectiveHRVEpoch(
            asOf: "2026-10-31", manualEpoch: manual, regimeEpoch: regime), 0)
    }

    func testMalformedCivilDatesAndAnchorsAreRejected() {
        let series = ChargeBaselines.Series(imported: [], own: [
            ("2026-02-30", 55), ("2026-13-01", 55), ("2026-2-03", 55), ("0000-01-01", 55),
            ("2026-03-01", 60), ("2026-03-02", nil),
        ])
        let valid = series.history(asOf: "2026-03-03", cfg: cfg, baselineEpoch: 0)
        XCTAssertEqual(valid.dayKeys, ["2026-03-01", "2026-03-02"])
        XCTAssertTrue(series.history(asOf: "2026-02-30", cfg: cfg, baselineEpoch: 0).dayKeys.isEmpty)
        XCTAssertTrue(series.history(asOf: "2026-03-03", cfg: cfg, baselineEpoch: .infinity).dayKeys.isEmpty)
    }

    func testLeapDayAndDSTUseCalendarDayDistance() {
        let leap = ChargeBaselines.Series(imported: [], own: [("2024-02-29", 55), ("2024-02-28", 56)])
        XCTAssertEqual(leap.history(asOf: "2024-03-21", cfg: cfg, baselineEpoch: 0).dayKeys, ["2024-02-29"])
        let dst = ChargeBaselines.Series(imported: [], own: [("2026-03-08", 55), ("2026-03-07", 56)])
        XCTAssertEqual(dst.history(asOf: "2026-03-29", cfg: cfg, baselineEpoch: 0).dayKeys, ["2026-03-08"])
    }

    func testRepeatedDayUsesLastValueAndInputOrderDoesNotAffectDistinctDays() {
        let result = history(own: [(key(49), 70), (key(47), 55), (key(49), 60), (key(48), nil)])
        XCTAssertEqual(result.dayKeys, (47..<50).map(key))
        XCTAssertEqual(result.values, [55, nil, 60])
    }

    func testHRVRegimeUsesTheFirstBeatsLocalDayAndGregorianKeys() throws {
        var calendar = Calendar(identifier: .buddhist)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        // 2026-03-09 03:30 UTC is still March 8 in New York after the DST transition.
        let utc = ISO8601DateFormatter()
        let first = try XCTUnwrap(utc.date(from: "2026-03-09T03:30:00Z"))
        let expected = try XCTUnwrap(utc.date(from: "2026-03-08T00:00:00Z")).timeIntervalSince1970
        XCTAssertEqual(ChargeBaselines.hrvRegimeEpoch(firstTimestamp: Int(first.timeIntervalSince1970), calendar: calendar), expected)
        XCTAssertNil(ChargeBaselines.hrvRegimeEpoch(firstTimestamp: Int.max, calendar: calendar))
    }
}
