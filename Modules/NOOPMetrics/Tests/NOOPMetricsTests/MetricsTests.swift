import Foundation
import XCTest
@testable import NOOPMetrics

private let anchor = Date(timeIntervalSince1970: 1_735_689_600)
private let utc = TimeZone(secondsFromGMT: 0)!
private let profile = AthleteProfile(age: 25, maximumHR: 190, restingHR: 55,
                                     weightKg: 75, heightCm: 176, sex: .male)
private func date(_ second: Int) -> Date { anchor.addingTimeInterval(Double(second)) }
private func trace(_ seconds: Range<Int>, bpm: Double = 55, motion: Double = 0.01,
                   rr: Double = 50, every n: Int = 1) -> [MetricSample] {
    stride(from: seconds.lowerBound, to: seconds.upperBound, by: n).map { i in
        MetricSample(at: date(i), heartRate: bpm,
                     rrMilliseconds: (i/n).isMultiple(of: 2) ? 1000 : 1000 + rr,
                     motion: motion)
    }
}
private func past(_ days: Int) -> [DayHistory] {
    (1...days).map { offset in
        let midnight = date(-offset * 86400)
        return DayHistory(day: midnight, hrv: 50, restingHR: 55, respiratoryRate: 14, skinTemperature: 34,
                          strain: 9, sleepMinutes: 460, sleepDebtMinutes: 0, efficiency: 0.95,
                          bedtime: midnight.addingTimeInterval(-3600), wake: midnight.addingTimeInterval(7 * 3600))
    }
}
private func input(_ samples: [MetricSample] = [], history: [DayHistory] = [],
                   night: SleepWindow? = nil) -> DayInput {
    .init(day: anchor, timeZone: utc, asOf: date(86400), profile: profile, samples: samples,
          history: history, sleep: night.map { [$0] } ?? [])
}

final class SignalTests: XCTestCase {
    func testNoSamplesLeavesReadingsMissing() throws {
        let day = MetricsEngine.evaluate(input())
        XCTAssertNil(day.hrv)
        XCTAssertNil(day.sleep)
        XCTAssertNil(day.sleepScore)
        XCTAssertNil(day.strain)
        XCTAssertNil(day.strainTarget)
        XCTAssertNil(day.recovery)
        XCTAssertNil(day.stress)
        XCTAssertNil(day.calories)
        XCTAssertEqual(day.zoneSeconds, Array(repeating: 0, count: 6))
        XCTAssertEqual(day.modelID, MetricsEngine.modelID)
        let encoded = try JSONEncoder().encode(day)
        XCTAssertEqual(try JSONDecoder().decode(DayReport.self, from: encoded), day)
    }

    func testRejectBadDataAndFuture() throws {
        let points = [MetricSample(at: date(1), heartRate: 0, rrMilliseconds: .nan, motion: .infinity),
                      MetricSample(at: date(2), heartRate: .infinity),
                      MetricSample(at: Date(timeIntervalSince1970: .nan), heartRate: 50)]
        var request = input(points + trace(500..<1000))
        request.asOf = date(500)
        request.profile.age = .nan
        request.steps = Int.max
        request.activeEnergyKcal = .infinity
        let report = MetricsEngine.evaluate(request)
        XCTAssertNil(report.calories)
        XCTAssertNil(report.strain)
        XCTAssertNoThrow(try JSONEncoder().encode(report))
        request.day = Date(timeIntervalSince1970: .infinity)
        XCTAssertNoThrow(try JSONEncoder().encode(MetricsEngine.evaluate(request)))
    }

    func testDayBoundaryWithLateAndDuplicateSamples() {
        let original = trace(0..<1000, bpm: 172)
        let other = trace(-3600..<0, bpm: 180) + trace(86400..<90000, bpm: 180)
        let points = original + trace(0..<1000, bpm: 55) + other
        let one = MetricsEngine.evaluate(input(original))
        let two = MetricsEngine.evaluate(input(points.reversed()))
        XCTAssertEqual(one.strain, two.strain)
        XCTAssertEqual(one.zoneSeconds, two.zoneSeconds)
        XCTAssertEqual(one.coverageSeconds, 999)
        XCTAssertEqual(one.calories, two.calories)
    }

    func testBeatThresholdAndDetector() {
        let rr: [Double] = (0..<20).map { $0.isMultiple(of: 2) ? 1000 : 1050 }
        XCTAssertNil(BeatAnalysis.rmssd(milliseconds: Array(rr.dropLast())))
        XCTAssertEqual(BeatAnalysis.rmssd(milliseconds: rr), 50)
        let step = Array(repeating: 1000.0, count: 10) + [0.0] + Array(repeating: 1100.0, count: 10)
        XCTAssertEqual(BeatAnalysis.rmssd(milliseconds: step), 0)
        var ectopic = step
        ectopic[10] = 1700
        XCTAssertEqual(BeatAnalysis.rmssd(milliseconds: ectopic), 0)
    }

    func testClockGapDoesNotBecomeIntervalDifference() {
        let rows = (0..<20).map { index in
            Beat(second: index < 10 ? index : index + 60, milliseconds: index < 10 ? 1000 : 1100, ordinal: nil)
        }
        XCTAssertEqual(BeatAnalysis.rmssd(rows[...]), 0)
    }

    func testSparseRRDoesNotInventRecoveryEvenOnConfirmedSleep() {
        let night = SleepWindow(start: anchor, end: date(28_800), asleepMinutes: 480)
        // One RR every ten seconds gives 30 per five-minute window but no consecutive beats.
        let pulse = stride(from: 0, to: 28_800, by: 5).map { MetricSample(at: date($0), heartRate: 55) }
        let rr = stride(from: 0, to: 28_800, by: 10).map { i in
            MetricSample(at: date(i), rrMilliseconds: i.isMultiple(of: 20) ? 1000 : 1050)
        }
        let report = MetricsEngine.evaluate(input(pulse + rr, history: past(14), night: night))
        XCTAssertEqual(report.restingHR, 55)
        XCTAssertEqual(report.baselineNights, 14)
        XCTAssertNil(report.hrv)
        XCTAssertNil(report.recovery)
    }

    func testRepeatedTransportReceiptsDoNotAddBeats() {
        let samples = (0..<20).flatMap { index in
            [MetricSample(at: date(index), rrMilliseconds: 900, beatOrdinal: 0),
             MetricSample(at: date(index), rrMilliseconds: 970, beatOrdinal: 1)]
        }
        let request = input(samples + samples)
        let series = Series(request.samples, in: DayBounds(request))
        XCTAssertEqual(series.beats.count, 40)
        XCTAssertEqual(BeatAnalysis.rmssd(series.beats[...]), 70)
    }

    func testSeparateFiveMinuteWindowsAndPoorTrailingBin() {
        let a = trace(0..<300, rr: 60), b = trace(300..<600, rr: 40)
        let night = SleepWindow(start: date(0), end: date(605))
        let r = MetricsEngine.evaluate(input(a + b + trace(600..<604, bpm: 30), night: night))
        XCTAssertEqual(r.hrv, 50)
        XCTAssertEqual(r.restingHR, 55)
    }

    func testHeartRateAloneDoesNotInventSleepStages() {
        let samples = (0..<1800).map { MetricSample(at: date($0), heartRate: 60) }
        let day = MetricsEngine.evaluate(input(samples, night: .init(start: date(0), end: date(1800))))
        XCTAssertEqual(day.sleep?.stages.map(\.stage), [.unknown])
        XCTAssertNil(day.sleepScore)
        XCTAssertNil(day.hrv)
    }

    func testCivilDayDurationAndEnergyDST() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        var totals = [Double]()
        for (month, day, hours) in [(3, 9, 23), (11, 2, 25)] {
            let start = try XCTUnwrap(cal.date(from: DateComponents(year: 2025, month: month, day: day)))
            let next = try XCTUnwrap(cal.date(byAdding: .day, value: 1, to: start))
            let req = DayInput(day: start, timeZone: cal.timeZone, asOf: next, profile: profile,
                               samples: [.init(at: start, heartRate: 50), .init(at: next, heartRate: 180)])
            XCTAssertEqual(DayBounds(req).until.timeIntervalSince(start), Double(hours * 3600))
            let day = MetricsEngine.evaluate(req)
            totals.append(try XCTUnwrap(day.calories))
        }
        XCTAssertEqual(totals[0] / totals[1], 23.0 / 25, accuracy: 1e-10)
    }

    func testPartialDayIncludesOnlyElapsedBasalAndNoDoubleCounting() throws {
        var req = input(trace(0..<3600))
        let allDay = try XCTUnwrap(MetricsEngine.evaluate(req).calories)
        req.asOf = date(43200)
        let half = try XCTUnwrap(MetricsEngine.evaluate(req).calories)
        XCTAssertEqual(half * 2, allDay, accuracy: 1e-8)
        req.activeEnergyKcal = 100
        req.basalEnergyKcal = 900
        XCTAssertEqual(MetricsEngine.evaluate(req).calories, 1000)
        req.samples = []
        req.basalEnergyKcal = nil
        XCTAssertEqual(try XCTUnwrap(MetricsEngine.evaluate(req).calories), half + 100, accuracy: 1e-8)
    }
}

final class NightTests: XCTestCase {
    func testElapsedAutomaticLimitAndRepeatedHour() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let midnight = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T04:00:00Z"))
        func evaluate(_ minutes: Int, wake: Bool = true, reserved: [Range<Date>] = []) -> DayReport {
            let onset = midnight.addingTimeInterval(-5400) // 22:30 EDT
            let duration = minutes * 60
            let rows = stride(from: 0, to: duration + (wake ? 300 : 0), by: 5).map { second in
                MetricSample(at: onset.addingTimeInterval(Double(second)),
                             heartRate: second < duration ? 55 : 100, motion: second < duration ? 0.01 : 0.3)
            }
            var request = DayInput(day: midnight, timeZone: zone, asOf: midnight.addingTimeInterval(72000),
                                   profile: profile, samples: rows)
            request.reservedNights = reserved
            return MetricsEngine.evaluate(request)
        }
        let repeated = evaluate(570)
        XCTAssertEqual(repeated.sleep?.end, midnight.addingTimeInterval(8 * 3600)) // 07:00 EST
        XCTAssertEqual(repeated.sleep?.asleepMinutes, 570)
        XCTAssertEqual(repeated.sleepScore, 80)
        XCTAssertEqual(evaluate(960).sleep?.asleepMinutes, 960)
        XCTAssertNil(evaluate(961).sleep)
        XCTAssertNil(evaluate(570, wake: false).sleep)
        XCTAssertNil(evaluate(570, reserved: [midnight..<midnight.addingTimeInterval(60)]).sleep)
    }

    func testCoverageThresholdCountsAwakeAndPreservesExplicitTotals() {
        func result(_ known: Int, explicit: Double? = nil) -> DayReport {
            let stages = [StageInterval(start: anchor, end: date(600), stage: .awake),
                          StageInterval(start: date(600), end: date(known), stage: .light)]
            return MetricsEngine.evaluate(input(night: .init(start: anchor, end: date(6000),
                        corrected: true, stages: stages, asleepMinutes: explicit)))
        }
        XCTAssertEqual(result(3900).sleep?.asleepMinutes, 55)
        XCTAssertNil(result(3899).sleep?.asleepMinutes)
        XCTAssertNil(result(3899).sleepScore)
        XCTAssertEqual(result(3899).sleepDebtMinutes, 0)
        XCTAssertEqual(result(3899, explicit: 90).sleep?.asleepMinutes, 90)
        XCTAssertEqual(result(3899, explicit: 0).sleep?.asleepMinutes, 0)
        XCTAssertNil(result(3899, explicit: 0).sleepScore)
    }

    func testDetectNightRequiresWakeWitness() throws {
        let stream = trace(-3600..<7*3600, every: 3)
        XCTAssertNil(MetricsEngine.evaluate(input(stream)).sleep)
        let day = MetricsEngine.evaluate(input(stream + trace(7*3600..<8*3600, bpm: 105, motion: 0.3)))
        let night = try XCTUnwrap(day.sleep)
        XCTAssertEqual(night.start, date(-3600))
        XCTAssertEqual(night.end, date(7*3600))
        XCTAssertEqual(night.asleepMinutes, 480)
        XCTAssertEqual(day.sleepScore, 80)
        XCTAssertEqual(night.stages.map(\.stage), [.asleep])
    }

    func testNapDoesNotReplaceMissingMainNight() {
        let nap = SleepWindow(start: date(13*3600), end: date(14*3600), isNap: true, asleepMinutes: 48)
        var req = input(trace(13*3600..<14*3600) + trace(14*3600..<15*3600, bpm: 115), night: nap)
        req.sleep.append(nap)
        let report = MetricsEngine.evaluate(req)
        XCTAssertNil(report.sleep)
        XCTAssertNil(report.recovery)
        XCTAssertEqual(report.napMinutes, 48)
    }

    func testExplicitEditedWindowWinsAndKeepsGaps() throws {
        var req = input(trace(-3600..<20_000))
        req.sleep = [
            .init(start: date(-3600), end: date(20_000)),
            .init(start: date(0), end: date(3600), corrected: true, stages: [
                .init(start: date(-600), end: date(1200), stage: .deep),
                .init(start: date(1800), end: date(4000), stage: .rem)
            ])
        ]
        let night = try XCTUnwrap(MetricsEngine.evaluate(req).sleep)
        XCTAssertTrue(night.corrected)
        XCTAssertEqual(night.start, anchor)
        XCTAssertEqual(night.stages.map(\.stage), [.deep, .unknown, .rem])
        XCTAssertEqual(night.asleepMinutes, 50)
    }

    func testExplicitRemovalDisablesAutomaticRediscovery() {
        var req = input(trace(-3600..<7200) + trace(7200..<7650, bpm: 85, motion: 0.4))
        req.detectSleep = false
        XCTAssertNil(MetricsEngine.evaluate(req).sleep)
    }

    func testScatteredSamplesCannotCreateDebtOrRecovery() throws {
        let sparse = trace(0..<300)
        let window = SleepWindow(start: date(0), end: date(8*3600))
        var req = input(sparse, history: past(14), night: window)
        let estimated = MetricsEngine.evaluate(req)
        XCTAssertNil(estimated.sleepScore)
        XCTAssertNil(estimated.recovery)
        XCTAssertEqual(estimated.sleepDebtMinutes, 0)
        req.sleep = [.init(start: date(0), end: date(8*3600), corrected: true, asleepMinutes: 460)]
        let corrected = MetricsEngine.evaluate(req)
        XCTAssertEqual(corrected.sleep?.asleepMinutes, 460)
        XCTAssertNil(corrected.recovery)
    }

    func testUnknownMinutesExcludedFromDuration() throws {
        let req = input(trace(0..<1800) + trace(3600..<5400), night: .init(start: date(0), end: date(5400)))
        let night = try XCTUnwrap(MetricsEngine.evaluate(req).sleep)
        XCTAssertEqual(night.asleepMinutes, 60)
        XCTAssertEqual(night.stages.map(\.stage), [.asleep, .unknown, .asleep])
    }

    func testImportedNightsStopContributingAfterFourteenOwnNights() {
        let imports = (15...21).map { DayHistory(day: date(-$0 * 86400), hrv: 90, imported: true) }
        let early = input(history: past(13) + imports)
        let selection = History(early, bounds: DayBounds(early))
        XCTAssertEqual(selection.recoveryRows.count, 20)
        XCTAssertEqual(selection.recoveryRows.filter { $0.row.imported }.count, 7)
        // A sustained shift from 90 to 50 restarts adaptation, independent of source selection.
        XCTAssertEqual(MetricsEngine.evaluate(early).baselineNights, 14)
        let matched = (15...21).map { DayHistory(day: date(-$0 * 86400), hrv: 51, imported: true) }
        XCTAssertEqual(MetricsEngine.evaluate(input(history: past(13) + matched)).baselineNights, 20)
        let mature = input(history: past(14) + imports)
        XCTAssertFalse(History(mature, bounds: DayBounds(mature)).recoveryRows.contains { $0.row.imported })
        XCTAssertEqual(MetricsEngine.evaluate(input(history: past(14) + imports)).baselineNights, 14)
    }

    func testRecalibrationOnlyTouchesApplicableHistory() {
        var req = input(history: past(38))
        XCTAssertEqual(MetricsEngine.evaluate(req).baselineNights, 21)
        req.baselineReset = date(-3 * 86400)
        XCTAssertEqual(MetricsEngine.evaluate(req).baselineNights, 3)
        req.baselineReset = date(86400)
        XCTAssertEqual(MetricsEngine.evaluate(req).baselineNights, 21)
    }

    func testRecoveryRequiresEvidenceAndPriorNights() throws {
        let night = SleepWindow(start: date(-3600), end: date(7*3600), asleepMinutes: 450)
        var req = input(trace(-3600..<7*3600), history: past(3), night: night)
        XCTAssertNil(MetricsEngine.evaluate(req).recovery)
        req.history = past(4) + past(4) + [.init(day: date(0), hrv: 120), .init(day: date(86400), hrv: 120)]
        let r = MetricsEngine.evaluate(req)
        XCTAssertEqual(r.baselineNights, 4)
        XCTAssertEqual(r.recoveryDrivers.map(\.metric), [.hrv, .restingHR, .sleep])
        XCTAssertNotNil(r.recovery)
        XCTAssertNil(r.strainTarget)
        req.history = past(14)
        XCTAssertNotNil(MetricsEngine.evaluate(req).strainTarget)
        req.samples = trace(-3600..<7*3600, rr: 0)
        XCTAssertNil(MetricsEngine.evaluate(req).recovery)
    }

    func testRecoveryCountsInterveningNightsAndExpiresAfterFourteen() throws {
        let night = SleepWindow(start: anchor, end: date(28800), asleepMinutes: 480)
        let samples = trace(0..<28800)
        for missing in [13, 14, 15] {
            let valid = (1...4).map { offset in
                DayHistory(day: date(-(offset + missing) * 86400), hrv: 50, restingHR: 55)
            }
            let absent = (1...missing).map { DayHistory(day: date(-$0 * 86400)) }
            for history in [valid, valid + absent] {
                let result = MetricsEngine.evaluate(input(samples, history: history, night: night))
                XCTAssertEqual(result.baselineNights, 4)
                if missing == 15 {
                    XCTAssertNil(result.recovery)
                } else {
                    XCTAssertEqual(try XCTUnwrap(result.recovery), 55.203316, accuracy: 0.000001)
                }
            }
        }
    }

    func testSleepNeedRoundsAfterRepaymentWhileDebtUsesRoundedCore() {
        // Confirmed-night V2 comparison, previous effort 79 on the 0...100 axis.
        let previous = DayHistory(day: date(-86400), strain: 79 * 0.21, sleepDebtMinutes: 151.1)
        let night = SleepWindow(start: date(-3600), end: date(8*3600), corrected: true, asleepMinutes: 500)
        let report = MetricsEngine.evaluate(input(history: [previous], night: night))
        XCTAssertEqual(report.sleepNeedMinutes, 568.38)
        XCTAssertEqual(report.sleepDebtMinutes, 181.71)
    }

    func testMissingSleepHoldsDebt() {
        let history = [DayHistory(day: date(-86400), sleepMinutes: 420, napMinutes: 10, sleepDebtMinutes: 80)]
        var req = input(history: history)
        let missing = MetricsEngine.evaluate(req)
        XCTAssertEqual(missing.sleepDebtMinutes, 80)
        XCTAssertEqual(missing.sleepNeedMinutes, 492)
        req.sleep = [.init(start: date(-3600), end: date(8*3600), corrected: true, asleepMinutes: 520)]
        XCTAssertEqual(MetricsEngine.evaluate(req).sleepDebtMinutes, 32)
    }
}

final class ActivityTests: XCTestCase {
    func testActivityRestoreKeepsPauseAndRejectsCorruption() throws {
        XCTAssertEqual(AthleteProfile(maximumHR: 100, restingHR: 103).effectiveRestingHR, 60)
        XCTAssertEqual(profile.effectiveRestingHR, 55)
        var meter = ActivityMeter(maximumHR: 190, restingHR: 55)
        for i in 0...600 { meter.append(at: date(i), bpm: 170) }
        meter.pause()
        let json = try JSONEncoder().encode(meter)
        var resumed = try JSONDecoder().decode(ActivityMeter.self, from: json)
        XCTAssertEqual(resumed, meter)
        resumed.append(at: date(660), bpm: 145)
        resumed.append(at: date(662), bpm: 145)
        XCTAssertEqual(resumed.coverageSeconds, 602)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        for (key, invalid) in ["zoneSeconds": [] as [Int], "lastTime": Int.min, "readingCount": Int.max, "load": -1] as [String: Any] {
            let original = object.updateValue(invalid, forKey: key)
            let data = try JSONSerialization.data(withJSONObject: object)
            XCTAssertThrowsError(try JSONDecoder().decode(ActivityMeter.self, from: data))
            object[key] = original
        }
    }

    func testUniformWorkAndPause() throws {
        var meter = ActivityMeter(maximumHR: 200, restingHR: 50)
        for i in 0...300 { meter.append(at: date(i), bpm: 170) }
        XCTAssertNil(meter.strain)
        meter.pause()
        for i in 330...630 {
            meter.append(at: date(i), bpm: 100)
            meter.append(at: date(i), bpm: 170)
        }
        XCTAssertEqual(meter.coverageSeconds, 600)
        XCTAssertEqual(meter.zoneSeconds[4], 600)
        XCTAssertEqual(try XCTUnwrap(meter.strain), 21 * (1 - exp(-7.0/32)), accuracy: 1e-10)
        let before = meter
        meter.append(at: date(200), bpm: 190)
        XCTAssertEqual(meter, before)
    }

    func testZoneEdgesAndKnownIntervals() {
        var meter = ActivityMeter(maximumHR: 200, restingHR: 60)
        XCTAssertEqual([99.0,100,120,140,160,180,220].map { meter.zone(for: $0) }, [0,1,2,3,4,5,5])
        meter.append(at: date(0), bpm: 190)
        meter.append(at: date(91), bpm: 195)
        XCTAssertEqual(meter.coverageSeconds, 0)
        meter.append(at: date(181), bpm: 180)
        XCTAssertEqual(meter.zoneSeconds[5], 90)
    }

    func testDistinctSecondsAndCoverageAreBothRequiredForStrain() throws {
        var meter = ActivityMeter(maximumHR: 160, restingHR: 60)
        for t in stride(from: 0, through: 630, by: 35) { meter.append(at: date(t), bpm: 145) }
        meter.append(at: date(630), bpm: 160)
        XCTAssertEqual(meter.readingCount, 19)
        XCTAssertEqual(meter.coverageSeconds, 630)
        XCTAssertNil(meter.strain)
        meter.append(at: date(660), bpm: 60)
        let dose = (630 * 0.85 + 30) / 60
        XCTAssertEqual(try XCTUnwrap(meter.strain), 21 * (1 - exp(-dose / 32)), accuracy: 1e-10)

        var sparse = ActivityMeter(maximumHR: 160, restingHR: 60)
        for t in stride(from: 0, through: 570, by: 30) { sparse.append(at: date(t), bpm: 60) }
        sparse.append(at: date(599), bpm: 60)
        XCTAssertEqual(sparse.readingCount, 21)
        XCTAssertNil(sparse.strain)
        sparse.append(at: date(600), bpm: 160)
        XCTAssertEqual(sparse.strain, 0)
        sparse.append(at: date(721), bpm: 60)
        XCTAssertEqual(sparse.coverageSeconds, 600)
        XCTAssertEqual(sparse.strain, 0)
    }

    func testContinuousReserveAnchorsAcrossDenseAndSparseCadence() throws {
        let knots: [(Double, Double)] = [(20, 0), (30, 0), (40, 0.05), (50, 0.125),
                                          (60, 0.2), (70, 0.45), (80, 0.7), (90, 1), (110, 1)]
        for (reserve, rate) in knots {
            for gap in [1, 30] {
                var meter = ActivityMeter(maximumHR: 160, restingHR: 60)
                for t in stride(from: 0, through: 600, by: gap) { meter.append(at: date(t), bpm: 60 + reserve) }
                let expected = 21 * (1 - exp(-10 * rate / 32))
                XCTAssertEqual(try XCTUnwrap(meter.strain), expected, accuracy: 1e-10)
            }
        }
    }

    func testStepFloorStillNeedsIndependentPulseEvidence() throws {
        var req = input(trace(0..<559, bpm: 145, every: 31))
        req.steps = 8_000
        req.detectSleep = false
        req.samples.append(.init(at: date(558), heartRate: 151))
        XCTAssertNil(MetricsEngine.evaluate(req).strain)
        // The extra reading permits the step floor. Its 91-second gap
        // cannot turn the preceding high reading into more work.
        req.samples.append(.init(at: date(649), heartRate: 55))
        let report = MetricsEngine.evaluate(req)
        XCTAssertEqual(report.coverageSeconds, 558)
        XCTAssertEqual(try XCTUnwrap(report.strain), 7 * (1 - exp(-8.0 / 6)), accuracy: 1e-10)
    }

    func testDetectionRequiresConfirmationAndDeduplicates() {
        var req = input(trace(36000..<37000, bpm: 158))
        let report = MetricsEngine.evaluate(req)
        XCTAssertEqual(report.activities.count, 1)
        req.workouts = [.init(start: date(35600), end: date(36200))]
        XCTAssertTrue(MetricsEngine.evaluate(req).activities.isEmpty)
        req.workouts.removeAll()
        req.asOf = date(37000)
        XCTAssertTrue(MetricsEngine.evaluate(req).activities.isEmpty)
    }

    func testMuscularDoseAndIndependentFloors() throws {
        let active = StrengthSet(repetitions: 10, effectiveWeightKg: 70, massFactor: 1, rpe: 10)
        let ignored = StrengthSet(repetitions: 10, effectiveWeightKg: 95, warmup: true)
        let m = StrengthLoad.muscular(sets: [active, ignored], bodyweightKg: 75)
        XCTAssertEqual(m, 36 * (1 - exp(-7.0 / 70)), accuracy: 1e-10)
        XCTAssertNil(StrengthLoad.combined(strain: nil, muscularLoad: m))
        var req = input(trace(100..<1200, bpm: 60))
        req.steps = 10_000
        let steps = try XCTUnwrap(MetricsEngine.evaluate(req).strain)
        req.workouts = [.init(start: date(120), end: date(980), muscularLoad: m)]
        XCTAssertEqual(MetricsEngine.evaluate(req).strain, StrengthLoad.combined(strain: steps, muscularLoad: m))
        XCTAssertGreaterThan(try XCTUnwrap(MetricsEngine.evaluate(req).strain), steps)
        req.workouts = [.init(start: date(120), end: date(980), muscularLoad: 30)]
        XCTAssertGreaterThan(try XCTUnwrap(MetricsEngine.evaluate(req).strain), steps)
    }

    func testTrainingLoadHandlesMissingDays() {
        for gap in [1, 2, 3] {
            let prior = past(22).filter { row in
                let offset = Int(anchor.timeIntervalSince(row.day) / 86400)
                return !(4..<(4 + gap)).contains(offset)
            }
            let plan = input(history: prior)
            XCTAssertEqual(History(plan, bounds: DayBounds(plan)).load() == nil, gap > 2)
            let report = MetricsEngine.evaluate(input(trace(0..<720), history: prior))
            XCTAssertEqual(report.trainingLoad == nil, gap > 2)
        }
    }

    func testNoCarriedLoadOnUnobservedDaysButMeasuredZeroCounts() throws {
        let history = past(13)
        let missing = MetricsEngine.evaluate(input(history: past(42)))
        XCTAssertNil(missing.strain)
        XCTAssertNil(missing.trainingLoad)
        let sparse = MetricsEngine.evaluate(input(trace(0..<300), history: past(42)))
        XCTAssertNil(sparse.trainingLoad)
        let measured = MetricsEngine.evaluate(input(trace(0..<720), history: history))
        XCTAssertEqual(measured.strain, 0)
        let load = try XCTUnwrap(measured.trainingLoad)
        XCTAssertEqual(load.measuredDays, 14)
        XCTAssertEqual(load.acute, 9 * exp(-1.0/7), accuracy: 1e-10)
        XCTAssertEqual(load.chronic, 9 * exp(-1.0/42), accuracy: 1e-10)
        let partial = MetricsEngine.evaluate(input(trace(0..<720), history: past(12)))
        XCTAssertNil(partial.trainingLoad)
    }

    func testStressNeverFillsUnmeasuredHours() throws {
        let a = trace(7*3600..<8*3600, bpm: 70)
        let b = trace(12*3600..<13*3600, bpm: 85)
        let result = MetricsEngine.evaluate(input(a + b))
        XCTAssertEqual(MetricsEngine.relativeStressHistory(input(a + b)), result.stressHistory)
        XCTAssertEqual(result.stressHistory.map(\.at), [date(7*3600), date(12*3600)])
        let stress = try XCTUnwrap(result.stress)
        XCTAssertTrue((0...3).contains(stress))
        XCTAssertGreaterThan(stress, try XCTUnwrap(result.stressHistory.first?.score))
    }
}

final class DaytimeTests: XCTestCase {
    func testPersonalLensIsCalibratedAndDoesNotRewriteDailyStress() throws {
        let history = (1...4).map { DayHistory(day: date(-$0 * 86400), daytimeHR: 70) }
        var req = input(trace(25200..<25500, bpm: 70) + trace(28800..<29100, bpm: 85), history: history)
        let daily = MetricsEngine.evaluate(req)
        XCTAssertFalse(daily.usesPersonalStress)
        XCTAssertEqual(daily.daytimeHR, 71.5)
        req.personalStress = true
        let lens = MetricsEngine.evaluate(req)
        XCTAssertTrue(lens.usesPersonalStress)
        XCTAssertEqual(lens.stressHistory.map(\.score), [1.5, 2])
        XCTAssertEqual(lens.stress, daily.stress)
        req.baselineReset = date(-3*86400)
        XCTAssertFalse(MetricsEngine.evaluate(req).usesPersonalStress)
        req.baselineReset = date(10)
        XCTAssertEqual(MetricsEngine.evaluate(req).baselineNights, 0)
        req.baselineReset = nil
        req.history = (15...20).map { DayHistory(day: date(-$0 * 86400), daytimeHR: 70) }
        XCTAssertFalse(MetricsEngine.evaluate(req).usesPersonalStress)
        req.history = (1...10).map { DayHistory(day: date(-$0 * 86400), imported: true, daytimeHR: 70) }
        XCTAssertFalse(MetricsEngine.evaluate(req).usesPersonalStress)
    }

    func testExcludeExerciseFromStress() {
        var req = input(trace(21600..<21900, bpm: 70) + trace(25200..<25500, bpm: 150))
        req.workouts = [.init(start: date(25000), end: date(26000))]
        let day = MetricsEngine.evaluate(req)
        XCTAssertEqual(day.daytimeHR, 70)
        XCTAssertNil(day.stress)
        XCTAssertTrue(day.stressHistory.isEmpty)
    }

    func testCounterWrapResetAndContradiction() {
        func point(_ time: Int, _ value: Int, _ activity: Int? = nil) -> StepReading {
            StepReading(at: date(time), counter: value, activityClass: activity)
        }
        XCTAssertNil(StepCounter.steps([]))
        XCTAssertNil(StepCounter.steps([point(0, 4000), point(1, 1)]))
        XCTAssertEqual(StepCounter.steps([point(2, 3), point(1, 65535), point(1, 65535)]), 4)
        XCTAssertEqual(StepCounter.steps([point(0, 0), point(1, 2), point(1, 7), point(2, 6),
                                          point(3, 8), point(4, 1000), point(5, 1001)]), 3)
        XCTAssertEqual(StepCounter.steps([point(0, 2), point(1, 6, 0), point(2, 10, 2), point(3, 13)],
                                        ticksPerStep: 2), 2)
        XCTAssertNil(StepCounter.steps([point(0, 20), point(1, 21)], ticksPerStep: .nan))
    }

    func testStrengthResistance() {
        func resistance(_ name: String, kg: Double = 0, gear: String = "bodyweight") -> Double {
            StrengthSet(exercise: name, muscleGroup: "back", equipment: gear, secondaryMuscles: ["biceps"],
                        weightKg: kg, reps: 8, rpe: 7, isWarmup: false, bodyweightKg: 100).effectiveWeightKg
        }
        XCTAssertEqual(resistance("Assisted chin-up", kg: 30), 63, accuracy: 1e-8)
        XCTAssertEqual(resistance("Pull-up", kg: 10), 103, accuracy: 1e-8)
        XCTAssertEqual(resistance("Knee pushup"), 49)
        XCTAssertEqual(resistance("Stretch"), 0)
        XCTAssertEqual(resistance("Plank hold"), 0)
        XCTAssertEqual(resistance("Leg press", kg: 100, gear: "Machine"), 71)
        XCTAssertEqual(resistance("Squat", kg: 60, gear: "Barbell"), 137)
    }

    func testWorkoutIntervalsRecoveryAndPauses() throws {
        let periods = [DateInterval(start: date(500), end: date(1000)),
                       DateInterval(start: date(0), end: date(200)),
                       DateInterval(start: date(100), end: date(300))]
        let active = trace(0..<1000, bpm: 145)
        let cooldown = trace(1059..<1062, bpm: 110) + trace(1120..<1122, bpm: 90) + trace(1299..<1302, bpm: 148)
        let report = MetricsEngine.workout(samples: active + cooldown, periods: periods, profile: profile)
        let comparison = MetricsEngine.workout(samples: active, periods: periods, profile: profile)
        XCTAssertEqual(report.zoneSeconds.reduce(0,+), 798)
        XCTAssertEqual(report.strain, comparison.strain)
        XCTAssertNotNil(report.strain)
        XCTAssertEqual(report.energyKcal, comparison.energyKcal)
        XCTAssertNotNil(report.energyKcal)
        XCTAssertNil(comparison.recovery)
        let pulse = try XCTUnwrap(report.recovery)
        XCTAssertEqual(pulse.after1Minute, 35)
        XCTAssertNil(pulse.after2Minutes)
        XCTAssertEqual(pulse.after5Minutes, -3)
        XCTAssertNil(MetricsEngine.workout(samples: trace(0..<1000, bpm: 99) + cooldown,
                                            periods: periods, profile: profile).recovery)
        XCTAssertNil(MetricsEngine.workout(samples: trace(0..<1000, bpm: 155, every: 11) + cooldown,
                                            periods: periods, profile: profile).recovery)
    }
}

final class StagingTests: XCTestCase {
    private func directConcentration(_ signal: [Double]) throws -> Double {
        let n = Double(signal.count) / 4
        var powers = [Double]()
        for k in Int(ceil(n * 0.15))...Int(floor(n * 0.4)) {
            var x = 0.0, y = 0.0
            for (i, value) in signal.enumerated() {
                let angle = 2 * Double.pi * Double(k * i) / Double(signal.count)
                x += value * cos(angle)
                y += value * sin(angle)
            }
            powers.append(x*x + y*y)
        }
        return try XCTUnwrap(powers.max()) / powers.reduce(0, +)
    }

    func testSpectrumMatchesIndependentFourHertzDirectDFT() throws {
        var model = RespiratorySpectrum()
        XCTAssertNil(model.concentration(Array(repeating: 1000.0, count: 210)[...]))
        for n in [11, 30, 78, 209] {
            let rr = (0...n).map { 980 + 35 * sin(1.7 * Double($0)) + Double(($0 * 17) % 44) }
            var y: [Double] = []
            for i in 0..<n {
                for j in 0...3 { y.append(rr[i] + (rr[i+1] - rr[i]) * Double(j) / 4) }
            }
            let expected = try directConcentration(y)
            XCTAssertEqual(try XCTUnwrap(model.concentration(rr[...])), expected, accuracy: 1e-9)
        }
    }

    func testMultipleIntervalsPerSecondMatchDirectFourHertzTransform() throws {
        var model = RespiratorySpectrum()
        for n in [17, 38, 117, 209] {
            let incoming = (0...n).map { Double(715 + (17 * $0) % 143) }
            let jumps: [Double] = (0...n).map { $0.isMultiple(of: 3) ? Double(30 + $0 % 31) : 0 }
            // A jump at the final second falls outside this half-open grid.
            var signal = [Double]()
            for i in 0..<n {
                signal.append(incoming[i])
                let outgoing = incoming[i] + jumps[i]
                for j in 1...3 {
                    signal.append(outgoing + (incoming[i+1] - outgoing) * Double(j) / 4)
                }
            }
            let expected = try directConcentration(signal)
            let actual = try XCTUnwrap(model.concentration(incoming[...], jumps: jumps[...]))
            XCTAssertEqual(actual, expected, accuracy: 1e-9)
            XCTAssertNil(model.concentration(incoming[...], jumps: jumps.dropFirst()))
        }
    }

    func testStageRunsRespectWindowAndHoles() throws {
        let samples = (0..<7200).compactMap { i -> MetricSample? in
            if (1800..<3000).contains(i) { return nil }
            let pulse = 56 + 5 * sin(Double(i) * 0.003)
            return MetricSample(at: date(i), heartRate: pulse, rrMilliseconds: 60_000 / pulse,
                                motion: i % 1200 < 30 ? 0.4 : 0.001)
        }
        let req = input(samples, night: .init(start: date(0), end: date(7200)))
        let stages = try XCTUnwrap(MetricsEngine.evaluate(req).sleep?.stages)
        XCTAssertTrue(stages.contains(.init(start: date(1800), end: date(3000), stage: .unknown)))
        XCTAssertEqual(stages.first?.start, date(0))
        XCTAssertEqual(stages.last?.end, date(7200))
        for (a, b) in zip(stages, stages.dropFirst()) {
            XCTAssertEqual(a.end, b.start)
            XCTAssertNotEqual(a.stage, b.stage)
        }
    }
}

final class WakeTests: XCTestCase {
    private func quietNight(_ days: Int = 14) -> DayInput {
        let rows = (1...days).map { DayHistory(day: date(-86400 * $0), restingHR: 55,
                                              strain: 7, sleepMinutes: 480, recovery: 82) }
        var req = input(trace(-3600..<7*3600), history: rows)
        req.asOf = date(7*3600)
        return req
    }

    func testGreenBoundRequiresCalibratedHistoryAndObservedSleep() throws {
        let req = quietNight()
        let live = try XCTUnwrap(MetricsEngine.wakeEvidence(req))
        XCTAssertFalse(live.awake)
        XCTAssertEqual(live.minutesAsleep, 480)
        XCTAssertEqual(live.observed, date(7*3600 - 1))
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(live.lowerRecoveryBound), 67)
        XCTAssertNil(MetricsEngine.evaluate(req).sleep)
        XCTAssertNil(MetricsEngine.wakeEvidence(quietNight(9))?.lowerRecoveryBound)
        var early = req
        early.asOf = date(3*3600)
        XCTAssertNil(MetricsEngine.wakeEvidence(early)?.lowerRecoveryBound)
        var stale = req
        stale.asOf = date(7*3600 + 60)
        XCTAssertNil(MetricsEngine.wakeEvidence(stale))
        stale.asOf = date(7*3600)
        stale.samples = trace(-3600..<7*3600, every: 2)
        XCTAssertNil(MetricsEngine.wakeEvidence(stale))
        stale = req
        stale.workouts = [.init(start: date(6*3600), end: date(7*3600))]
        XCTAssertNil(MetricsEngine.wakeEvidence(stale))
        stale = req
        stale.detectSleep = false
        XCTAssertNil(MetricsEngine.wakeEvidence(stale))
    }

    func testAwakeRequiresSustainedCoincidentPulseAndMotion() throws {
        var req = input(trace(0..<180, bpm: 95, motion: 0.25))
        req.asOf = date(180)
        let active = try XCTUnwrap(MetricsEngine.wakeEvidence(req))
        XCTAssertTrue(active.awake)
        XCTAssertNil(active.minutesAsleep)
        XCTAssertNil(active.lowerRecoveryBound)
        req.samples = trace(0..<180, bpm: 95)
        XCTAssertNil(MetricsEngine.wakeEvidence(req))
        req.samples = trace(0..<180, bpm: 55, motion: 0.25)
        XCTAssertNil(MetricsEngine.wakeEvidence(req))
        req.samples = trace(0..<150, bpm: 95, motion: 0.25)
        XCTAssertNil(MetricsEngine.wakeEvidence(req))
    }

    func testProjectionThresholdBandAndBadInputs() {
        func scenario(_ scores: [Double], _ strain: Double? = nil, _ sleep: Double = 480) -> RecoveryProjection? {
            RecoveryProjection(recentRecovery: scores, recentStrain: [8, 8], lastStrain: strain,
                               sleepMinutes: sleep, needMinutes: 480)
        }
        XCTAssertNil(scenario([90, 90, 90, 90]))
        XCTAssertNil(scenario([90, 90, 90, 90, .nan]))
        let solid = Array(repeating: 75.0, count: 10)
        XCTAssertNil(scenario(solid, .infinity))
        XCTAssertNil(scenario(solid, nil, -1))
        XCTAssertEqual(scenario(solid)?.lower, 67)
        XCTAssertEqual(scenario(Array(solid.prefix(5)))?.lower, 61)
        XCTAssertEqual(scenario(solid, 20)?.estimate, 63)
        XCTAssertEqual(scenario(solid, 8, 240)?.estimate, 68)
        XCTAssertEqual(scenario([50, 60, 70, 80, 90])?.estimate, 62)
    }
}

final class FitnessTests: XCTestCase {
    func testWeeklyEstimatesRequireCoverageAndUseWaistOnlyForOxygen() throws {
        var req = input(history: past(3))
        XCTAssertNil(MetricsEngine.evaluate(req).fitness)
        req.history = (1...7).map { DayHistory(day: date(-86400 * $0), restingHR: 65, strain: 6.3) }
        let base = try XCTUnwrap(MetricsEngine.evaluate(req).fitness)
        XCTAssertEqual(base.age, 25)
        XCTAssertNil(base.estimatedVO2Max)
        req.profile.waistCm = 80
        let withWaist = try XCTUnwrap(MetricsEngine.evaluate(req).fitness)
        XCTAssertEqual(withWaist.age, base.age)
        XCTAssertEqual(try XCTUnwrap(withWaist.estimatedVO2Max), 54.405, accuracy: 0.001)
        req.profile.sex = .unspecified
        XCTAssertNil(MetricsEngine.evaluate(req).fitness)
    }

    func testReadinessRangeAndReset() throws {
        let req = input(history: past(13))
        let history = History(req, bounds: DayBounds(req))
        let stable = try XCTUnwrap(HRVTrend(history: history, tonight: 50, reset: nil))
        XCTAssertEqual(stable.tier, .normal)
        XCTAssertEqual(stable.baseline, 50, accuracy: 0.001)
        XCTAssertFalse(stable.overreachingWatch)
        XCTAssertNil(HRVTrend(history: history, tonight: 50, reset: date(-86400)))
        XCTAssertNil(HRVTrend(history: history, tonight: nil, reset: nil))
        var changed = req
        changed.history = (1...59).map { DayHistory(day: date(-86400 * $0), hrv: $0 <= 6 ? 25 : 55) }
        let drop = History(changed, bounds: DayBounds(changed))
        XCTAssertEqual(HRVTrend(history: drop, tonight: 25, reset: nil)?.tier, .suppressed)
    }
}

final class GoalTests: XCTestCase {
    func testRangeBoundsAndProgress() {
        XCTAssertEqual(TrainingGoal(target: 10, strain: 8.5).progress, .within)
        XCTAssertEqual(TrainingGoal(target: 10, strain: 11).progress, .within)
        XCTAssertEqual(TrainingGoal(target: 10, strain: 11.5).progress, .above)
        XCTAssertEqual(TrainingGoal(target: 21, strain: 0).progress, .below)
        XCTAssertEqual(TrainingGoal(target: 21, strain: nil).upper, 21)
        XCTAssertEqual(TrainingGoal(target: 21, strain: nil).progress, .unknown)
    }
}
