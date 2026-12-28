import Foundation
import NOOPBluetooth
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import NOOPTraining
import Testing
@testable import NOOPPipeline

struct Context {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("NOOP-check-\(UUID())")
    let clock = DayClock(.gmt)
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    let device = UUID()
    let client: SourceSession
    let model: AthleteProfile
    var store: HealthStore { client.store }
    init() async throws {
        let db = try await StoreLocation.open(under: root)
        client = try await SourceSession.activate(Source(id: "test", model: "WHOOP 5.0", peripheralID: device), in: db)
        model = AthleteProfile(age: 33, maximumHR: 190, restingHR: 50, weightKg: 77, heightCm: 183, sex: .male)
    }
    func finish() async throws {
        await store.close()
        try FileManager.default.removeItem(at: root)
    }
    func put(_ observations: [SensorSample]) async throws {
        try await store.ingest(SensorBatch(id: UUID().uuidString, samples: observations), for: client.token)
    }
    func captured(_ id: UUID) throws -> StrapBatch {
        // Published WHOOP 5 history block with a real cursor. No live strap access.
        let frames = [
            "aa012c0001002cd1312c0184a3266ad7230d0000005200000000000000320000002600000001000000000000000b010034497926",
            "aa01740001003fb12f1280733d8401b69f266a66460066025a0265020000000000007b0a8d656463ff0012163cf6a439bf2924fd3ed763fe3e3200aa000000000000000000f7000901f10b0007010c020c00000000000000000000000000000000000000000000000100656f1e1e0000009d61a7c00000003e862817",
            "aa011c00010023d1316a0284a3266a0a373d00000041b601001000000000000044d21e3d"
        ].map { s in
            let chars = Array(s)
            return Data(stride(from: 0, to: chars.count, by: 2).map { UInt8(String(chars[$0...($0+1)]), radix: 16)! })
        }
        return try StrapReplay.decode(frames, family: .whoop5, deviceID: id, observedAt: instant)
    }
}

struct FlowTests {
    @Test func packetToStorageSurvivesRestartRedeliveryAndSourceChange() async throws {
        let context = try await Context()
        let block = try context.captured(context.device)
        #expect(block.cursor == 112193)
        let receipt = try await context.client.commit(block)
        #expect(!receipt.replayed)
        let raw = try await context.store.rawBatch(id: receipt.id, source: context.client.id)
        #expect(raw?.count == block.frames.reduce(0) { $0 + $1.count + 4 })
        #expect(try await context.store.latestCursor(source: context.client.id) == block.endToken)
        let bpm = try await context.store.latestSamples(.heartRate, source: context.client.id)
        #expect(bpm.first?.value == block.samples.first?.bpm.map(Double.init))
        #expect(bpm.count == 1)
        await context.store.close()
        let db = try await StoreLocation.open(under: context.root)
        let resumed = try #require(try await SourceSession.current(in: db))
        let second = try await resumed.commit(block)
        #expect(second.replayed)
        #expect(second.sequence == receipt.sequence)
        #expect(try await db.pendingReceipts(source: resumed.id).count == 1)
        await #expect(throws: StorageError.staleSource) { try await resumed.commit(context.captured(UUID())) }
        _ = try await SourceSession.activate(Source(id: "second", model: "WHOOP 4.0"), in: db)
        _ = try await SourceSession.activate(resumed.source, in: db)
        await #expect(throws: StorageError.staleSource) { try await resumed.commit(block) }
        await db.close()
        try await context.finish()
    }

    @Test func workoutUsesRecordedPeriodsAndPersistsOneSummaryAndOneJob() async throws {
        let context = try await Context()
        let start = context.instant.addingTimeInterval(-1200)
        let finish = context.instant
        let workout = TrainingRecord(id: UUID(), title: "Intervals", sport: "Running", start: start, end: finish)
        let points = (0..<1200).map { n in
            SensorSample(.heartRate, at: start.addingTimeInterval(Double(n)), value: (400..<800).contains(n) ? 186 : 149,
                         transport: "historical")
        }
        try await context.put(points)
        // 600 1 Hz observations cover only 599 seconds. Short sessions have zones but no validated strain.
        var short = workout
        short.end = start.addingTimeInterval(600)
        short.seconds = 600
        let shortResult = try await context.client.enrich(short, profile: context.model)
        #expect(shortResult.strain == nil)
        #expect(shortResult.zoneTimes.reduce(0, +) == 599)
        let full = try await context.client.enrich(workout, profile: context.model)
        var adjusted = workout
        adjusted.seconds = 800
        adjusted.workingPeriods = [DateInterval(start: start, duration: 400),
                                   DateInterval(start: start.addingTimeInterval(800), duration: 400)]
        let partial = try await context.client.enrich(adjusted, profile: context.model)
        let fullStrain = try #require(full.strain)
        let partialStrain = try #require(partial.strain)
        #expect(fullStrain > partialStrain)
        #expect(partialStrain > 0)
        #expect((partial.energyKcal ?? 0) > 0)
        #expect((796...800).contains(partial.zoneTimes.reduce(0, +)))
        for _ in 0..<2 { try await context.client.record(partial) }
        #expect(try await context.client.loadRecorded(partial.id) == partial)
        let page = try await context.client.page(finish, clock: context.clock)
        #expect(page.sessions.count == 1)
        let jobs = try await context.store.blobIDs(namespace: "finished", source: context.client.id)
        #expect(jobs == [partial.id.uuidString])
        try await context.finish()
    }

    @Test func sensorsToDayAndReceiptAreAtomicAndOlderScoresStayPut() async throws {
        let context = try await Context()
        let day = context.clock.start(of: context.instant)
        let yesterday = context.clock.shifted(day, by: -1)
        let old = DaySummary(day: context.clock.key(yesterday), model: "2.0.4", recovery: 91, strain: 70, sleepScore: 85)
        try await context.store.save(old, for: context.client.token, sealed: true)
        var rows = [SensorSample(.heartRate, at: yesterday, value: 85, transport: "historical")]
        for n in 0..<600 {
            let stamp = day.addingTimeInterval(Double(n))
            rows.append(.init(.heartRate, at: stamp, value: 144, transport: "historical"))
            rows.append(.init(.stepCounter, at: stamp, value: Double(n + 100), transport: "historical"))
            rows.append(.init(.activityClass, at: stamp, value: n < 200 ? 2 : 3, transport: "historical"))
        }
        try await context.put(rows)
        let service = ScoringService()
        let options = DailyOptions(profile: context.model, clock: context.clock, modelStart: old.day)
        let now = day.addingTimeInterval(7200)
        #expect(try await service.refresh(context.client, options: options, reason: .foreground, now: now))
        let days = try await context.client.page(day, clock: context.clock)
        #expect(days.days.count == 2)
        #expect(days.days.first?.recovery == 91)
        #expect(days.summary?.steps == 199)
        #expect(days.summary?.sleepScore == nil)
        #expect(days.summary?.model == MetricsEngine.modelID)
        #expect(days.report?.strain != nil)
        #expect(try await context.store.pendingReceipts(source: context.client.id).isEmpty)
        #expect(try await !service.refresh(context.client, options: options, reason: .foreground, now: now))
        try await context.finish()
    }

    @Test func offWristAndSuspectBeatsDoNotBecomeVitals() throws {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        var input = InputStream(day: t)
        input.append([SensorSample(.heartRate, at: t, value: 80, transport: "historical"),
                      SensorSample(.worn, at: t, value: 0, transport: "historical"),
                      SensorSample(.skinTemperatureRaw, at: t, value: 900, transport: "historical"),
                      SensorSample(.heartRate, at: t.addingTimeInterval(1), value: 112, transport: "historical"),
                      SensorSample(.heartRate, at: t.addingTimeInterval(1), value: 88, transport: "healthKit")])
        let data = try input.finish(beats: [.init(.rr, at: t, value: 750, transport: "historical"),
                                            .init(.rr, at: t.addingTimeInterval(1), value: 500, transport: "historical", suspect: true)])
        #expect(data == [MetricSample(at: t.addingTimeInterval(1), heartRate: 112)])
    }
}
