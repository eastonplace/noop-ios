#if os(macOS)
import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import SQLite3
import Testing
import NOOPPipeline
import NOOPTraining

/// Exercise the existing storage fixture in place so the two packages cannot
/// drift to different versions of the upgrade schema.
private func seedHistory(_ file: URL, extraSQL: String = "") throws {
    let schema = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../NOOPStorage/Tests/NOOPStorageTests/Schema/v62.sql").standardizedFileURL
    let sql = try String(contentsOf: schema, encoding: .utf8) + """

        INSERT INTO todayHealthSnapshotDatabase VALUES ('420DCB00-FFDC-4611-BD50-EDA180094601');
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
          VALUES ('strap','WHOOP','4.0','historyBLE','hr','active',0,0);
        INSERT INTO dailyMetric(deviceId,day,skinTempDevC) VALUES
          ('strap','2024-12-29',33.0), ('strap','2024-12-30',34.0), ('strap-noop','2024-12-30',-0.4);
        INSERT INTO sleepSession(deviceId,startTs,endTs,userEdited,stagesJSON)
          VALUES ('strap',1735430400,1735459200,0,'{"awake":30,"light":240,"rem":120,"deep":90}');
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES ('strap-noop','2025-01-01',77);
        INSERT INTO metricSeries VALUES ('strap-noop','2025-01-02','noop_sleep_performance_v2',82);
        INSERT INTO sleepSession(deviceId,startTs,endTs,userEdited) VALUES ('strap',1735862400,1735891200,1);
        WITH RECURSIVE readings(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM readings WHERE n < 83)
          INSERT INTO hrSample SELECT 'strap',1735689600+(n/21)*86400+(n%21)*30,145,0 FROM readings;
        """
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(file.path, &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, sql + extraSQL, nil, nil, nil) == SQLITE_OK)
}

@Test func standaloneStressReachesTodayAndTrendsOnly() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    try seedHistory(original, extraSQL: """
        INSERT INTO metricSeries VALUES
            ('my-whoop','2025-01-07','stress',0.4),
            ('my-whoop','2025-01-08','stress',2.5),
            ('strap','2025-01-08','stress',1.2),
            ('strap','2025-01-08','vitality',77),
            ('strap-noop','2025-01-09','stress',0.9);
        """)
    let prior = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let session = try #require(try await SourceSession.current(in: store))
    let clock = DayClock(.gmt)
    let day = try #require(clock.start("2025-01-08"))
    let page = try await session.page(day, clock: clock)
    #expect(page.summary == nil)
    let result = try await session.overview(for: day, clock: clock, asOf: day.addingTimeInterval(600), tiles: [.stress])
    #expect(result.page.summary?.isStandaloneStress == true)
    #expect(result.page.summary?.metrics == ["stress": 1.2])
    #expect(result.page.report == nil)
    #expect(result.series[.stress]?.points.map(\.value) == [0.4, 1.2])
    let recent = result.page.recentSeries(.stress, endingOn: day, length: 14, clock: clock)
    let series = try await session.series(.stress, from: clock.shifted(day, by: -13),
                                          until: clock.shifted(day, by: 2), clock: clock)
    #expect(series == recent)
    #expect(try await session.page(day, clock: clock) == page)
    await store.close()
    #expect(try Data(contentsOf: original) == prior)
}

@Test(arguments: ["2025-03-09", "2025-11-02"])
func legacyStressProjectsOnlyMeasuredHoursWithoutChangingScores(key: String) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    let day = try #require(clock.start(key))
    let morning = try #require(clock.calendar.date(bySettingHour: 6, minute: 0, second: 0, of: day))
    let t = Int(morning.timeIntervalSince1970)
    let stored = key.hasSuffix("02")
    try seedHistory(original, extraSQL: """
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES ('strap-noop','\(key)',88);
        \(stored ? "INSERT INTO metricSeries VALUES ('strap','\(key)','stress',0.4);" : "")
        INSERT INTO sleepSession(deviceId,startTs,endTs,userEdited)
            VALUES ('strap',\(t - 21600),\(t + 1800),1);
        INSERT INTO workout(deviceId,startTs,endTs,sport,source)
            VALUES ('strap',\(t + 7200),\(t + 7500),'Run','manual');
        WITH RECURSIVE readings(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM readings WHERE n<299)
            INSERT INTO hrSample SELECT 'strap',\(t)+n,80,0 FROM readings
            UNION ALL SELECT 'strap',\(t + 3600)+n,65,0 FROM readings
            UNION ALL SELECT 'strap',\(t + 7200)+n,150,0 FROM readings
            UNION ALL SELECT 'other',\(t + 14400)+n,100,0 FROM readings;
        """)
    let prior = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let session = try #require(try await SourceSession.current(in: store))
    let options = DailyOptions(profile: .init(), clock: clock, modelStart: key)
    let before = try await session.overview(for: day, clock: clock, asOf: morning, tiles: [.stress])
    #expect(before.page.summary?.recovery == 88)
    #expect(before.page.summary?.read(.stress) == (stored ? 0.4 : nil))
    let late = morning.addingTimeInterval(15 * 3600)
    #expect(try await session.legacyStress(for: day, asOf: late, options: options).isEmpty)
    let nine = morning.addingTimeInterval(10800)
    var live = (0..<300).map { SensorSample(.heartRate, at: nine.addingTimeInterval(Double($0)),
                                             value: 85, transport: "realtime") }
    live.append(SensorSample(.worn, at: nine, value: 0, transport: "realtime"))
    live.append(SensorSample(.heartRate, at: nine.addingTimeInterval(1), value: 85, transport: "historical"))
    try await store.ingest(SensorBatch(id: "live", samples: live), for: session.token)
    #expect(try await session.legacyStress(for: day, asOf: late, options: options).isEmpty)
    let last = nine.addingTimeInterval(300)
    try await store.ingest(SensorBatch(id: "late", samples: [
        SensorSample(.heartRate, at: last, value: 85, transport: "realtime")
    ]), for: session.token)
    #expect(try await session.legacyStress(for: day, asOf: last, options: options).isEmpty)
    let points = try await session.legacyStress(for: day, asOf: late, options: options)
    #expect(points.map(\.at) == [morning.addingTimeInterval(3600), nine])
    #expect(points.first.map { $0.score < 1.5 } == true)
    #expect(points.last.map { $0.score > 1.5 } == true)
    let after = try await session.overview(for: day, clock: clock, asOf: late, tiles: [.stress])
    #expect(after.page == before.page)
    #expect(after.page.report == nil)
    #expect(after.series[.stress] == before.series[.stress])
    #expect(try await session.legacyStress(for: clock.shifted(day, by: -1), asOf: late, options: options).isEmpty)
    await store.close()
    #expect(try Data(contentsOf: original) == prior)
}

@MainActor @Test func olderImportSurvivesLaunchBeyondTenThousandLegacyWorkouts() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    try seedHistory(original, extraSQL: """
        WITH RECURSIVE ids(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM ids WHERE n<10000)
        INSERT INTO workout(deviceId,startTs,endTs,sport,source)
        SELECT 'strap',1700000000,1700000300,printf('Sport-%05d',n),'manual' FROM ids;
        """)
    let before = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let source = try #require(try await SourceSession.current(in: store))
    let host = TrainingModel()
    func launch() async {
        host.configure(
            load: { try await source.data(in: "training", for: $0) },
            save: { try await source.set($1, in: "training", for: $0) },
            publish: { _ in }, complete: { _ in },
            legacyWorkouts: { try await source.pastWorkouts() },
            removedImportWorkouts: { try await store.removedImportWorkouts(for: source.token) },
            reconcileRemovedWorkouts: { expected, changes in
                let blobs = changes.map { BlobChange(namespace: "training", id: $0.key, data: $0.value) }
                try await store.reconcileRemovedWorkouts(blobs, expected: expected, for: source.token)
            })
        await host.restore()
    }
    await launch()
    try #require(host.recentWorkoutCount == 10_000)
    host.reset()
    let start = Date(timeIntervalSince1970: 1_600_000_000)
    let old = StoredWorkout(id: UUID(), start: start, end: start.addingTimeInterval(100),
                            sport: "Running", origin: "import.gpx")
    var history = ImportedHistory()
    history.workouts = [old]
    let receipt = try await store.importHistory(history, origin: old.origin, fingerprint: "old-run", for: source.token)
    try #require(receipt.inserted == 1)
    let nonce = "training.import.pending.v1"
    try #require(try await source.data(in: "training", for: nonce) != nil)
    // Simulate a kill before the refresh callback. Train must commit the older
    // import before consuming its nonce, even on a fully occupied boundary.
    await launch()
    #expect(host.recentWorkoutCount == 10_001)
    #expect(try await host.record(old.id).start == start)
    #expect(try await source.data(in: "training", for: nonce) == nil)
    host.reset()
    await launch()
    #expect(host.recentWorkoutCount == 10_001)
    #expect(try await host.record(old.id).start == start)
    await store.close()
    #expect(try Data(contentsOf: original) == before)
}

@Test func priorIndexZoneLookupBindsExactWorkoutAndSource() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    try seedHistory(original, extraSQL: """
        INSERT INTO workout(deviceId,startTs,endTs,sport,source,durationS,zonesJSON)
        VALUES ('strap',100,700,'Running','whoop',600,'{"z1":20,"z4":30}'),
               ('strap',100,700,'Yoga','whoop',600,'{"z1":90}');
        """)
    let prior = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let source = try #require(try await SourceSession.current(in: store))
    let rows = try await source.pastWorkouts()
    var run = try #require(rows.first { $0.sport == "Running" })
    let split = try #require(run.importedZones)
    #expect(split.percentages == [20, nil, nil, 30, nil])
    run.importedZones = nil
    #expect(try await source.legacyZones(for: run) == split)
    var changed = run
    changed.end.addTimeInterval(1)
    #expect(try await source.legacyZones(for: changed) == nil)
    changed = run
    changed.sport = "Yoga"
    #expect(try await source.legacyZones(for: changed) == nil)
    try await store.deactivate(source.token)
    let stale = run
    await #expect(throws: StorageError.staleSource) { try await source.legacyZones(for: stale) }
    await store.close()
    #expect(try Data(contentsOf: original) == prior)
}

@Test func legacyWorkoutHeartUsesOnlyLinkedSecondsAndLabelsCurrentMaximum() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    try seedHistory(original, extraSQL: """
        INSERT INTO workout(deviceId,startTs,endTs,sport,source,durationS)
        VALUES ('strap',100,108,'Running','whoop',8);
        INSERT INTO hrSample VALUES ('strap',100,120,0),('strap',101,130,0),('other',102,190,0),
                                    ('strap',103,160,0),('strap',104,150,0),('strap',108,180,0);
        """)
    let before = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let source = try #require(try await SourceSession.current(in: store))
    let rows = try await source.pastWorkouts()
    let run = try #require(rows.first { $0.sport == "Running" })
    let data = try await source.heartDetails(for: run, profile: AthleteProfile(maximumHR: 200))
    #expect(data.estimated && data.maximumBPM == 200)
    #expect(data.heartRate.map(\.bpm) == [120, 130, 160, 150])
    #expect(data.heartRate.map(\.segment) == [1, 1, 2, 2])
    #expect(data.zoneTimes == [0, 0, 1, 0, 1, 0])
    await store.close()
    #expect(try Data(contentsOf: original) == before)
}

@Test func trainingLoadSeriesReadsCanonicalLegacyStrainWithoutReportsOrWrites() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    try seedHistory(original, extraSQL: """
        WITH RECURSIVE dates(n) AS (SELECT 0 UNION ALL SELECT n+1 FROM dates WHERE n < 41)
          INSERT INTO dailyMetric(deviceId,day,strain,strainVersion)
          SELECT 'strap-noop',date('2025-03-01','+'||n||' days'),50,2 FROM dates;
        INSERT INTO dailyMetric(deviceId,day,strain,strainVersion)
          VALUES ('other-noop','2025-04-11',100,2), ('strap','2025-04-12',80,NULL);
        """)
    let before = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let source = try #require(try await SourceSession.current(in: store))
    let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
    let end = try #require(clock.start("2025-04-11"))
    let series = try await source.trainingLoadSeries(through: end, clock: clock)
    #expect(series.state == .established && series.measuredDays == 42)
    #expect(!series.current.isSaved && series.current.strain == 10.5)
    #expect(series.current.load?.acute == 10.5 && series.current.load?.chronic == 10.5)
    let next = try await source.trainingLoadSeries(through: clock.shifted(end, by: 1), clock: clock)
    #expect(next.state == .missingDay && next.current.load == nil)
    await store.close()
    #expect(try Data(contentsOf: original) == before)
}

@Test func historicalUpgradeProtectsAliasesAndOrphanScores() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let original = dir.appending(path: "2.0.4.sqlite")
    try seedHistory(original)
    let prior = try Data(contentsOf: original)
    let store = try HealthStore(url: dir.appending(path: "noop.sqlite"), legacyURL: original)
    let source = try #require(try await SourceSession.current(in: store))
    #expect(await source.canReviewHistory)
    let clock = DayClock(.gmt)
    let imported = try await source.page(try #require(clock.start("2024-12-29")), clock: clock)
    let day = try #require(imported.summary)
    #expect(day.read(.temperature) == nil)
    #expect(day.legacySkinTemperature(units: DisplayUnits()) == 91.4.formatted(.number.precision(.fractionLength(1))) + " °F")
    #expect(day.legacySkinTemperature(units: DisplayUnits(fahrenheit: false)) == 33.0.formatted(.number.precision(.fractionLength(1))) + " °C")
    let merged = try await source.page(try #require(clock.start("2024-12-30")), clock: clock)
    #expect(merged.summary?.read(.temperature) == -0.4)
    #expect(merged.summary?.legacySkinTemperature(units: DisplayUnits()) != nil)
    #expect(imported.mainNight?.stages.isEmpty == true)
    #expect(imported.mainNight?.asleepMinutes == nil)
    #expect(imported.importedSleepTotals?.asleepMinutes == 450)
    #expect(imported.importedSleepTotals?.minutes[.rem] == 120)
    let options = DailyOptions(profile: .init(), clock: clock, modelStart: "2025-01-05")
    let date = try #require(clock.start("2025-01-04"))
    let now = clock.shifted(date, by: 1)
    let preview = try await source.reviewHistory(endingOn: date, days: 4, options: options, now: now)
    #expect(preview.entries.map(\.status) == [.alreadyScored, .alreadyScored, .protectedSleep, .ready])
    #expect(try await source.saveHistory(preview, options: options, now: now) == 1)
    let rows = try await store.days(from: "2025-01-01", through: "2025-01-04", source: source.id)
    try #require(rows.map(\.day) == ["2025-01-01", "2025-01-02", "2025-01-04"])
    #expect(rows[1].model == "2.0.4" && rows[1].sourceID == "strap-noop")
    #expect(rows[1].sleepScore == 82 && rows[1].strain == nil)
    #expect(rows.first?.recovery == 77)
    #expect(rows.last?.strain != nil)
    #expect(try await store.legacyMetric(key: "noop_sleep_performance_v2", day: "2025-01-02",
                                         deviceID: "strap-noop") == 82)
    await store.close()
    #expect(try Data(contentsOf: original) == prior)
}

@Test func aggregateSleepDoesNotInventMissingOrEditedIntervals() {
    let start = Date(timeIntervalSince1970: 1000000)
    var row = StoredSleep(start: start, end: start.addingTimeInterval(28_800),
                          stagesJSON: #"{"light":200,"rem":0,"deep":100,"awake":30}"#, origin: "strap")
    func page() -> DayPage { DayPage(key: "1970-01-12", nights: [row]) }
    #expect(page().importedSleepTotals?.minutes[.light] == 200)
    #expect(page().importedSleepTotals?.minutes[.rem] == nil)
    #expect(page().importedSleepTotals?.asleepMinutes == nil)
    row.userEdited = true
    #expect(page().importedSleepTotals == nil)
    row.userEdited = false
    row.adjustedStart = start.addingTimeInterval(60)
    #expect(page().importedSleepTotals == nil)
    row.adjustedStart = nil
    row.stagesJSON = #"{"light":470,"rem":20,"deep":0,"awake":20}"#
    #expect(page().importedSleepTotals == nil)
    row.stagesJSON = #"{"light":10,"rem":-20,"deep":0,"awake":20}"#
    #expect(page().importedSleepTotals == nil)
}
#endif
