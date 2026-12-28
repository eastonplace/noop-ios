import Foundation
import NOOPMetrics
import Testing
@testable import NOOPTraining

struct WorkoutHeartTests {
    private func run(_ seconds: Double = 10) -> TrainingRecord {
        TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: noon, end: plus(seconds))
    }

    @Test func recorderPreservesFrozenMaximumAndExcludesPause() throws {
        var session = TrainingSession(sport: "Running", now: noon, maximum: 200)
        for (at, bpm) in [(0.0, 120), (2, 130)] {
            #expect(session.heart.add(bpm: bpm, at: plus(at), maxHR: 200) == true)
        }
        #expect(session.apply(.pause, at: plus(3)) == true)
        #expect(session.apply(.resume, at: plus(5)) == true)
        #expect(session.heart.add(bpm: 180, at: plus(5), maxHR: 200) == true)
        #expect(session.heart.add(bpm: 160, at: plus(8), maxHR: 200) == true)
        #expect(session.apply(.pause, at: plus(9)) == true)
        let data = try PropertyListEncoder().encode(session.record(route: []))
        let saved = try PropertyListDecoder().decode(TrainingRecord.self, from: data)
        #expect(saved.zoneMaximumBPM == 200)
        #expect(saved.measuredZoneTimes == [0, 0, 2, 0, 0, 3])
        #expect(saved.heartRate.map(\.segment) == [0, 1])
        #expect(saved.heartPeriods == session.periods)
        let old = try PropertyListEncoder().encode(run())
        #expect(try PropertyListDecoder().decode(TrainingRecord.self, from: old).zoneMaximumBPM == nil)
    }

    @Test func onlyConsecutiveActiveSecondsCountEvenOnImmediateResume() throws {
        var record = run()
        record.workingPeriods = [.init(start: noon, end: plus(2)), .init(start: plus(2), end: plus(4)),
                                 .init(start: plus(6), end: plus(10))]
        record.seconds = 8
        let pulses: [Double] = [99, 100, 120, 140, 230, 230, 160, 180, .nan, 175, 240]
        let samples = pulses.enumerated().map { MetricSample(at: plus(Double($0.offset)), heartRate: $0.element) }
        let details = try WorkoutHeartDetails(record: record, samples: samples, currentMaximum: 200, recovery: nil)
        #expect(details.zoneTimes == [1, 0, 1, 0, 1, 0])
        #expect(details.heartRate.map(\.bpm) == [99, 100, 120, 140, 160, 180, 175])
        #expect(details.heartRate.map(\.segment) == [1, 1, 2, 2, 3, 3, 4])
        #expect(details.maxBPM == 180)
        #expect(details.averageBPM == 139)
        #expect(details.estimated && details.maximumBPM == 200)
        record.zoneMaximumBPM = 200
        let frozen = try WorkoutHeartDetails(record: record, samples: samples, currentMaximum: 170, recovery: nil)
        #expect(!frozen.estimated && frozen.maximumBPM == 200)
        #expect(frozen.zoneTimes == details.zoneTimes)
    }

    @Test func sparseChartCorruptAndImportedDataAreNeverReclassified() throws {
        var record = run(30)
        let sparse = [0, 10, 20].map { MetricSample(at: plus(Double($0)), heartRate: 160) }
        let dense = [0, 1, 2].map { MetricSample(at: plus(Double($0)), heartRate: 160) }
        func details(_ record: TrainingRecord, _ samples: [MetricSample]) throws -> WorkoutHeartDetails {
            try WorkoutHeartDetails(record: record, samples: samples, currentMaximum: 200, recovery: nil)
        }
        record.heartRate = try details(record, sparse).heartRate
        #expect(try details(record, []).zoneTimes == nil)
        #expect(try details(record, sparse).zoneTimes == nil)
        #expect(record.measuredZoneTimes == nil)
        record.importedZones = ImportedZoneSplit(percentages: [0, 30, nil, nil, nil], duration: 30)
        #expect(try details(record, dense).zoneTimes == nil)
        record.importedZones = nil
        for invalid: [Double] in [[10], [31, 0, 0, 0, 0, 0], [.nan, 0, 0, 0, 0, 0], [10, -1, 0, 0, 0, 0]] {
            record.zoneTimes = invalid
            #expect(record.measuredZoneTimes == nil)
            #expect(try details(record, dense).zoneTimes == nil)
        }
        record.zoneTimes = [10, 0, 2, 0, 0, 0]
        #expect(record.measuredZoneTimes == record.zoneTimes)
        #expect(try details(record, dense).zoneTimes == nil)
        record.seconds = 20
        #expect(record.heartPeriods == nil)
        record.workingPeriods = [.init(start: noon, duration: 10), .init(start: plus(9), duration: 10)]
        #expect(record.heartPeriods == nil)
    }

    @Test func cachedCSVSecondsBecomeEstimatesWithoutWrites() async throws {
        var cachedRun = run(600)
        cachedRun.zoneTimes = [0, 120, 0, 0, 180, 0]
        let old = cachedRun
        let page = try PropertyListEncoder().encode([old])
        let split = try #require(ImportedZoneSplit(percentages: [20, nil, nil, 30, nil], duration: 600))
        let persistence = TrainingPersistence(
            load: { $0 == "training.legacy.1" ? page : nil },
            save: { _, _ in Issue.record("Unexpected write") }, complete: { _ in Issue.record("Unexpected completion") },
            legacyLift: { nil }, legacyWorkouts: { Issue.record("Unexpected history scan"); return [] },
            legacyZones: { $0 == old ? split : nil }, enrich: { $0 }, loadRecorded: { _ in nil })
        let recovered = try await persistence.detail(old.id, page: 1)
        #expect(recovered.importedZones == split)
        #expect(recovered.measuredZoneTimes == nil)
        #expect(TrainingSummary(recovered).zones == nil)
    }
}
