import Foundation
import Testing

@testable import NOOPTraining

struct StravaRunTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000.25)
    private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    private func run() -> TrainingRecord {
        var run = TrainingRecord(
            id: UUID(), title: "Private title", sport: "Running", start: start, end: at(180),
            seconds: 150, note: "Private notes")
        run.recordedByNOOP = true
        run.workingPeriods = [DateInterval(start: start, end: at(30)), DateInterval(start: at(60), end: at(180))]
        func location(_ seconds: Double, _ lon: Double, _ segment: Int, _ vertical: Double = 4) -> TrainingPoint {
            TrainingPoint(date: at(seconds), latitude: 0, longitude: lon, altitude: -20.2,
                          segment: segment, accuracy: 5, verticalAccuracy: vertical)
        }
        run.route = [
            location(1, 0, 0), location(10, 0.0002, 0), location(42, 10, 0),
            location(61, 1, 1), location(70, 1.0002, 1, -1),
            location(160, 2, 2), location(180, 2.0002, 2)
        ]
        run.meters = 3 * TrainingTrack.distance(run.route[0], run.route[1])
        run.heartRate = [(-1, 110), (1, 147), (5, 152), (15, 0), (42, 133), (60, 300), (161, 155), (181, 161)]
            .map { TrainingPulse(date: at(Double($0.0)), bpm: $0.1, segment: 0) }
        return run
    }

    @Test func outdoorTimerFollowsPausesAndNeverFillsDropouts() throws {
        let file = try StravaRun.data(for: run(), includeRoute: true, includeHeartRate: true)
        let fit = try ParsedFIT(file)
        let first = 1_700_000_000 - 631_065_600
        #expect(fit[21].compactMap { $0[253] } == [first, first + 30, first + 60, first + 180])
        #expect(fit[21].compactMap { $0[1] } == [0, 4, 0, 4])
        #expect(fit[20].compactMap { $0[253] }.map { $0 - first } == [0, 1, 5, 10, 61, 70, 160, 161, 180])
        #expect(fit[20].compactMap { $0[3] } == [255, 147, 152, 255, 255, 255, 255, 155, 255])
        #expect(fit[20][2][0] == Int(Int32.max))
        #expect(fit[20][1][2] == 2399)
        #expect(fit[20][5][2] == 65535)
        #expect(fit[20][3][5] == 2224)
        #expect(fit[20][4][5] == 2224)
        #expect(fit[20][5][5] == 4448)
        #expect(fit[20][6][5] == 4448)
        #expect(fit[18].first?[5] == 1)
        #expect(fit[18].first?[6] == 0)
        for message in [18, 19] {
            let row = try #require(fit[message].first)
            #expect(row[2] == first && row[253] == first + 180)
            #expect(row[7] == 180_000 && row[8] == 150_000)
            #expect(row[9] == 6672)
        }
        #expect(fit[34].first?[0] == 150_000)
    }

    @Test func unsharedStreamsAndPrivateMetadataCannotAffectEncodedBytes() throws {
        var record = run()
        let minimal = try StravaRun.data(for: record)
        let route = try StravaRun.data(for: record, includeRoute: true)
        let pulse = try StravaRun.data(for: record, includeHeartRate: true)
        let stripped = try ParsedFIT(minimal)
        #expect(stripped[20].count == 2)
        #expect(stripped[20].allSatisfy { Set($0.keys) == [253, 5] })
        #expect(try ParsedFIT(route)[20].allSatisfy { $0[3] == nil })
        #expect(try ParsedFIT(pulse)[20].allSatisfy { $0[0] == nil && $0[1] == nil && $0[2] == nil })
        record.title = "Different"
        record.note = ""
        record.maxBPM = 180
        record.energyKcal = 400
        record.heartRate = []
        #expect(try StravaRun.data(for: record, includeRoute: true) == route)
        record.route = []
        #expect(try StravaRun.data(for: record) == minimal)
    }

    @Test func treadmillEntryUsesSelectedUnitAndDecimalSeparator() throws {
        let english = Locale(identifier: "en_US")
        let french = Locale(identifier: "fr_FR")
        #expect(TreadmillDistance(" 2.5 ", metric: false, locale: english)?.meters == 4023.36)
        #expect(TreadmillDistance("3,25", metric: true, locale: french)?.meters == 3250)
        #expect(TreadmillDistance("١٫٥", metric: true, locale: Locale(identifier: "ar_EG"))?.meters == 1500)
        #expect(TreadmillDistance("1.000", metric: true, locale: Locale(identifier: "de_DE")) == nil)
        for text in ["", "   ", "0", "-3", "1.2.3", "1.", "1,200", "5 mi", "2e3", "NaN", "inf", "1001", ".0001"] {
            #expect(TreadmillDistance(text, metric: true, locale: english) == nil)
        }
    }

    @Test func olderTreadmillDraftCannotRestartGPSOrTurnAManualRunIntoARecording() throws {
        var old = TrainingSession(sport: Sports.treadmillRun, now: start, maximum: 190)
        old.gps = true
        old.recoverAfterInterruption(now: at(100))
        #expect(!old.gps && !old.acceptsTreadmillDistance)
        old.apply(.pause, at: at(600))
        #expect(old.acceptsTreadmillDistance)
        old.isManual = true
        old.track.meters = 1000
        #expect(!old.acceptsTreadmillDistance)
        let manual = try old.record(route: [])
        #expect(!StravaRun.isEligible(manual))
        old.isManual = false
        old.legacyReviewID = UUID()
        #expect(!old.acceptsTreadmillDistance)
        let recovered = try old.record(route: [])
        #expect(!StravaRun.isEligible(recovered))
    }

    @MainActor @Test func treadmillReadingSurvivesFailedSaveWithoutSharingSensors() async throws {
        let disk = Fixture()
        let model = TrainingModel()
        disk.connect(model)
        await model.restore()
        await model.start(TrainingLaunch(sport: Sports.treadmillRun, gps: true), at: start)
        let id = try #require(model.session?.id)
        #expect(model.session?.gps == false)
        model.ingest(point: TrainingPoint(date: at(20), latitude: 0, longitude: 0, accuracy: 5), now: at(20))
        model.apply(.pause, id: id, at: at(900))
        model.review()
        let distance = try #require(TreadmillDistance("2.5", metric: false, locale: Locale(identifier: "en_US")))
        let token = try #require(model.session?.controlToken(at: .now))
        await disk.completeFailure(true)
        await model.finish(title: "", note: "", effort: nil, treadmill: distance, reviewToken: token)
        #expect(model.session?.ending == true)
        model.reset()
        let reopened = TrainingModel()
        disk.connect(reopened)
        await reopened.restore()
        #expect(reopened.session?.track.meters == distance.meters)
        await disk.completeFailure(false)
        await reopened.finish(title: "", note: "", effort: nil)
        let receipt = try #require(await disk.delivered[id])
        #expect(receipt.meters == distance.meters)
        #expect(receipt.route.isEmpty && receipt.heartRate.isEmpty)
        let fit = try ParsedFIT(StravaRun.data(for: receipt, includeRoute: true))
        #expect(fit[20].allSatisfy { Set($0.keys) == [253, 5] })
        #expect(fit[18].first?[9] == 402_336)
        #expect(await disk.delivered.count == 1)
        #expect(await disk.scoreCount == 1)
        await reopened.openDetail(id)
        guard case .detail(let stored) = reopened.screen else { Issue.record("Missing saved run"); return }
        #expect(stored == receipt)
    }

    @MainActor @Test func resumedTreadmillReviewCannotSaveStaleDistanceAndBlankIsOptional() async throws {
        let disk = Fixture()
        let model = TrainingModel()
        disk.connect(model)
        await model.restore()
        let date = Date.now.addingTimeInterval(-200)
        await model.start(TrainingLaunch(sport: Sports.treadmillRun), at: date)
        let id = try #require(model.session?.id)
        model.apply(.pause, id: id, at: date.addingTimeInterval(90))
        model.review()
        let token = try #require(model.session?.controlToken(at: .now))
        try await model.perform(.resume, sessionID: id, expected: token)
        let resumed = try #require(model.session?.controlToken(at: .now))
        try await model.perform(.pause, sessionID: id, expected: resumed)
        model.review()
        let reading = try #require(TreadmillDistance("3", metric: true, locale: .current))
        await model.finish(title: "", note: "", effort: nil, treadmill: reading, reviewToken: token)
        #expect(model.session?.ending == false)
        #expect(await disk.completions == 0)
        await model.finish(title: "", note: "", effort: nil)
        let saved = try #require(await disk.delivered[id])
        #expect(saved.meters == 0)
        #expect(throws: StravaRun.Failure.missingSamples) { try StravaRun.data(for: saved) }
    }

    @Test func treadmillPreservesDistanceWithoutInventingASpeedOrPosition() throws {
        var record = run()
        record.sport = "Treadmill run"
        record.meters = 412.75
        let data = try StravaRun.data(for: record, includeRoute: true)
        #expect(try StravaRun.data(for: record) == data)
        let fit = try ParsedFIT(data)
        #expect(fit[20].compactMap { $0[5] } == [0, 41_275])
        #expect(fit[18].first?[6] == 1 && fit[19].first?[39] == 1)
        record.meters = 0
        #expect(throws: StravaRun.Failure.missingSamples) { try StravaRun.data(for: record, includeRoute: true) }
        let hr = try ParsedFIT(StravaRun.data(for: record, includeHeartRate: true))
        #expect(hr[20].compactMap { $0[3] } == [147, 152, 155])
        #expect(hr[20].allSatisfy { Set($0.keys) == [253, 3] })
        #expect(hr[18].first?[9] == Int(UInt32.max))
    }

    @Test func recordedRunPreservesFractionalTimingAndLongGPSOutage() throws {
        var session = TrainingSession(sport: "Running", now: start, maximum: 190, gps: true)
        for (second, longitude) in [(1.0, -1.0), (11, -0.9998), (151, 5), (161, 5.0002)] {
            let fix = TrainingPoint(date: at(second), latitude: 0, longitude: longitude, accuracy: 4)
            #expect(session.track.accept(fix, sport: "Running") == true)
        }
        #expect(session.heart.add(bpm: 134, at: at(11.3), maxHR: 190) == true)
        #expect(session.apply(.pause, at: at(170.125)) == true)
        #expect(session.apply(.resume, at: at(190.625)) == true)
        #expect(session.apply(.pause, at: at(201.75)) == true)
        let record = try session.record(route: session.track.tail)
        let fit = try ParsedFIT(StravaRun.data(for: record, includeRoute: true, includeHeartRate: true))
        #expect(fit[21].count == 4)
        #expect(fit[20].count == 6)
        #expect(fit[20][1][1] == 4_283_036_831)
        #expect(fit[20][2][3] == 134)
        #expect(fit[20][2][5] == fit[20][3][5])
        #expect(fit[18].first?[7] == 201_750)
        #expect(fit[18].first?[8] == 181_250)
        #expect(fit[18].first?[9] == 4448)
    }

    @Test func recordingProvenanceSurvivesCheckpointsWithoutPromotingManualOrLegacyReceipts() throws {
        let encoder = PropertyListEncoder()
        let decoder = PropertyListDecoder()
        var session = TrainingSession(sport: "Treadmill run", now: start, maximum: 190)
        session.track.meters = 200
        #expect(session.apply(.pause, at: at(60)) == true)
        let direct = try session.record(route: [])
        #expect(StravaRun.isEligible(direct))
        let restored = try decoder.decode(TrainingSession.self, from: encoder.encode(session))
        let completed = try restored.record(route: [])
        let receipt = try decoder.decode(TrainingRecord.self, from: encoder.encode(completed))
        #expect(receipt == direct)
        #expect(StravaRun.isEligible(receipt))

        var old = receipt
        old.recordedByNOOP = nil
        let bytes = try encoder.encode(old)
        let fields = try #require(PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any])
        #expect(fields["recordedByNOOP"] == nil)
        let previous = try decoder.decode(TrainingRecord.self, from: bytes)
        let imported = TrainingRecord(id: UUID(), title: "Run", sport: "Running", start: start, end: at(60), meters: 200)
        session.isManual = true
        let manualDraft = try decoder.decode(TrainingSession.self, from: encoder.encode(session))
        let manual = try manualDraft.record(route: [])
        session.isManual = false
        session.legacyReviewID = UUID()
        let legacy = try session.record(route: [])
        for record in [previous, imported, manual, legacy] {
            #expect(record.recordedByNOOP == nil)
            #expect(!StravaRun.isEligible(record))
            #expect(throws: StravaRun.Failure.invalidRun) { try StravaRun.data(for: record) }
        }
    }

    @Test func rejectsUnsupportedOrInconsistentRecords() {
        for change: (inout TrainingRecord) -> Void in [
            { $0.sport = "Walking" }, { $0.isLift = true }, { $0.reviewedLegacyWorkout = true },
            { $0.seconds = .nan }, { $0.meters = .infinity }, { $0.start = .distantPast },
            { $0.end = $0.start }, { $0.workingPeriods = [] }, { $0.workingPeriods.reverse() }
        ] {
            var record = run()
            change(&record)
            #expect(throws: (any Error).self) { try StravaRun.data(for: record) }
        }
    }
}

/// A standalone FIT reader for the standard little-endian subset. Derive field
/// offsets from the file itself and verify CRCs independently of the encoder.
private struct ParsedFIT {
    private enum Invalid: Error { case malformed }
    typealias Row = [Int: Int]
    private var messages: [Int: [Row]] = [:]
    subscript(_ number: Int) -> [Row] { messages[number] ?? [] }

    init(_ data: Data) throws {
        func crc(_ bytes: Data) -> UInt16 {
            var value: UInt16 = 0
            for byte in bytes {
                value ^= UInt16(byte)
                for _ in 0..<8 {
                    value = (value >> 1) ^ (value & 1 == 0 ? 0 : 0xa001)
                }
            }
            return value
        }
        var cursor = 0
        func read(_ width: Int = 1) throws -> Int {
            guard width > 0, width <= 4, cursor + width <= data.count else { throw Invalid.malformed }
            defer { cursor += width }
            return (0..<width).reduce(0) { $0 | Int(data[cursor + $1]) << (8 * $1) }
        }
        guard data.count > 16, data[0] == 14, data[8..<12].elementsEqual(".FIT".utf8),
            crc(data.prefix(14)) == 0, crc(data) == 0 else { throw Invalid.malformed }
        cursor = 4
        guard try read(4) == data.count - 16 else { throw Invalid.malformed }
        cursor = 14
        var definitions: [Int: (Int, [(Int, Int)])] = [:]
        var previous = 0
        while cursor < data.count - 2 {
            let tag = try read()
            if tag & 64 != 0 {
                guard try read(2) == 0 else { throw Invalid.malformed }
                let number = try read(2)
                let count = try read()
                var fields: [(Int, Int)] = []
                for _ in 0..<count {
                    let id = try read(), width = try read(), type = try read()
                    guard [0: 1, 2: 1, 0x84: 2, 0x85: 4, 0x86: 4][type] == width else { throw Invalid.malformed }
                    fields.append((id, width))
                }
                definitions[tag & 15] = (number, fields)
            } else {
                guard let (number, fields) = definitions[tag] else { throw Invalid.malformed }
                var row: Row = [:]
                for (id, width) in fields { row[id] = try read(width) }
                if let time = row[253] {
                    guard time >= previous else { throw Invalid.malformed }
                    previous = time
                }
                messages[number, default: []].append(row)
            }
        }
        guard cursor == data.count - 2, self[0].first?[0] == 4, self[34].count == 1 else { throw Invalid.malformed }
    }
}
