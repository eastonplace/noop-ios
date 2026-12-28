import Foundation
import NOOPMetrics
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOPPipeline

struct WorkoutHeartTests {
    @Test func linkedHeartChecksIdentityExcludesPausesAndRespectsSensorGaps() async throws {
        let context = try await Context()
        let start = context.instant
        func at(_ offset: Double) -> Date { start.addingTimeInterval(offset) }
        var draft = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: start, end: at(12), seconds: 10)
        draft.workingPeriods = [.init(start: start, end: at(4)), .init(start: at(6), end: at(12))]
        draft.zoneMaximumBPM = 200
        let record = draft
        try await context.client.record(record)
        try await context.put([
            .init(.heartRate, at: start, value: 115, transport: "historical"),
            .init(.heartRate, at: start, value: 210, transport: "standard"),
            .init(.heartRate, at: at(1), value: 120, transport: "realtime"),
            .init(.heartRate, at: at(2), value: 230, transport: "historical", suspect: true),
            .init(.heartRate, at: at(3), value: 130, transport: "historical"),
            .init(.heartRate, at: at(4), value: 235, transport: "historical"),
            .init(.heartRate, at: at(5), value: 230, transport: "historical"),
            .init(.heartRate, at: at(6), value: 160, transport: "whoop5_historical"),
            .init(.heartRate, at: at(7), value: 170, transport: "standard"),
            .init(.heartRate, at: at(8), value: 220, transport: "historical"),
            .init(.worn, at: at(8), value: 0, transport: "event"),
            .init(.heartRate, at: at(9), value: 220, transport: "historical"),
            .init(.worn, at: at(10), value: 1, transport: "event"),
            .init(.heartRate, at: at(10), value: 210, transport: "healthKit"),
            .init(.heartRate, at: at(10), value: 220, transport: "whoop4_realtime"),
            .init(.heartRate, at: at(11), value: 155, transport: "realtime"),
            .init(.heartRate, at: at(12), value: 239, transport: "historical"),
        ])
        let data = try await context.client.heartDetails(for: record, profile: context.model)
        #expect(data.zoneTimes == [0, 1, 0, 0, 1, 0])
        #expect(data.maximumBPM == 200 && !data.estimated)
        #expect(data.heartRate.map(\.bpm) == [115, 120, 130, 160, 170, 155])
        #expect(data.heartRate.map(\.segment) == [1, 1, 2, 3, 3, 4])
        #expect(data.maxBPM == 170)
        #expect(try await context.client.loadRecorded(record.id) == record)
        draft.sport = "Yoga"
        let unrelated = draft
        await #expect(throws: StorageError.invalid("workout link")) {
            try await context.client.heartDetails(for: unrelated, profile: context.model)
        }
        _ = try await SourceSession.activate(Source(id: "other", model: "WHOOP 4.0"), in: context.store)
        _ = try await SourceSession.activate(context.client.source, in: context.store)
        await #expect(throws: StorageError.staleSource) {
            try await context.client.heartDetails(for: record, profile: context.model)
        }
        try await context.finish()
    }

    @Test func fractionalPausesAndRecoveryNeverReplaceActiveSeconds() async throws {
        let context = try await Context()
        let start = context.instant
        func at(_ offset: Double) -> Date { start.addingTimeInterval(offset) }
        var run = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: start, end: at(5.5), seconds: 4)
        run.workingPeriods = [.init(start: start, end: at(1.5)), .init(start: at(3), end: at(5.5))]
        try await context.client.record(run)
        try await context.put([
            .init(.heartRate, at: start, value: 120, transport: "historical"),
            .init(.heartRate, at: at(1.2), value: 125, transport: "standard"),
            .init(.heartRate, at: at(1.8), value: 230, transport: "historical"),
            .init(.heartRate, at: at(3), value: 130, transport: "historical"),
            .init(.heartRate, at: at(4), value: 135, transport: "historical"),
            .init(.heartRate, at: at(5.8), value: 235, transport: "historical"),
        ])
        let data = try await context.client.heartDetails(for: run, profile: context.model)
        #expect(data.heartRate.map(\.bpm) == [120, 125, 130, 135])
        #expect(data.zoneTimes?.reduce(0, +) == 2)
        try await context.finish()
    }

    @Test func enrichmentPreservesFrozenCoverageAndExistingScoring() async throws {
        let context = try await Context()
        let start = context.instant
        var record = TrainingRecord(id: UUID(), title: "Run", sport: "Running",
                                    start: start, end: start.addingTimeInterval(900))
        record.zoneMaximumBPM = 200
        record.zoneTimes = [0, 50, 30, 0, 0, 0]
        try await context.put((0..<900).map { i in
            SensorSample(.heartRate, at: start.addingTimeInterval(Double(i)), value: 175, transport: "historical")
        })
        let scores = try await context.client.analyze(record, profile: context.model)
        let enriched = try await context.client.enrich(record, profile: context.model)
        #expect(enriched.zoneTimes == record.zoneTimes)
        #expect(enriched.zoneMaximumBPM == 200)
        #expect(scores.strain != nil && enriched.strain == scores.strain)
        #expect(enriched.energyKcal == scores.energyKcal)
        try await context.finish()
    }

    @Test func whoopCSVArraysRemainEstimatesAndOnlyMatchingCachedArraysAreRepaired() async throws {
        let context = try await Context()
        let start = context.instant
        let row = StoredWorkout(id: UUID(), start: start, end: start.addingTimeInterval(600),
                                sport: "Running", origin: "import.whoop", duration: 600,
                                zonesJSON: "[0,120,0,0,180,0]")
        var history = ImportedHistory()
        history.workouts = [row]
        _ = try await context.store.importHistory(history, origin: row.origin, fingerprint: "csv-run", for: context.client.token)
        let rows = try await context.client.pastWorkouts(before: row.end.addingTimeInterval(1))
        let run = try #require(rows.first { $0.id == row.id })
        #expect(run.measuredZoneTimes == nil)
        #expect(run.importedZones?.percentages == [20, nil, nil, 30, nil])
        var cached = run
        cached.importedZones = nil
        cached.zoneTimes = [0, 120, 0, 0, 180, 0]
        #expect(try await context.client.legacyZones(for: cached) == run.importedZones)
        cached.zoneTimes[1] = 110
        #expect(try await context.client.legacyZones(for: cached) == nil)
        await #expect(throws: StorageError.invalid("workout link")) {
            try await context.client.heartDetails(for: run, profile: context.model)
        }
        try await context.finish()
    }
}
