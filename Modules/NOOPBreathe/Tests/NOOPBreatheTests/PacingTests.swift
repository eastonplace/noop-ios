import Foundation
import Testing
import NOOPLogic
import NOOPPipeline
import NOOPStorage
@testable import NOOPBreathe

private let anchor = Date(timeIntervalSince1970: 1_800_000_000)
private let quick = Plan(mode: .sweep)
private let full = Plan(mode: .sweep, full: true)
private func synthetic(_ plan: Plan) -> [BreathingAnalysis.Beat] {
    var result = [BreathingAnalysis.Beat]()
    for (index, pace) in plan.paces.enumerated() {
        let width = pace == 5.5 ? 83.0 : 35.0
        for second in 0..<120 {
            let signal = sin(2 * .pi * Double(second) * pace / 60)
            result.append(.init(at: Double(120 * index + second), ms: 950 + width * signal))
        }
    }
    return result
}

struct RhythmTests {
    @Test func catalog() {
        #expect(Rhythm.catalog.count == 22)
        #expect(Rhythm.catalog.filter { $0.phases.isEmpty }.count == 4)
        #expect(Set(Rhythm.catalog.map(\.id)).count == 22)
        for rhythm in Rhythm.catalog {
            for instant in [0.0, 4.5, 60, 1000.5, 1860.0] {
                let phase = rhythm.position(at: instant)
                #expect((0...1).contains(phase.fill))
                #expect((0...phase.phase.seconds).contains(phase.remaining))
                #expect(phase.breaths >= 0)
            }
        }
    }

    @Test func holdsRetainFullOrEmptyAndFinishCorrectly() throws {
        let box = try #require(Rhythm.catalog.first { $0.id == "Box" })
        #expect(box.position(at: 3.999).phase.action == .inhale)
        #expect(box.position(at: 4).phase.action == .hold)
        #expect(box.position(at: 7.999).fill == 1)
        #expect(box.position(at: 8).phase.action == .exhale)
        #expect(box.position(at: 12).fill == 0)
        #expect(box.position(at: 12).breaths == 1)
        #expect(box.position(at: 16).phase.action == .inhale)
        #expect(box.position(at: 16 * 50).breaths == 50)
        #expect(Plan(minutes: 0).limit == nil)
    }

    @Test func sweepTransitionsDoNotDrift() {
        #expect(quick.limit == 360)
        #expect(full.limit == 720)
        for plan in [quick,full] {
            for (index, pace) in plan.paces.enumerated() {
                let t = Double(120 * index)
                #expect(plan.position(t).step == index + 1)
                #expect(plan.position(t).pace == pace)
                #expect(plan.position(t + 119.99).pace == pace)
                #expect(plan.position(t + 119.99).remaining < 0.011)
            }
        }
        #expect(quick.position(360).breaths == 33)
        #expect(full.position(720).breaths == 69)
    }

    @Test func freshnessAndCalmBoundaries() {
        let sample = SignalPoint(anchor, 80)
        #expect(Plan.fresh(nil, now: anchor) == nil)
        #expect(Plan.fresh(sample, now: anchor.addingTimeInterval(20)) == 80)
        #expect(Plan.fresh(sample, now: anchor.addingTimeInterval(20.01)) == nil)
        #expect(Plan.fresh(sample, now: anchor.addingTimeInterval(9), calm: true) == nil)
        #expect(Plan.fresh(sample, now: anchor.addingTimeInterval(-3)) == nil)
        #expect(Plan.fresh(SignalPoint(anchor, .nan), now: anchor) == nil)
        #expect(Plan.target(pulse: 80, elapsed: 0) == 77)
        #expect(Plan.target(pulse: 80, elapsed: 120) == 72)
        for pulse in [nil, 60, 121] as [Int?] { #expect(Plan.target(pulse: pulse, elapsed: 0) == nil) }
        #expect(Plan.target(pulse: 85, elapsed: 180) == nil)
    }
}

struct AnalysisTests {
    @Test func gapsAndPausesAreNeverMeasuredAsFullCycles() {
        let complete = (30..<120).map { BreathingAnalysis.Beat(at: Double($0), ms: $0 % 2 == 0 ? 900 : 955) }
        let gapped = complete.filter { $0.at.truncatingRemainder(dividingBy: 10) < 3 ||
                                        $0.at.truncatingRemainder(dividingBy: 10) > 6 }
        #expect(BreathingAnalysis.score(6, values: complete).cycles == 9)
        #expect(BreathingAnalysis.score(6, values: gapped).cycles == 0)
        let paused = complete.map { $0.at.truncatingRemainder(dividingBy: 10) == 5
            ? BreathingAnalysis.Beat(at: $0.at, ms: 0) : $0 }
        #expect(BreathingAnalysis.score(6, values: paused).cycles == 0)
    }

    @Test func boundedTrendRetainsFullExtremaAndReadsOldSessions() throws {
        var run = BreathRun(plan: quick, start: anchor)
        run.observe(SignalPoint(anchor.addingTimeInterval(-1), 180))
        for i in 0..<1800 {
            let at = anchor.addingTimeInterval(Double(i))
            run.observe(SignalPoint(at, i == 1 ? 98 : 64))
            run.observe(SignalPoint(at, 100))
        }
        let beats: [BreathingAnalysis.Beat] = [.init(at: 1, ms: 990), .init(at: 2, ms: 0)]
        var record = BreathingAnalysis.record(run, beats: beats, elapsed: 1800, at: anchor)
        #expect(record.heart.count <= 600)
        #expect(record.evidence?.heartCount == 1800 && record.evidence?.heartHigh == 98)
        #expect(record.evidence?.heartLow == 64 && record.evidence?.intervals == 1)
        record.evidence = nil
        let oldData = try JSONEncoder().encode(record)
        #expect(try JSONDecoder().decode(BreathRecord.self, from: oldData) == record)
    }

    @Test func findsTheMeasuredPeakOnlyOnCompleteData() {
        for plan in [quick, full] {
            let run = BreathRun(plan: plan, start: anchor)
            let beats = synthetic(plan)
            let result = BreathingAnalysis.record(run, beats: beats, elapsed: plan.limit!, at: anchor)
            #expect(result.curve.count == plan.paces.count)
            #expect(result.curve.allSatisfy { $0.count == 90 && $0.cycles >= 3 })
            #expect(result.calibration?.pace == 5.5)
            let short = BreathingAnalysis.record(run, beats: beats, elapsed: plan.limit! - 1, at: anchor)
            #expect(short.calibration == nil)
            let flat = BreathingAnalysis.record(run, beats: beats.map { .init(at: $0.at, ms: 1000) }, elapsed: plan.limit!, at: anchor)
            #expect(flat.calibration == nil)
        }
    }

    @Test func invalidAndSparseIntervalsCannotSelectAPace() {
        let run = BreathRun(plan: quick, start: anchor)
        let beats = synthetic(quick).filter { $0.at.truncatingRemainder(dividingBy: 120) < 40 }
        let sparse = BreathingAnalysis.record(run, beats: beats, elapsed: 360, at: anchor)
        #expect(sparse.calibration == nil && sparse.curve.allSatisfy { $0.amplitude == nil })
        let broken = BreathingAnalysis.score(5.5, values: beats.map { .init(at: $0.at, ms: .nan) })
        #expect(broken.count == 0 && broken.rmssd == nil)
        let few = synthetic(quick).filter { $0.at < 240 }
        #expect(BreathingAnalysis.record(run, beats: few, elapsed: 360, at: anchor).calibration == nil)
    }

    @Test func tiesPreferVariationThenSlowerRate() {
        func result(_ rate: Double, _ variation: Double) -> PaceResult {
            .init(pace: rate, amplitude: 20, rmssd: variation, count: 80, cycles: 5)
        }
        #expect(BreathingAnalysis.winner([result(4.5,20), result(5.5,21), result(6.5,21)]) == 5.5)
        #expect(BreathingAnalysis.winner([result(4.5,20), result(5.5,21)]) == nil)
    }
}

struct PersistenceTests {
    @Test func lockAndHistorySurviveRelaunchAndRespectSource() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "Breathe-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HealthStore(url: dir.appending(path: "mock.sqlite"))
        let whoop = Source(id: "mock", model: "WHOOP 5")
        let source = try await SourceSession.activate(whoop, in: store)
        let beats = synthetic(quick).map {
            SensorSample(.rr, at: anchor.addingTimeInterval($0.at), value: $0.ms, transport: "historical")
        }
        try await store.ingest(SensorBatch(id: "session-test", samples: beats), for: source.token)
        let ledger = BreathLedger(session: source)
        var run = BreathRun(plan: quick, start: anchor)
        run.windows = [.init(start: anchor, duration: 360)]
        let end = anchor.addingTimeInterval(360)
        let first = try await ledger.finish(run, seconds: 360, now: end)
        #expect(first.calibration?.pace == 5.5)
        #expect(try await ledger.rolling(since: anchor, now: end) != nil)
        #expect(try await ledger.rolling(since: anchor, now: end.addingTimeInterval(10)) == nil)
        let other = BreathRun(plan: quick, start: end)
        let silent = try await ledger.finish(other, seconds: 30, now: end.addingTimeInterval(30))
        #expect(silent.calibration == nil && silent.rmssd == nil)
        #expect(try await ledger.read() == [silent, first])
        #expect(try await ledger.pace() == first.calibration)
        let next = try await SourceSession.activate(.init(id: "second", model: "WHOOP 4"), in: store)
        #expect(try await BreathLedger(session: next).read().isEmpty)
        #expect(try await BreathLedger(session: next).pace() == nil)
        await #expect(throws: StorageError.staleSource) {
            try await ledger.finish(other, seconds: 30, now: end)
        }
        await store.close()
        let reopened = try HealthStore(url: dir.appending(path: "mock.sqlite"))
        let restored = try await SourceSession.activate(whoop, in: reopened)
        #expect(try await BreathLedger(session: restored).pace() == first.calibration)
        await reopened.close()
    }
}

@Test func pausedTimeNeverAdvancesAStage() {
    let start = ContinuousClock.now
    var time = ActiveTime(origin: start)
    #expect(time.seconds(start + .milliseconds(5500)) == 5.5)
    time.base = time.seconds(start + .seconds(10))
    time.paused = true
    #expect(time.seconds(start + .seconds(400)) == 10)
    time.origin = start + .seconds(400)
    time.paused = false
    #expect(time.seconds(start + .seconds(404)) == 14)
}

@Test func longDecimalPeriodsStayAligned() {
    for pace in [4.5,5.0,5.5,6.0,6.5,7.0] {
        let rhythm = Rhythm.personal(pace)
        for n in 0..<200 {
            let t = Double(n) * 60 / pace
            let value = rhythm.position(at: t)
            #expect(value.breaths == n)
            #expect(value.phase.action == .inhale)
        }
    }
}
