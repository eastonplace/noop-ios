import Darwin
import Foundation
import Testing
import NOOPLogic
@_spi(Scoring) import NOOPStorage
import NOOPMetrics
import NOOPTraining
@testable import NOOPPipeline

private struct SignalFixture {
    let root: URL
    let session: SourceSession
    let options: DailyOptions
    let day: Date
    let start: Date
    let end: Date
    var store: HealthStore { session.store }

    init(five: Bool, zone: TimeZone = .gmt, date: String = "2026-02-18") async throws {
        root = FileManager.default.temporaryDirectory.appending(path: "Signal-\(UUID())")
        let db = try HealthStore.openSelected(under: root)
        session = try await SourceSession.activate(.init(id: "track",model: five ? "WHOOP 5" : "WHOOP 4"), in: db)
        let clock = DayClock(zone)
        let profile = AthleteProfile(age: 32, maximumHR: 191, restingHR: 52, weightKg: 76, heightCm: 188, sex: .male)
        options = DailyOptions(profile: profile, clock: clock, modelStart: date)
        day = try #require(clock.start(date))
        start = day.addingTimeInterval(-64800)
        end = clock.shifted(day, by: 1)
    }

    func destroy() { try? FileManager.default.removeItem(at: root) }

    @discardableResult func add(_ samples: [SensorSample]) async throws -> CommitReceipt {
        try await store.ingest(.init(id: UUID().uuidString, samples: samples), for: session.token)
    }

    /// Compatibility oracle for the first 3.0 implementation. No projected or aggregated reads.
    func raw(now: Date, wake: Bool = false) async throws -> ([MetricSample], Int?) {
        var stream = InputStream(day: day)
        let first = wake ? now.addingTimeInterval(-16 * 3600) : start
        let kinds: [SampleKind] = wake ? [.heartRate, .worn, .gravity, .motion] :
            [.heartRate, .worn, .stepCounter, .activityClass, .gravity, .motion, .skinTemperature, .respiration, .spo2]
        for kind in kinds {
            let from = kind == .stepCounter || kind == .activityClass ? day : first
            let values = try await store.samples(kind, from: from, to: now, source: session.id, limit: 500_000)
            stream.append(values)
        }
        let beats = wake ? [] : try await store.scoringRR(from: first, to: now, source: session.id,
                                                          isWhoop5: session.isFive, limit: 500_000)
        let samples = try stream.finish(beats: beats)
        return (samples, StepCounter.steps(stream.steps))
    }

    func actual(now: Date) async throws -> DayInput {
        let page = try await session.page(day, clock: options.clock)
        let input = try await session.makeInput(date: day, now: now, options: options, page: page)
        return try #require(input)
    }

    func seed(_ hours: Range<Int>, seconds: Range<Int> = 0..<3600) async throws {
        for hour in hours {
            var rows: [SensorSample] = []
            for sec in seconds {
                let instant = start.addingTimeInterval(Double(3600 * hour + sec))
                let pulse = (16...24).contains(hour) ? 55 : 88
                let gravity = Double(sec % 250) / 500
                let beat = Double(60000 / pulse + (sec % 5) * 12)
                let counter = Double((3600 * hour + sec) % 65_536)
                rows.append(.init(.heartRate, at: instant, value: Double(pulse + sec % 5), transport: "historical"))
                rows.append(.init(.gravity, at: instant, value: gravity, secondary: 0.4, tertiary: 0.02, transport: "historical"))
                rows.append(.init(.worn, at: instant, value: sec % 1937 == 1 ? 0 : 1, transport: "historical"))
                rows.append(.init(.rr, at: instant, value: beat, transport: "historical"))
                if sec.isMultiple(of: 5) {
                    rows.append(.init(.rr, at: instant, value: beat + 1, ordinal: 1, transport: "historical"))
                    rows.append(.init(.stepCounter, at: instant, value: counter, transport: "historical"))
                    rows.append(.init(.activityClass, at: instant, value: 1, transport: "historical"))
                }
                if sec.isMultiple(of: 60) {
                    rows.append(.init(.spo2, at: instant, value: 97, transport: "historical"))
                    rows.append(.init(.skinTemperature, at: instant, value: 32, transport: "historical"))
                    rows.append(.init(.respiration, at: instant, value: 12, transport: "historical"))
                }
            }
            try await add(rows)
        }
    }
}

@Test func preservesEverySampleWithLateBeatsAndABASourceChange() async throws {
    for five in [false,true] {
        let box = try await SignalFixture(five: five)
        defer { box.destroy() }
        let day = box.day
        let now = day.addingTimeInterval(8000.25)
        try await box.seed(18..<21, seconds: 0..<180)
        try await box.add([
            .init(.gravity, at: day.addingTimeInterval(3599), value: 0, secondary: 0, tertiary: 0, transport: "realtime"),
            .init(.stepCounter, at: day.addingTimeInterval(3900), value: 99, transport: "standard"),
            .init(.stepCounter, at: day.addingTimeInterval(3900), value: 1, transport: "realtime"),
            .init(.heartRate, at: day.addingTimeInterval(100.25), value: 120, transport: "realtime"),
            .init(.heartRate, at: now, value: 121, transport: "standard"),
            .init(.heartRate, at: now.addingTimeInterval(-0.2), value: 70, transport: "historical"),
            .init(.rr, at: now.addingTimeInterval(-1), value: 820, transport: "standard"),
            .init(.motion, at: day.addingTimeInterval(7201), value: 0.02, transport: "standard")
        ])
        for phase in 0...2 {
            let expected = try await box.raw(now: now)
            let actual = try await box.actual(now: now)
            #expect(actual.samples == expected.0)
            #expect(actual.steps == expected.1)
            if phase == 0 {
                let time = day.addingTimeInterval(150)
                try await box.add([.init(.heartRate, at: time, value: 123, transport: "historical"),
                                   .init(.rr, at: time, value: 601, ordinal: 2, transport: "historical")])
            } else if phase == 1 {
                try await box.add([.init(.worn, at: day.addingTimeInterval(150), value: 0, transport: "historical")])
            }
        }
        let other = try await SourceSession.activate(.init(id: "other", model: "WHOOP"), in: box.store)
        try await box.store.ingest(.init(id: "other", samples: [
            .init(.heartRate, at: day, value: 134, transport: "realtime")
        ]), for: other.token)
        let page = try await other.page(day, clock: box.options.clock)
        let only = try await other.makeInput(date: day, now: now, options: box.options, page: page)
        #expect(only?.samples == [.init(at: day, heartRate: 134)])
        _ = try await SourceSession.activate(box.session.source, in: box.store)
        await #expect(throws: StorageError.staleSource) { try await box.actual(now: now) }
        await box.store.close()
    }
}

private func timed<T: Sendable>(_ action: () async throws -> T) async rethrows -> (value: T, cpu: Double, wall: Double) {
    let start = clock()
    let begin = Date()
    let value = try await action()
    return (value, Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC), Date().timeIntervalSince(begin) * 1000)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["NOOP_SIGNAL_BENCHMARK"] == "1"))
func benchmarkSignalPreparation() async throws {
    let box = try await SignalFixture(five: false)
    defer { box.destroy() }
    let ingest = try await timed { try await box.seed(0..<42) }
    print("42h ingestion ms CPU \(ingest.cpu) wall \(ingest.wall)")
    let receipts = try await timed { try await box.store.pendingReceipts(source: box.session.id) }
    print("Fetch \(receipts.value.count) receipts ms CPU \(receipts.cpu) wall \(receipts.wall)")
    let original = try await timed { try await box.raw(now: box.end) }
    let cold = try await timed { try await box.actual(now: box.end) }
    let count = original.value.0.count
    guard original.value.0 == cold.value.samples, original.value.1 == cold.value.steps else {
        throw StorageError.invalid("sample mismatch")
    }
    let evaluate = await timed { MetricsEngine.evaluate(cold.value) }
    print("\(count) samples, first reference CPU \(original.cpu), projected \(cold.cpu), metric evaluation \(evaluate.cpu)")
    var timings: [String: [Double]] = [:]
    func capture<T>(_ key: String, _ result: (value: T, cpu: Double, wall: Double)) {
        timings[key + ".cpu", default: []].append(result.cpu)
        timings[key + ".wall", default: []].append(result.wall)
    }
    for run in 0..<7 {
        let now = box.end.addingTimeInterval(Double(-run * 20))
        let reference = try await timed { try await box.raw(now: now) }
        let projected = try await timed { try await box.actual(now: now) }
        guard reference.value.0 == projected.value.samples, reference.value.1 == projected.value.steps else {
            throw StorageError.invalid("sample mismatch")
        }
        capture("raw", reference)
        capture("projected", projected)
        capture("evaluate", await timed { MetricsEngine.evaluate(projected.value) })
        let previousWake = try await timed { try await box.raw(now: now, wake: true) }
        capture("wakeRaw", previousWake)
        let wake = try await timed { try await box.session.wakeEvidence(now: now, options: box.options) }
        capture("wake", wake)
        let overview = try await timed {
            try await box.session.overview(for: box.day, clock: box.options.clock, asOf: now, tiles: Personalization.defaultTiles)
        }
        capture("overview", overview)
    }
    for key in timings.keys.sorted() {
        let values = timings[key, default: []].sorted()
        print("\(key) median \(values[values.count/2]) ms")
    }
    await box.store.close()
}

@Test func transportSelectionClipsExactlyAcrossUTCHoursAndDST() async throws {
    for five in [true,false] {
        let zone = try #require(TimeZone(identifier: "Asia/Kathmandu"))
        let box = try await SignalFixture(five: five, zone: zone)
        defer { box.destroy() }
        let sample = box.day.addingTimeInterval(10)
        let now = box.day.addingTimeInterval(8_721.1)
        try await box.add([
            .init(.heartRate, at: sample, value: 99, transport: "historical"),
            .init(.rr, at: sample, value: 803, transport: "standard"),
            .init(.rr, at: sample.addingTimeInterval(3600), value: 703, transport: "standard"),
            .init(.rr, at: now.addingTimeInterval(-1), value: 704, transport: "standard"),
            .init(.rr, at: now, value: 850, transport: "historical"),
            .init(.rr, at: box.start.addingTimeInterval(-1), value: 910, transport: "historical"),
            .init(.rr, at: box.start, value: 680, transport: "standard")
        ])
        let raw = try await box.raw(now: now)
        let early = try await box.actual(now: now)
        #expect(early.samples == raw.0)
        #expect(early.samples.compactMap(\.rrMilliseconds) == (five ? [680,803,703,704] : [803,703]))
        try await box.add([.init(.rr, at: sample, value: 801, transport: "historical"),
                           .init(.rr, at: sample, value: 801, transport: five ? "whoop5_historical" : "whoop4_historical"),
                           .init(.rr, at: sample, value: 810, ordinal: 1, transport: "historical"),
                           .init(.rr, at: sample, value: 811, ordinal: 1, transport: "historical")])
        let changed = try await box.actual(now: now)
        let expected = try await box.raw(now: now)
        #expect(changed.samples == expected.0)
        #expect(changed.samples.compactMap(\.rrMilliseconds) == (five ? [801,810,811] : [801,810,811,703]))
        await box.store.close()
    }
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    for date in ["2026-03-08", "2026-11-01"] {
        let box = try await SignalFixture(five: false, zone: zone, date: date)
        defer { box.destroy() }
        try await box.add([.init(.heartRate, at: box.end.addingTimeInterval(-1), value: 133, transport: "historical"),
                           .init(.heartRate, at: box.end, value: 175, transport: "historical")])
        let input = try await box.actual(now: box.end)
        #expect(input.samples.compactMap(\.heartRate) == [133])
        await box.store.close()
    }
}

@Test func wakeProjectionUsesCachedDailyDataAndHonorsCorrectedNights() async throws {
    let box = try await SignalFixture(five: false)
    defer { box.destroy() }
    let now = box.day.addingTimeInterval(2 * 3600)
    try await box.seed(17..<20, seconds: 0..<200)
    let reference = try await box.raw(now: now, wake: true)
    for daily in [false,true,false] {
        let blocks = try await box.store.signalBlocks(from: now.addingTimeInterval(-16 * 3600), to: now,
                                                       for: box.session.token, isFive: false, daily: daily)
        let actual = try ScoringSignals(blocks, day: box.day, five: false, daily: false)
        #expect(actual.samples == reference.0)
    }
    try await box.store.save(StoredSleep(start: box.day, end: now, userEdited: true), for: box.session.token)
    #expect(try await box.session.wakeEvidence(now: now, options: box.options) == nil)
    await box.store.close()
}
