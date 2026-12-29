import Foundation
import Testing
import NOOPStorage
import NOOPLogic
import NOOPPipeline
@testable import NOOPInsights

private let clock = DayClock(TimeZone(identifier: "America/New_York")!)
private let end = clock.start("2026-11-08")!

private func day(_ index: Int, recovery: Double? = 60, load: Double? = 10,
                 hrv: Double? = 45, need: Double? = 480) -> InsightDay {
    let date = clock.shifted(end, by: index)
    let name = clock.key(date)
    var value = DaySummary(day: name, model: "fixture", recovery: recovery, strain: load.map { $0 / 0.21 })
    value.hrv = hrv
    value.metrics["sleepNeed"] = need
    return InsightDay(id: name, date: date, summary: value, report: nil, night: nil, body: BodyLog())
}

private func snapshot(_ rows: [InsightDay], reset: Date? = nil) -> InsightSnapshot {
    .init(days: rows, clock: clock, baselineStart: reset)
}

struct WindowTests {
    @Test func weeklyChangesRequireIndependentCoverage() throws {
        let sparse = (-13...0).map { i in
            day(i, recovery: [-13,-10,-9,-6,-4,-3,-1,0].contains(i) ? Double(80 + i) : nil)
        }
        let first = try #require(snapshot(sparse).pairs.first)
        #expect(first.week.count == 5 && first.prior.count == 3)
        #expect(first.change == nil)
        let rich = snapshot((-13...0).map { day($0, recovery: $0 < -6 ? 60 : 80) })
        #expect(rich.pairs.first?.change == 20)
        #expect(rich.pairs.first?.mean == 80)
        #expect(rich.reviewText(units: .init()).contains("7/7"))
    }

    @Test func explicitZerosDifferFromMissingAndOrderingRetainsGaps() {
        let data = [day(-3, recovery: 0), day(-2, recovery: nil), day(-1, recovery: 63), day(0, recovery: 61)]
        let points = PlotPoint.build(data) { $0.value(.recovery) }
        #expect(points.map(\.value) == [0,63,61])
        #expect(points.map(\.segment) == [0,1,1])
        #expect(snapshot(data).pairs.first?.mean == 124.0/3.0)
    }

    @Test func priorBandNeverIncludesSelectedReading() throws {
        let band = try #require(PersonalBand((0...10).map(Double.init)))
        #expect(band.lower == 1 && band.upper == 9)
        #expect(PersonalBand(Array(repeating: 80, count: 9)) == nil)
        let rows = (-20...0).map { day($0, hrv: $0 == 0 ? 90 : 35) }
        let hrv = try #require(snapshot(rows).monitor.first)
        #expect(hrv.band?.upper == 35 && hrv.position == .high)
        let split = snapshot(rows, reset: clock.shifted(end, by: -5))
        #expect(split.monitor.first?.observations == 5 && split.monitor.first?.position == nil)
    }

    @Test func forecastRequiresCurrentDataAndKeepsTheSavedScore() throws {
        let rows = (-14...0).map { day($0) }
        let data = snapshot(rows)
        let normal = try #require(data.recovery(after: 480))
        #expect(normal.nights == 14)
        #expect(normal.estimate == 60)
        let short = try #require(data.recovery(after: 240))
        #expect(short.estimate == 53 && short.lower < short.estimate && short.upper > short.estimate)
        #expect(data.current.value(.recovery) == 60)
        #expect(snapshot(Array(rows.suffix(5))).recovery(after: 480) == nil)
        #expect(snapshot(Array(rows.dropLast()) + [day(0, need: nil)]).recovery(after: 480) == nil)
        #expect(snapshot(Array(rows.dropLast()) + [day(0, load: nil)]).recovery(after: 480) == nil)
        #expect(snapshot(rows, reset: end).recovery(after: 480) == nil)
    }

    @Test func validStoredReportDoesNotRequireUnrelatedArrays() throws {
        let payload = Data("""
        {"modelID":"example","unrelated":[1,2,3],
         "fitness":{"age":35,"coveredDays":7,"restingHRYears":2,"activityYears":-1,"estimatedVO2Max":43},
         "trainingLoad":{"acute":8,"chronic":6,"measuredDays":31},
         "hrvTrend":{"tier":"normal","baseline":40,"low":35,"high":45,"overreachingWatch":false}}
        """.utf8)
        let report = try JSONDecoder().decode(InsightReport.self, from: payload)
        #expect(report.fitness?.age == 35)
        #expect(report.trainingLoad?.chronic == 6)
        #expect(report.hrvTrend?.baseline == 40)
    }
}

struct RhythmTests {
    private func bins(days: Int, peak: Double = 17, amplitude: Double = 10, excludeNight: Bool = false) -> [ClockEstimate.Reading] {
        var values: [ClockEstimate.Reading] = []
        for day in 0..<days {
            for hour in 0..<24 where hour > 5 || !excludeNight {
                let hour = Double(hour) + 0.5
                let signal = amplitude * cos((hour - peak) * .pi / 12)
                values.append(.init(day: String(day), hour: hour, bpm: 70 + signal))
            }
        }
        return values
    }

    @Test func fittedPeakAndOffsetAreCircular() throws {
        let estimate = try #require(ClockEstimate.fit(bins(days: 8)))
        #expect(abs(estimate.peak - 17) < 1e-8)
        #expect(abs(estimate.wake - 7.5) < 1e-8)
        #expect(abs(estimate.amplitude - 10) < 1e-8 && abs(estimate.center - 70) < 1e-8)
        #expect(ClockEstimate.offset(from: 23.5, to: 0.5) == 1)
        #expect(ClockEstimate.offset(from: 0.5, to: 23.5) == -1)
        let typical = try #require(ClockEstimate.typicalHour([23,23.5,0.5,1]))
        #expect(abs(ClockEstimate.offset(from: typical, to: 0)) < 0.001)
    }

    @Test func insufficientOrUnbalancedDataDoesNotProduceAPhase() {
        #expect(ClockEstimate.fit([]) == nil)
        #expect(ClockEstimate.fit(bins(days: 6)) == nil)
        #expect(ClockEstimate.fit(bins(days: 14, amplitude: 2)) == nil)
        #expect(ClockEstimate.fit(bins(days: 14, excludeNight: true)) == nil)
        #expect(ClockEstimate.typicalHour([0,6,12,18]) == nil)
        #expect(ClockEstimate.typicalHour([6,6,6]) == nil)
    }
}

struct BodyTests {
    @Test func officialInputsRemainSeparateFromManualObservations() {
        let row = DaySummary(day: "2026-11-08", model: "2.0.4",
                             metrics: ["weight":80,"lean_mass":70,"body_fat":12.5,"waist_cm":80])
        let merged = BodyLog.merge(.init(weight:77), row:row, currentHealthWeight:76)
        #expect(merged.weight == 77 && merged.lean == 70 && merged.fat == 12.5)
        #expect(row.read(.weight) == 80)
        #expect(BodyLog.merge(nil, row:nil, currentHealthWeight:76).weight == 76)
        for field in Attribute.allCases {
            let units = DisplayUnits(metric:false)
            let converted = field.converted(50, units:units)
            #expect(abs(field.canonical(converted, units:units) - 50) < 1e-9)
        }
    }

    @Test func snapshotPreservesDaylightSavingBoundarySourceAndConcurrentChanges() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Insights-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HealthStore(url: dir.appending(path: "test.sqlite"))
        let session = try await SourceSession.activate(.init(id: "A", model: "WHOOP 5"), in: store)
        let key = clock.key(end)
        var legacy = DaySummary(day:key, model:"2.0.4", recovery:85, strain:60)
        legacy.metrics["fitness_age"] = 32
        legacy.metrics["vo2max_est"] = 41
        legacy.payload = Data([1,2,3])
        try await store.save(legacy, for:session.token)
        let wake = end.addingTimeInterval(7 * 3600)
        let bed = wake.addingTimeInterval(-8 * 3600)
        try await store.save(StoredSleep(start:bed, end:wake), for:session.token)
        let observation = BodyLog(weight:75, waist:85)
        try await observation.save(session, day:key, replacing:.init())
        let result = try await InsightReader.load(session, through:end, clock:clock, reset:nil)
        #expect(result.days.count == 90 && Set(result.days.map(\.id)).count == 90)
        #expect(result.days.contains { $0.id == "2026-11-01" })
        #expect(result.current.value(.weight) == 75)
        #expect(result.selectedLog.waist == 85)
        #expect(result.latestFitness?.estimatedAge == 32 && result.current.oxygenCapacity == 41)
        #expect(result.current.report == nil && result.current.value(.recovery) == 85)
        #expect(result.current.night == DateInterval(start:bed, end:wake))
        await #expect(throws: StorageError.concurrentChange) {
            try await BodyLog(weight:78).save(session, day:key, replacing:.init())
        }
        try await BodyLog().save(session, day:key, replacing:observation)
        let next = try await SourceSession.activate(.init(id:"B",model:"WHOOP 4"), in:store)
        let blank = try await InsightReader.load(next, through:end, clock:clock, reset:nil)
        #expect(blank.latestFitness == nil && blank.current.value(.recovery) == nil)
        #expect(blank.selectedLog.empty)
        await #expect(throws: StorageError.staleSource) {
            try await observation.save(session, day:key, replacing:.init())
        }
        await store.close()
    }
}

@Test func clockReaderUsesOnlyCompletedLocalDays() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: "Clock-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try HealthStore(url: dir.appending(path: "fixture.sqlite"))
    let session = try await SourceSession.activate(.init(id:"clock",model:"WHOOP 5"), in:store)
    let utc = DayClock(TimeZone(secondsFromGMT: 0)!)
    let midnight = utc.start(of:end)
    func samples(_ offset: Int) -> SensorBatch {
        var rows = [SensorSample]()
        let day = utc.shifted(midnight, by:offset)
        for hour in stride(from:0, to:24, by:2) {
            let value = (78 + 15 * cos((Double(hour) + 0.5 - 18) * .pi / 12)).rounded()
            for i in 0..<120 {
                let time = day.addingTimeInterval(Double(hour * 3600 + i * 30))
                rows.append(.init(.heartRate, at:time, value:value, transport:"historical"))
            }
        }
        return SensorBatch(id:"clock-\(offset)", samples:rows)
    }
    for offset in -6...0 { try await store.ingest(samples(offset), for:session.token) }
    #expect(try await ClockEstimate.load(session, before:midnight, clock:utc) == nil)
    try await store.ingest(samples(-7), for:session.token)
    let value = try await ClockEstimate.load(session, before:midnight, clock:utc)
    #expect(value?.days == 7)
    #expect(abs((value?.peak ?? 0) - 18) < 0.15)
    await store.close()
}

struct RecoveryComparisonTests {
    @Test func sleepUsesWakeDayAndIgnoresUnmeasuredNights() {
        let rows = (-10...0).map { i -> InsightDay in
            let d = day(i, recovery: i == -1 ? nil : (i < -5 ? 40 : 80))
            var row = d.summary
            row?.totalSleepMin = i == -10 ? nil : (i < -5 ? 390 : 480)
            return InsightDay(id: d.id, date: d.date, summary: row, report: nil, night: nil, body: d.body)
        }
        let result = RecoveryComparison(data: snapshot(rows), factor: .sleep, days: 30, units: .init())
        #expect(result.samples.count == 9)
        #expect(result.cuts == [480])
        let split = result.groups(at: 480)
        #expect(split.below.count == 4 && split.below.mean == 40)
        #expect(split.above.count == 5 && split.above.mean == 80)
    }

    @Test func strainUsesPriorCivilDayAndNeverBridgesGapsOrReset() {
        let rows = [day(-5), day(-4, load: 0), day(-3, recovery: 58), day(-1, load: 10.5), day(0, recovery: 90)]
        let data = snapshot(rows, reset: clock.shifted(end, by: -4))
        let result = RecoveryComparison(data: data, factor: .strain, days: 30, units: .init(strain100: true))
        #expect(result.samples.map(\.input) == [0, 50])
        #expect(result.samples.map(\.recovery) == [58, 90])
        #expect(result.groups(at: 50).above.mean == nil)
        #expect(RecoveryComparison(data: data, factor: .strain, days: 1, units: .init()).samples.isEmpty)
    }

    @Test func splitKeepsTiesTogetherAndCentersOnMeasuredDays() {
        let rows = [8.0, 8, 10, 10, 14, 14, 14, 15, 0].enumerated().map { day($0.offset - 8, load: $0.element) }
        let result = RecoveryComparison(data: snapshot(rows), factor: .strain, days: 30, units: .init())
        #expect(result.cuts == [10, 14, 15])
        #expect(result.cuts[result.defaultIndex] == 14)
        let flat = RecoveryComparison(data: snapshot([day(-1), day(0)]), factor: .strain, days: 30, units: .init())
        #expect(flat.cuts.isEmpty)
    }
}
