import Darwin
import Foundation
import Testing
import NOOPPipeline
import NOOPStorage
import NOOPLogic
import NOOPTraining
@testable import NOOPImport

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private struct Fixture {
    let root: URL
    let store: HealthStore
    let session: SourceSession

    init() async throws {
        root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        store = try HealthStore.openSelected(under: root)
        session = try await .activate(Source(id: "A", model: "WHOOP 4.0"), in: store)
    }
    func file(_ content: Data, _ ext: String) throws -> URL {
        let url = root.appending(path: "example." + ext)
        try content.write(to: url)
        return url
    }
    func remove() { try? FileManager.default.removeItem(at: root) }
}

@Test func zipPreviewScopeAndStaleOwner() async throws {
    let fixture = try await Fixture()
    defer { fixture.remove() }
    let file = try fixture.file(try #require(Data(base64Encoded: compressed)), "zip")
    let session = fixture.session
    let plan = try await DataImport.preview(file, for: session, asOf: now)
    #expect(plan.available == [.scores, .journal])
    #expect(plan.dateSpan == "2026-01-02"..."2026-01-02")
    #expect(try await session.store.latestDay(source: session.id) == nil)
    let applied = try await plan.apply([.scores], in: session)
    #expect(applied.inserted == 1)
    let summary = try #require(await session.store.latestDay(source: session.id))
    #expect(summary.day == "2026-01-02")
    #expect(summary.strain == 50 && summary.sleepScore == 95 && summary.recovery == 78)
    #expect(summary.metrics["temperatureC"] == 35 && summary.efficiency == 0.9)
    #expect(try await session.journal(on: summary.day).answers.isEmpty)
    _ = try await plan.apply([.journal], in: session)
    let answer = try await session.journal(on: summary.day).answers["Coffee, late?"]
    #expect(answer?.yes == true && answer?.note == "a\nb\"c")
    #expect(try await plan.apply([.journal], in: session).replay)
    _ = try await session.store.activate(Source(id: "B", model: "WHOOP 5.0"))
    await #expect(throws: StorageError.staleSource) { try await plan.apply([.scores], in: session) }
    await fixture.store.close()
}

@Test func archiveIntegrityAndWorkbookAllowList() throws {
    var zip = try #require(Data(base64Encoded: compressed))
    let index = try #require(zip.range(of: Data([80,75,1,2]))).lowerBound
    zip[index + 16] ^= 1
    #expect(throws: ImportIssue.checksum) { try WhoopZIP.files(zip) }
    zip[index + 27] = 3
    #expect(throws: ImportIssue.bounds) { try WhoopZIP.files(zip) }
    #expect(throws: ImportIssue.self) { try WhoopZIP.files(Data([80,75])) }
    let xml = try WorkbookZIP.xmlFiles(try #require(Data(base64Encoded: workbook)))
    #expect(Set(xml.keys) == ["xl/sharedStrings.xml","xl/worksheets/sheet1.xml"])
}

@Test func rejectsMalformedAndNonfiniteCsv() throws {
    for value in ["NaN","inf","-1","120"] {
        let bytes = Data("Cycle start time,Recovery score %\n2026-01-01 17:00:00,\(value)".utf8)
        #expect(throws: ImportIssue.malformed) { try WhoopCSV.parse([bytes], now: now) }
    }
    #expect(throws: ImportIssue.malformed) { try Timestamp.parse("2025-02-29 23:00:00") }
    #expect(throws: ImportIssue.malformed) { try Timestamp.parse("2025-02-22 23:61:00") }
    #expect(throws: ImportIssue.malformed) { try Timestamp.offset("UTC-55:20") }
    let stamp = try Timestamp.parse("2025-02-22 23:00:00 -0500")
    #expect(try stamp == Timestamp.parse("2025-02-23T04:00:00.000Z"))
    #expect(throws: ImportIssue.malformed) { try CSVRow.read(Data("a,b\n\"open".utf8)) { _ in } }
}

@Test func streamingHealthXMLDeduplicatesSourcesAndPreservesUnits() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let contents = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE HealthData [<!ELEMENT HealthData ANY>]>
    <HealthData>
    <Record type="HKQuantityTypeIdentifierBodyMass" startDate="2026-01-01 08:00:00 -0500" sourceName="Scale" value="170" unit="lb"/>
    <Record type="HKQuantityTypeIdentifierStepCount" startDate="2026-01-01 08:00:00 -0500" sourceName="Phone" value="50" unit="count"/>
    <Record type="HKQuantityTypeIdentifierStepCount" startDate="2026-01-01 08:01:00 -0500" sourceName="Phone" value="40" unit="count"/>
    <Record type="HKQuantityTypeIdentifierStepCount" startDate="2026-01-01 08:00:00 -0500" sourceName="WHOOP" value="80" unit="count"/>
    <Record type="HKQuantityTypeIdentifierStepCount" startDate="2026-01-01 08:00:00 -0500" sourceName="Apple Watch" value="120" unit="count"/>
    <Workout workoutActivityType="HKWorkoutActivityTypeRunning" startDate="2026-01-01 08:00:00 -0500" endDate="2026-01-01 09:00:00 -0500" totalDistanceUnit="km" totalDistance="10">
    <WorkoutStatistics type="HKQuantityTypeIdentifierHeartRate" average="142.2" maximum="162"/>
    <WorkoutStatistics type="HKQuantityTypeIdentifierActiveEnergyBurned" sum="328.2" unit="kcal"/>
    </Workout>
    </HealthData>
    """
    let file = try box.file(Data(contents.utf8), "xml")
    let plan = try await DataImport.preview(file, for: box.session, asOf: now)
    #expect(plan.available == [.health, .workouts])
    #expect(plan.history.workouts.first?.distanceM == 10000)
    #expect(plan.history.workouts.first?.averageHR == 142)
    #expect(plan.history.workouts.first?.maxHR == 162)
    #expect(plan.history.workouts.first?.energyKcal == 328.2)
    _ = try await plan.apply(plan.available, in: box.session)
    let totals = try #require(await box.session.load(HealthTotals.self, in: "health", for: "2026-01-01"))
    #expect(totals.steps == 90 && abs((totals.weight ?? 0) - 77.1107) < 0.001)
    let bad = try box.file(Data("<!DOCTYPE a [<!ENTITY x 'test'>]><HealthData/>".utf8), "xml")
    await #expect(throws: ImportIssue.self) { try await DataImport.preview(bad, for: box.session) }
    await box.store.close()
}

@Test func csvExportAndFormulaNeutralization() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let day = "2026-01-01"
    let clock = DayClock(.gmt)
    let date = try #require(clock.start(day))
    try await box.store.save(.init(day: day, model: "3", recovery: 56, strain: 50), for: box.session.token)
    try await box.store.save(.init(day: day, note: "=1+1", answers: ["Question, one": .init(yes: true, value: 4)]), for: box.session.token)
    let output = box.root.appending(path: "output")
    try await DataExport.csv(box.session, from: date, through: date, to: output, zone: .gmt)
    let documents = try FileManager.default.contentsOfDirectory(at: output, includingPropertiesForKeys: nil)
    #expect(documents.count == 4)
    let result = try WhoopCSV.parse(documents.map { try Data(contentsOf: $0) }, now: now)
    #expect(result.history.summaries.first?.strain == 50)
    #expect(result.history.journal.first?.answers["Question, one"]?.value == 4)
    #expect(result.history.journal.first?.note == "'=1+1")
    await #expect(throws: ImportIssue.noDestination) {
        try await DataExport.csv(box.session, from: date, through: date, to: output, zone: .gmt)
    }
    await box.store.close()
}

// Tiny synthetic ZIP_DEFLATED archives, including localized nesting and ignored names.
private let compressed = "UEsDBBQAAAAIAEqDm13yG9dUnQAAAOIAAAAfAAAAbmVzdGVkL3BoeXNpb2xvZ2ljYWxfY3ljbGVzLmNzdk3KwQrCMAwG4PueIhdBIZO0Mud2nfgATvFcagZlWzu6ItSn106QQQj5v/xN1APDHJQPEMzI2CzA9rmO6Xw7y3hl7V7sI8zaeYYNnlWENnhlLD5Uz+DszAHbgXmCiX3n/KisTs2fcdcZbdjqmKg3FgKPE2wvu0ySPOYkvgPyUIuiJsK/yWREye63JqflW55Q0L5Yt6isxdKqCqzSzj5QSwMEFAAAAAgASoObXYjmbO5yAAAAfwAAABMAAABqb3VybmFsX2VudHJpZXMuY3N2HYvBCsIwEAXv+Yplz1vcRvTQi0juQkE/INZXKNQEmi22fr21MIdhYMLajaBicTKy4Q0Je/jrNydIO6PYkBMZFpNrKh9MeNGKckhZbtlQnFd/rrTeIH9s6lOjKo97qHQ3DrnvAaExGi4s2yoc3ZO5Y/cDUEsBAhQDFAAAAAgASoObXfIb11SdAAAA4gAAAB8AAAAAAAAAAAAAAIABAAAAAG5lc3RlZC9waHlzaW9sb2dpY2FsX2N5Y2xlcy5jc3ZQSwECFAMUAAAACABKg5tdiOZs7nIAAAB/AAAAEwAAAAAAAAAAAAAAgAHaAAAAam91cm5hbF9lbnRyaWVzLmNzdlBLBQYAAAAAAgACAI4AAAB9AQAAAAA="
private let workbook = "UEsDBBQAAAAIAEqDm11SFgeFCAAAAAYAAAAUAAAAeGwvc2hhcmVkU3RyaW5ncy54bWyzKS4u0bcDAFBLAwQUAAAACABKg5tdHq9fKg4AAAAMAAAAGAAAAHhsL3dvcmtzaGVldHMvc2hlZXQxLnhtbLMpzy/KLs5ITS3RtwMAUEsDBBQAAAAIAEqDm10O7MmKDAAAAAoAAAAKAAAALi4vYmFkLnhtbLPJTM/LL0pN0bcDAFBLAQIUAxQAAAAIAEqDm11SFgeFCAAAAAYAAAAUAAAAAAAAAAAAAACAAQAAAAB4bC9zaGFyZWRTdHJpbmdzLnhtbFBLAQIUAxQAAAAIAEqDm10er18qDgAAAAwAAAAYAAAAAAAAAAAAAACAAToAAAB4bC93b3Jrc2hlZXRzL3NoZWV0MS54bWxQSwECFAMUAAAACABKg5tdDuzJigwAAAAKAAAACgAAAAAAAAAAAAAAgAF+AAAALi4vYmFkLnhtbFBLBQYAAAAAAwADAMAAAACyAAAAAAA="

@Test func gpxAndFitRoundTripThroughTrainingExportWithPause() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let start = now.addingTimeInterval(-600)
    var track = TrainingRecord(id: UUID(), title: "Private", sport: "Running", start: start, end: now)
    for i in 0..<4 {
        let stamp = start.addingTimeInterval(Double(i) * 200)
        let point = TrainingPoint(date: stamp, latitude: 40 + 0.001 * Double(i), longitude: -73,
                                  altitude: 12, segment: i / 2, accuracy: 3)
        track.route.append(point)
        track.heartRate.append(TrainingPulse(date: stamp, bpm: 134 + i, segment: i / 2))
    }
    for format in TrainingRouteExport.Format.allCases {
        var wire = try TrainingRouteExport.data(for: track, format: format)
        let file = try box.file(wire, format.rawValue)
        let plan = try await DataImport.preview(file, for: box.session, asOf: now)
        let item = try #require(plan.history.workouts.first)
        let decoded = try PropertyListDecoder().decode(TrainingRecord.self, from: #require(item.payload))
        #expect(decoded.start == start && decoded.end == now)
        #expect(decoded.route.count == 4 && decoded.heartRate.map(\.bpm) == [134,135,136,137])
        #expect(decoded.route.first?.segment != decoded.route.last?.segment)
        #expect(decoded.meters > 220 && decoded.meters < 225)
        #expect(abs((decoded.route.last?.longitude ?? 0) + 73) < 0.000001)
        if format == .fit {
            #expect(decoded.seconds == 400)
            wire[17] ^= 1
            #expect(throws: ImportIssue.checksum) { try FIT.read(wire, now: now) }
        }
        let receipt = try await plan.apply([.workouts], in: box.session)
        if receipt.inserted == 1 {
            let recorded = try await box.session.loadRecorded(item.id)
            #expect(recorded == decoded)
        }
    }
    let workouts = try await box.session.pastWorkouts(before: now.addingTimeInterval(1))
    #expect(workouts.count == 1)
    #expect(try await box.store.blobIDs(namespace: "finished", source: box.session.id).isEmpty)
    #expect(try await box.store.blobIDs(namespace: "health.export", source: box.session.id).isEmpty)
    await box.store.close()
}

@Test func tcxAndMalformedRoutes() throws {
    let tcx = """
    <TrainingCenterDatabase><Activities><Activity Sport="Biking">
    <Lap><DistanceMeters>3200</DistanceMeters><Calories>110</Calories><Track>
    <Trackpoint><Time>2025-10-10T10:00:00Z</Time>
    <Position><LatitudeDegrees>18.50</LatitudeDegrees><LongitudeDegrees>-76.81</LongitudeDegrees></Position>
    <HeartRateBpm><Value>120</Value></HeartRateBpm></Trackpoint>
    <Trackpoint><Time>2025-10-10T10:20:00Z</Time>
    <Position><LatitudeDegrees>18.51</LatitudeDegrees><LongitudeDegrees>-76.79</LongitudeDegrees></Position>
    <HeartRateBpm><Value>140</Value></HeartRateBpm></Trackpoint>
    </Track></Lap></Activity></Activities></TrainingCenterDatabase>
    """
    let parsed = try TrackXML.read(Data(tcx.utf8), kind: "tcx", now: now)
    let item = try #require(parsed.history.workouts.first)
    #expect(item.duration == 1200 && item.averageHR == 130)
    #expect(item.distanceM == 3200 && item.energyKcal == 110)
    let invalid = tcx.replacingOccurrences(of: "18.50", with: "91")
    #expect(throws: ImportIssue.malformed) { try TrackXML.read(Data(invalid.utf8), kind: "tcx", now: now) }
    let entity = Data("<!DOCTYPE gpx [<!ENTITY x 'attack'>]><gpx/>".utf8)
    #expect(throws: ImportIssue.malformed) { try TrackXML.read(entity, kind: "gpx", now: now) }
}

@Test func csvUsesWakeDayAndScalesStrainOnlyOnce() throws {
    let header = "\u{feff}Cycle start time,Cycle timezone,Workout start time,Workout end time,Activity name,Activity Strain,HR Zone 1 %"
    let workout = header + "\n2026-01-01 22:00:00,UTC+0530,2026-01-02 09:00:00,2026-01-02 10:00:00,Run,21,50"
    let sleep = """
    Cycle start time,Cycle timezone,Sleep onset,Wake onset,Nap,Sleep efficiency %,Sleep performance %
    2026-01-01 22:00:00,UTC+0530,2026-01-01 22:00:00,2026-01-02 07:30:00,false,90,73
    """
    let parsed = try WhoopCSV.parse([Data(workout.utf8),Data(sleep.utf8)], now: now)
    #expect(parsed.history.workouts.first?.strain == 100)
    #expect(parsed.history.summaries.first?.day == "2026-01-02")
    #expect(parsed.history.sleep.first?.night.efficiency == 0.9)
    let start = try Timestamp.parse("2026-01-02T03:30:00Z")
    #expect(parsed.history.workouts.first?.start == start)
    let payload = try #require(parsed.history.workouts.first?.zonesJSON)
    let zones = try JSONDecoder().decode([Double].self, from: Data(payload.utf8))
    #expect(zones == [0,1800,0,0,0,0])
}

@Test func exportPreservesSleepAndWorkoutAcrossDaylightSaving() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let zone = try #require(TimeZone(identifier: "America/New_York"))
    let start = try #require(try Timestamp.parse("2025-03-08T23:00:00-05:00"))
    let end = try #require(try Timestamp.parse("2025-03-09T09:00:00-04:00"))
    try await box.store.save(StoredSleep(start: start, end: end), for: box.session.token)
    try await box.store.save(StoredWorkout(id: UUID(), start: start, end: end, sport: "Hiking", origin: "noop"),
                             for: box.session.token)
    let folder = box.root.appending(path: "csv")
    try await DataExport.csv(box.session, from: start, through: end, to: folder, zone: zone)
    let documents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    let parsed = try WhoopCSV.parse(documents.map { try Data(contentsOf: $0) }, now: now)
    #expect(parsed.history.workouts.first?.start == start && parsed.history.workouts.first?.end == end)
    #expect(parsed.history.sleep.first?.night.start == start && parsed.history.sleep.first?.night.end == end)
    #expect(parsed.history.sleep.first?.day == "2025-03-09")
    await box.store.close()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["NOOP_IMPORT_BENCHMARK"] == "1"))
func syntheticWorkoutImportTiming() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let clock = DayClock(.gmt)
    let first = try #require(clock.start("2025-01-01"))
    var csv = "Cycle timezone,Workout start time,Workout end time,Activity name,Activity Strain,Average HR (bpm)\n"
    for index in 0..<82 {
        let date = clock.key(clock.shifted(first, by: index))
        csv += "UTC,\(date) 12:00:00,\(date) 12:45:00,Running,10.5,141\n"
    }
    let file = try box.file(Data(csv.utf8), "csv")
    let begin = Darwin.clock()
    let preview = try await DataImport.preview(file, for: box.session, asOf: now)
    let previewed = Darwin.clock()
    let result = try await preview.apply(preview.available, in: box.session)
    let completed = Darwin.clock()
    let duplicate = try await preview.apply(preview.available, in: box.session)
    let replayed = Darwin.clock()
    func milliseconds(_ delta: clock_t) -> Double { Double(delta) * 1000 / Double(CLOCKS_PER_SEC) }
    print("82 workouts CPU ms, preview \(milliseconds(previewed - begin)), commit \(milliseconds(completed - previewed)), replay \(milliseconds(replayed - completed))")
    #expect(result.inserted == 82 && duplicate.replay && duplicate.inserted == 0)
    #expect(try await box.session.pastWorkouts(before: now).count == 82)
    #expect(try await box.store.blobIDs(namespace: "finished", source: box.session.id).isEmpty)
    await box.store.close()
}

@Test func liftFilesPreserveWorkingSetsAndNeverReplayAnEditedSession() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let text = """
        title,start_time,end_time,exercise_title,set_type,weight_lb,reps,rpe
        Pull,"1 Jun 2026, 18:00","1 Jun 2026, 19:00",Curl,warmup,10,3,
        Pull,"1 Jun 2026, 18:00","1 Jun 2026, 19:00",Curl,normal,100,5,7
        Pull,"1 Jun 2026, 18:00","1 Jun 2026, 19:00",Curl,normal,75,4,6
        """
    let file = try box.file(Data(text.utf8), "csv")
    let plan = try await DataImport.preview(file, for: box.session, asOf: now)
    #expect(plan.origin == "Hevy" && plan.skipped == 1 && plan.count(.workouts) == 1)
    let first = try #require(plan.history.workouts.first)
    #expect(first.duration == 3600 && first.strain == nil && first.origin == "import.hevy")
    let lift = try PropertyListDecoder().decode(TrainingRecord.self, from: #require(first.payload))
    #expect(lift.isLift && lift.title == "Pull" && lift.sets.count == 2)
    #expect(lift.sets.first?.exerciseID == lift.sets.last?.exerciseID)
    #expect(abs(lift.volumeKg - 800 * 0.45359237) < 1e-6)
    _ = try await plan.apply(plan.available, in: box.session)
    #expect(try await plan.apply(plan.available, in: box.session).replay)

    let history = """
        {"storage":{"history":[{"startTime":1748772000000,"dayName":"Workout B",
           "entries":[{"exercise":{"id":"Squat"},"unit":"lb","sets":[
               {"completedReps":5,"weight":100},{"reps":10,"weight":200},
               {"completedReps":"2","weight":{"value":80,"unit":"kg"}}]}]}]}}
        """
    let json = try box.file(Data(history.utf8), "json")
    let second = try await DataImport.preview(json, for: box.session, asOf: now)
    #expect(second.origin == "Liftosaur" && second.skipped == 1)
    let item = try #require(second.history.workouts.first)
    let decoded = try PropertyListDecoder().decode(TrainingRecord.self, from: #require(item.payload))
    #expect(decoded.isLift && decoded.seconds == 0 && decoded.sets.count == 2)
    #expect(decoded.sets.first?.exercise == "Squat")
    #expect(abs(decoded.volumeKg - (500 * 0.45359237 + 160)) < 1e-6)
    _ = try await second.apply(second.available, in: box.session)
    let batches = try await box.store.reversibleImports(source: box.session.id)
    #expect(batches.count == 2)
    let hevy = try #require(batches.first { $0.receipt.origin == "Hevy" })
    #expect(try await box.store.undoImport(hevy, for: box.session.token) == 1)
    #expect(try await box.store.workoutPayload(id: first.id, source: box.session.id) == nil)
    #expect(try await box.store.workoutPayload(id: item.id, source: box.session.id) == item.payload)
    let bad = try box.file(Data(history.replacingOccurrences(of: "lb", with: "unknown").utf8), "json")
    await #expect(throws: ImportIssue.malformed) { try await DataImport.preview(bad, for: box.session) }
    await box.store.close()
}

@Test func whoopExportProvenanceAndScopedUndo() async throws {
    let box = try await Fixture()
    defer { box.remove() }
    let file = try box.file(try #require(Data(base64Encoded: compressed)), "zip")
    let plan = try await DataImport.preview(file, for: box.session, asOf: now)
    _ = try await plan.apply(plan.available, in: box.session)
    let folder = box.root.appending(path: "history")
    let date = try #require(DayClock(.gmt).start("2026-01-02"))
    try await DataExport.csv(box.session, from: date, through: date, to: folder, zone: .gmt)
    let text = try String(contentsOf: folder.appending(path: "import_provenance.csv"), encoding: .utf8)
    #expect(text.contains(plan.digest) && text.contains("WHOOP") && text.contains("score") && text.contains("journal"))
    let batch = try #require(await box.store.reversibleImports(source: box.session.id).first)
    let other = try await box.store.activate(Source(id: "second", model: "5"))
    await #expect(throws: StorageError.concurrentChange) { try await box.store.undoImport(batch, for: other) }
    await #expect(throws: StorageError.staleSource) { try await box.store.undoImport(batch, for: box.session.token) }
    let original = try await SourceSession.activate(box.session.source, in: box.store)
    #expect(try await box.store.undoImport(batch, for: original.token) == 2)
    #expect(try await box.store.latestDay(source: original.id) == nil)
    let repeatPlan = try await DataImport.preview(file, for: original, asOf: now)
    #expect(try await repeatPlan.apply(plan.available, in: original).inserted == 2)
    await box.store.close()
}

@Test func unreadableTrainingTimelineNeverReplacesTheOriginalSelection() async throws {
    let live = try await Fixture(), damage = try await Fixture()
    defer { live.remove(); damage.remove() }
    let folder = damage.root.appending(path: "backup")
    let marker = live.root.appending(path: "NOOP3/selection.json")
    let before = try Data(contentsOf: marker)
    try await damage.session.set(Data("invalid".utf8), in: "training", for: "training.timeline.v1")
    try await damage.store.backup(to: folder)
    await #expect(throws: ImportIssue.trainingArchive) {
        try await live.store.restoreOnRestart(from: folder, for: live.session.token, validate: RestoreCheck.training)
    }
    #expect(try Data(contentsOf: marker) == before)
    #expect(try await live.store.libraries().map(\.id) == ["original"])
    #expect(try await live.store.currentToken() == live.session.token)
    let valid = live.root.appending(path: "good")
    try await live.store.backup(to: valid)
    try await live.store.restoreOnRestart(from: valid, for: live.session.token, validate: RestoreCheck.training)
    #expect(try await live.store.libraries().count == 2)
    await live.store.close()
    await damage.store.close()
}
