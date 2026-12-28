import Testing
import Foundation
@testable import NOOPStorage

private let a = Source(id: "a", model: "WHOOP 4.0")
private let b = Source(id: "b", model: "WHOOP 5.0 / MG")

private func hr(_ timestamp: Double, _ value: Double = 70) -> SensorSample {
    .init(.heartRate, at: at(timestamp), value: value, transport: "realtime")
}

private func batch(_ id: String = "one") -> SensorBatch {
    .init(id: id, samples: [hr(10),hr(12),hr(20,88)],
          events: [.init(at: at(40), kind: "worn", payload: Data([1]))],
          raw: Data([1,2,3]), cursor: Data([9,8]))
}

@Test func receiptAndCursorAreAtomicAndReplaySafe() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let first = try await store.ingest(batch(), for: token)
    #expect(!first.replayed)
    #expect(try await store.pendingBounds(source: "a") == at(10)...at(40))
    #expect(try await store.rawBatch(id: "one", source: "a") == Data([1,2,3]))
    let invalid = SensorBatch(id: "invalid", samples: [hr(90), hr(91, .nan)], cursor: Data([5]))
    await #expect(throws: StorageError.self) { try await store.ingest(invalid, for: token) }
    #expect(try await store.latestSamples(.heartRate, source: "a").map(\.value) == [88])
    await store.close()
    let read = try HealthStore(url: box.db)
    let second = try await read.ingest(batch(), for: token)
    #expect(second.replayed && second.sequence == first.sequence)
    await #expect(throws: StorageError.conflictingReceipt) {
        try await read.ingest(.init(id: "one", samples: [hr(88)]), for: token)
    }
    #expect(try await read.latestCursor(source: "a") == Data([9,8]))
    let pending = try await read.pendingReceipts(source: "a")
    #expect(pending == [second])
    #expect(try await read.events(from: at(40), to: at(41), source: "a").count == 1)
    let summary = DaySummary(day: "2026-12-27", model: "first", recovery: 94)
    try await read.publish([summary], receipts: pending, for: token, expecting: 0)
    #expect(try await read.pendingBounds(source: "a") == nil)
    #expect(try await read.latestDay(source: "a")?.recovery == 94)
    #expect(try await read.pruneLiveReceipts(before: at(100), for: token) == 0)
    await read.close()
}

@Test func sourceABARejectsDelayedCallbacksAndWrongHardware() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let first = try await store.activate(a)
    let other = try await store.activate(b)
    try await store.ingest(batch(), for: other)
    var paired = a
    paired.peripheralID = UUID()
    let last = try await store.activate(paired)
    #expect(first.id == last.id && first.generation < last.generation)
    await #expect(throws: StorageError.staleSource) { try await store.ingest(batch(), for: first) }
    await #expect(throws: StorageError.staleSource) { try await store.save(JournalEntry(day: "2025-11-28"), for: other) }
    await #expect(throws: StorageError.self) { try await store.activate(a) }
    #expect(try await store.latestSamples(.heartRate, source: last.id).isEmpty)
    #expect(try await store.latestSamples(.heartRate, source: b.id).count == 1)
    let third = try await store.ingest(batch(), for: last)
    #expect(!third.replayed)
    try await store.deleteSource(last)
    #expect(try await store.currentToken() == nil)
    #expect(try await store.latestSamples(.heartRate, source: a.id).isEmpty)
    #expect(try await store.rawBatch(id: "one", source: a.id) == nil)
    #expect(try await store.rawBatch(id: "one", source: b.id) != nil)
    await store.close()
}

@Test func whoop5LateEvidenceAndTransportSelection() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(b)
    let initial = SensorBatch(id: "rr", samples: [
        .init(.rr, at: at(101), value: 500, transport: "historical"),
        .init(.rr, at: at(100), value: 789, transport: "standard"),
        .init(.rr, at: at(102), value: 500, transport: "historical", suspect: false)
    ])
    try await store.ingest(initial, for: token)
    let chosen = try await store.scoringRR(from: at(99), to: at(102), source: "b", isWhoop5: true)
    #expect(chosen.map(\.value) == [500])
    try await store.ingest(.init(id: "late", samples: [hr(101.5), hr(102.5)]), for: token)
    let revised = try await store.scoringRR(from: at(99), to: at(102), source: "b", isWhoop5: true)
    #expect(revised.map(\.value) == [789])
    let raw = try await store.latestSamples(.rr, source: "b", limit: 3)
    #expect(raw.map(\.suspect) == [nil, true, false])
    let final = try await store.scoringRR(from: at(99), to: at(103), source: "b", isWhoop5: true)
    #expect(final.map(\.timestamp) == [at(102)])
    await store.close()
}

@Test func whoop4SelectsEachCompleteHourBeforeClippingAndLimit() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let observations: [SensorSample] = [
        .init(.rr, at: at(100), value: 701, transport: "historical"),
        .init(.rr, at: at(3000), value: 680, transport: "realtime"),
        .init(.rr, at: at(3800), value: 801, transport: "standard"),
        .init(.rr, at: at(3800), value: 780, transport: "realtime"),
        .init(.rr, at: at(3800), value: 780, ordinal: 1, transport: "realtime"),
        .init(.rr, at: at(3800), value: 790, ordinal: 1, transport: "realtime")
    ]
    let receipt = try await store.ingest(.init(id: "four", samples: observations), for: token)
    let output = try await store.scoringRR(from: at(2000), to: at(3900), source: a.id, isWhoop5: false)
    #expect(output.map(\.value).sorted() == [780,780,790])
    let limited = try await store.scoringRR(from: at(2000), to: at(3900), source: a.id, isWhoop5: false, limit: 1)
    #expect(limited.first?.timestamp == at(3800))
    #expect(try await store.pruneLiveReceipts(before: at(3901), for: token) == 0)
    try await store.markAnalyzed([receipt], for: token)
    #expect(try await store.pruneLiveReceipts(before: at(3901), for: token) == 1)
    #expect(try await store.latestSamples(.rr, source: a.id, limit: 10).count == 6)
    await store.close()
}

@Test func editDuringScoringCannotLosePendingWork() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let receipt = try await store.ingest(batch(), for: token)
    let revision = try await store.editRevision(source: a.id)
    let night = StoredSleep(start: at(100), end: at(600), userEdited: true)
    try await store.save(night, for: token)
    let day = DaySummary(day: "2026-12-26", model: "3")
    await #expect(throws: StorageError.concurrentChange) {
        try await store.publish([day], receipts: [receipt], for: token, expecting: revision)
    }
    let fresh = try await store.editRevision(source: a.id)
    let conflict = StoredSleep(start: at(100), end: at(800))
    await #expect(throws: StorageError.protectedRecord) {
        try await store.publish([day], receipts: [receipt], for: token, expecting: fresh, sleep: [conflict])
    }
    #expect(try await store.pendingReceipts(source: a.id).count == 1)
    #expect(try await store.latestDay(source: a.id) == nil)
    #expect(try await store.sleep(from: at(99), to: at(1000), source: a.id) == [night])
    try await store.publish([day], receipts: [receipt], for: token, expecting: fresh)
    try await store.sealDays(before: "2026-12-27", for: token)
    await #expect(throws: StorageError.protectedRecord) { try await store.save(day, for: token) }
    await store.close()
}

@Test func interruptedWorkoutAndAtomicRecovery() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    try await store.putBlob(Data([2]), namespace: "lift", id: "pending", for: token)
    let record = StoredWorkout(id: UUID(), start: at(100), end: at(800), sport: "Lift", origin: "3",
                               payload: Data(repeating: 13, count: 5_000_000))
    let dismiss = BlobChange(namespace: "lift", id: "pending", data: nil)
    let invalid = BlobChange(namespace: "", id: "corrupt", data: Data())
    await #expect(throws: StorageError.self) { try await store.save(record, for: token, blobs: [dismiss, invalid]) }
    #expect(try await store.workouts(from: at(99), to: at(900), source: a.id).isEmpty)
    #expect(try await store.blob(namespace: "lift", id: "pending", source: a.id) == Data([2]))
    try await store.save(record, for: token, blobs: [dismiss])
    try await store.save(record, for: token, blobs: [dismiss])
    #expect(try await store.blobIDs(namespace: "lift", source: a.id).isEmpty)
    #expect(try await store.workouts(from: at(100), to: at(900), source: a.id) == [record])
    let lite = try await store.workouts(from: at(100), to: at(900), source: a.id, includePayload: false)
    #expect(lite.count == 1 && lite.first?.payload == nil)
    try await store.putBlob(Data([1]), namespace: "finished", id: record.id.uuidString, for: token)
    let remove = BlobChange(namespace: "finished", id: record.id.uuidString, data: nil)
    await #expect(throws: StorageError.self) {
        try await store.deleteWorkout(id: record.id, for: token, blobs: [remove, invalid])
    }
    #expect(try await store.workoutPayload(id: record.id, source: a.id) != nil)
    #expect(try await store.blob(namespace: "finished", id: record.id.uuidString, source: a.id) == Data([1]))
    try await store.deleteWorkout(id: record.id, for: token, blobs: [remove])
    #expect(try await store.blob(namespace: "finished", id: record.id.uuidString, source: a.id) == nil)
    #expect(try await store.workoutPayload(id: record.id, source: a.id) == nil)
    await #expect(throws: StorageError.protectedRecord) { try await store.save(record, for: token) }
    await store.close()
}

@Test func concurrentClaimsHaveOneWinner() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let claim = BlobChange(namespace: "notification", id: "morning", data: Data())
    let winners = try await withThrowingTaskGroup(of: Bool.self) { group in
        for _ in 0..<30 { group.addTask { try await store.compareAndSet(claim, expected: nil, for: token) } }
        var n = 0
        for try await winner in group where winner { n += 1 }
        return n
    }
    #expect(winners == 1)
    #expect(try await store.blob(namespace: "notification", id: "morning", source: a.id) == Data())
    await store.close()
}

@Test func timeZonesBoundsAndBuckets() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let day = DaySummary(day: "2024-02-29", model: "3", timeZoneID: "America/New_York")
    try await store.save(day, for: token)
    let result = try await store.latestDay(source: "a")
    #expect(result?.timeZoneID == "America/New_York")
    await #expect(throws: StorageError.invalid("day")) {
        try await store.save(DaySummary(day: "2025-02-29", model: "3"), for: token)
    }
    await #expect(throws: StorageError.invalid("day")) {
        try await store.save(DaySummary(day: "2026-13-01", model: "3"), for: token)
    }
    try await store.ingest(.init(id: "tw", samples: [hr(100,80),hr(103,90),hr(111,140),hr(130,87),hr(140,30)]), for: token)
    let bins = try await store.buckets(.heartRate, from: at(100), to: at(140), interval: 10, source: "a")
    #expect(bins.map(\.mean) == [85,140,87])
    #expect(bins.map(\.start) == [at(100),at(110),at(130)])
    #expect(bins.first?.count == 2 && bins.first?.minimum == 80 && bins.first?.maximum == 90)
    await #expect(throws: StorageError.self) {
        try await store.samples(.heartRate, from: at(100), to: at(200), source: "a", limit: -1)
    }
    await store.close()
}

@Test func mixedMinuteRollupIsWeightedAndReopenedAfterLateData() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO hrSample VALUES ('my-whoop',15,80,0), ('my-whoop',19,250,0);
        INSERT INTO ppgHrSample VALUES ('my-whoop',15,42,1), ('my-whoop',20,90,1);
        INSERT INTO metricSeries VALUES ('hydration','2024-12-27','oz',24);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    #expect(try await store.legacyMetric(key: "oz", day: "2024-12-27", deviceID: "hydration") == 24)
    let cached = try await store.buckets(.heartRate, from: at(0), to: at(240), interval: 120, source: token.id)
    #expect(cached.map(\.mean) == [85])
    let incoming = SensorBatch(id: "late", samples: [
        hr(15.5, 200), hr(29, 22), hr(33, 241), hr(60, 120), hr(125, 100), hr(125.5, 105), hr(145, 110),
        .init(.heartRate, at: at(15.7), value: 60, transport: "historical"),
        .init(.heartRate, at: at(61), value: 40, transport: "historical", suspect: true)
    ])
    try await store.ingest(incoming, for: token)
    let bins = try await store.buckets(.heartRate, from: at(0), to: at(141.5), interval: 120, source: token.id)
    #expect(bins.map(\.mean) == [90,105])
    #expect(bins.map(\.count) == [3,1])
    #expect(bins.map(\.minimum) == [60,105])
    #expect(bins.map(\.maximum) == [120,105])
    #expect(bins.map(\.end) == [at(120),at(141.5)])
    let partial = try await store.buckets(.heartRate, from: at(0), to: at(61), interval: 120, source: token.id)
    #expect(partial.first?.count == 3)
    #expect(partial.first?.mean == 90)
    await store.close()
    let reopened = try HealthStore(url: box.db, legacyURL: box.legacy)
    let again = try await reopened.buckets(.heartRate, from: at(0), to: at(141.5), interval: 120, source: token.id)
    #expect(again == bins)
    await reopened.close()
}

@Test func correctedSleepRejectsShiftedRedetection() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO sleepSession(deviceId,startTs,startTsAdjusted,endTs,userEdited)
        VALUES('my-whoop-noop',100,80,200,1)
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let token = try #require(await store.currentToken())
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(StoredSleep(start: at(79), end: at(99)), for: token)
    }
    try await store.save(StoredSleep(start: at(200), end: at(350), userEdited: true), for: token)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(StoredSleep(start: at(210), end: at(330)), for: token)
    }
    await store.close()
}

@Test func replaceGeneratedSleepAndSuppressDismissedDayAtomically() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let old = StoredSleep(start: at(100), end: at(300), origin: "noop3")
    let late = StoredSleep(start: at(80), end: at(320), origin: "noop3")
    let nap = StoredSleep(start: at(500), end: at(590), origin: "nap")
    try await store.publish([], receipts: [], for: token, sleep: [old, nap])
    await #expect(throws: StorageError.protectedRecord) {
        try await store.publish([], receipts: [], for: token, sleep: [late], replacingAutoStarts: [old.start, nap.start])
    }
    #expect(try await store.sleep(from: at(0), to: at(600), source: token.id) == [old,nap])
    try await store.publish([], receipts: [], for: token, sleep: [late], replacingAutoStarts: [old.start])
    #expect(try await store.sleep(from: at(0), to: at(600), source: token.id) == [late,nap])
    try await store.deleteSleep(start: late.start, for: token, dismissDay: "2026-12-27")
    #expect(try await store.sleep(from: at(0), to: at(600), source: token.id) == [nap])
    #expect(try await store.blob(namespace: "sleep.dismissed", id: "2026-12-27", source: token.id) == Data([1]))
    await store.close()
}

@Test func switchingArchivesNeverOverwritesOriginalOrAutomaticallyReconnects() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let original = try HealthStore.openSelected(under: box.folder)
    let token = try await original.activate(a)
    let directory = box.folder.appending(path: "backup")
    #expect(try await !original.requiresReconnect())
    let privateKeys = ["finished", "health.export", "settings", "coach-consent", "unknown.consent"]
    let grant = "appleHealth.v3"
    for namespace in privateKeys {
        try await original.putBlob(Data([1]), namespace: namespace, id: grant, for: token)
    }
    for namespace in ["insights.body", "spot.hrv"] {
        try await original.putBlob(Data([2]), namespace: namespace, id: "measurements", for: token)
    }
    try await original.putBlob(Data([1]), namespace: "coach", id: "library", for: token)
    try await original.backup(to: directory)
    try await original.save(JournalEntry(day: "2026-12-27", note: "newer"), for: token)
    try await original.restoreOnRestart(from: directory, for: token)
    let choices = try await original.libraries()
    #expect(choices.count == 2)
    #expect(choices[0].open && choices[1].next)
    await #expect(throws: StorageError.staleSource) { try await original.allowReconnect(for: token) }
    await original.close()
    let restored = try HealthStore.openSelected(under: box.folder)
    let restoredToken = try #require(await restored.currentToken())
    #expect(restoredToken != token)
    for namespace in privateKeys {
        #expect(try await restored.blob(namespace: namespace, id: grant, source: token.id) == nil)
    }
    for namespace in ["insights.body", "spot.hrv"] {
        #expect(try await restored.blob(namespace: namespace, id: "measurements", source: token.id) == Data([2]))
    }
    #expect(try await restored.blob(namespace: "coach", id: "library", source: token.id) == Data([1]))
    #expect(try await restored.requiresReconnect())
    #expect(try await restored.journal(day: "2026-12-27", source: token.id).note == nil)
    try await restored.allowReconnect(for: restoredToken)
    #expect(try await !restored.requiresReconnect())
    try await restored.selectOnRestart("original", for: restoredToken)
    await restored.close()
    let back = try HealthStore.openSelected(under: box.folder)
    #expect(try await back.requiresReconnect())
    for namespace in privateKeys {
        #expect(try await back.blob(namespace: namespace, id: grant, source: token.id) == Data([1]))
    }
    #expect(try await back.journal(day: "2026-12-27", source: token.id).note == "newer")
    await back.close()
}

@Test func archivedQuestionsAndStackDoses() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO journal(deviceId,day,question,answeredYes) VALUES ('noop-journal','2026-12-26','water',1);
        INSERT INTO coachingStack VALUES ('a','Daily',NULL,NULL,1,NULL,1), ('b','Daily',NULL,NULL,1,NULL,2);
        INSERT INTO coachingStackItem VALUES ('a','water',NULL,NULL,1), ('b','walk',30,'min',1);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    #expect(try await store.journalQuestions(source: "my-whoop") == ["water"])
    #expect(try await store.journalQuestions(source: "another").isEmpty)
    let stacks = try await store.legacyJournalStacks()
    #expect(stacks["Daily"] == ["water": nil])
    #expect(stacks["Daily 2"] == ["walk": 30])
    await store.close()
}

@Test func importedHistoryInsertsOnlyGapsAndRollsBackOnInvalidTail() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    let day = "2026-12-27"
    try await store.save(.init(day: day, model: "3", recovery: 97), for: token)
    var batch = ImportedHistory()
    batch.summaries = [.init(day: day, model: "import.test", recovery: 54), .init(day: "2026-12-26", model: "import.test")]
    batch.journal = [.init(day: day, answers: ["ride": .init(yes: true)])]
    batch.sleep = [(day, StoredSleep(start: at(1), end: at(55), origin: "import.test"))]
    batch.workouts = [StoredWorkout(id: UUID(), start: at(56), end: at(200), sport: "Ride", origin: "import.test")]
    batch.healthTotals["invalid"] = Data()
    let invalid = batch
    await #expect(throws: StorageError.self) {
        try await store.importHistory(invalid, origin: "test", fingerprint: "1", for: token)
    }
    #expect(try await store.sleep(from: at(0), to: at(100), source: token.id).isEmpty)
    #expect(try await store.journalQuestions(source: token.id).isEmpty)
    batch.healthTotals = [:]
    let receipt = try await store.importHistory(batch, origin: "test", fingerprint: "1", for: token)
    #expect(receipt.inserted == 4 && receipt.skipped == 1)
    let replay = try await store.importHistory(batch, origin: "test", fingerprint: "1", for: token)
    #expect(replay.replay)
    #expect(try await store.latestDay(source: token.id)?.recovery == 97)
    #expect(try await store.journalQuestions(source: token.id) == ["ride"])
    let other = try await store.importHistory(batch, origin: "test", fingerprint: "2", for: token)
    #expect(other.inserted == 0 && other.skipped == 5)
    await store.close()
}

@Test func canonicalHistoryOwnedByOldLiveSourceAcrossSwitches() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        UPDATE pairedDevice SET id='unit-A',historyLineage='owner',historyCursorEpoch=3;
        INSERT INTO pairedDevice(id,brand,model,sourceKind,capabilities,status,addedAt,lastSeenAt)
        VALUES('unit-B','WHOOP','4.0','liveBLE','hr','paired',0,0);
        INSERT INTO dailyMetric(deviceId,day,recovery) VALUES
        ('my-whoop','2025-12-25',54),('my-whoop-noop','2025-12-25',63),('unit-A-noop','2025-12-25',71),
        ('my-whoop','2025-12-26',65),('unit-A','2025-12-26',80),('unit-B','2025-12-25',35);
        INSERT INTO metricSeries VALUES('nutrition-csv','2025-12-25','protein_g',55);
        """)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let active = try #require(await store.activeSource())
    let old = try #require(await store.currentToken())
    let history = try await store.days(from: "2025-12-25", through: "2025-12-26", source: active.id)
    #expect(history.map(\.recovery) == [63,80])
    let expected = "dashboard:my-whoop|D0F9F080-49CA-4F5C-A317-EACADD082161|dashboard:my-whoop|"
        + "apple-health,live:unit-A:owner:3,my-whoop,my-whoop-noop,unit-A,unit-A-noop|"
        + "today-health-v3|strain-v2|sleep-performance-v2|live:unit-A:owner:3"
    #expect(try await store.legacyCoachScope(source: active.id) == expected)
    let nutrition = try await store.legacyNutrition(from: "2025-12-24", through: "2025-12-26")
    #expect(nutrition["2025-12-25"]?["protein_g"] == 55)
    let other = try await store.activate(Source(id: "unit-B", model: "4.0"))
    #expect(try await store.latestDay(source: other.id)?.recovery == 35)
    let again = try await store.activate(active)
    #expect(old != again)
    #expect(try await store.latestDay(source: again.id)?.recovery == 80)
    await #expect(throws: StorageError.protectedRecord) {
        try await store.save(DaySummary(day: "2025-12-25", model: "3"), for: again)
    }
    await store.close()
}

@Test func lateOffWristMaskWithdrawsHeartFromRollupButRetainsRaw() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    let store = try HealthStore(url: box.db)
    let token = try await store.activate(a)
    try await store.ingest(.init(id: "sample", samples: [hr(9,50),hr(10,99),hr(11,80)]), for: token)
    for value in [0,1] {
        let mask = SensorSample(.worn, at: at(10.1), value: Double(value), transport: "historical")
        try await store.ingest(.init(id: "mask-\(value)", samples: [mask]), for: token)
        let bucket = try await store.buckets(.heartRate, from: at(0), to: at(60), interval: 60, source: token.id).first
        #expect(bucket?.count == (value == 0 ? 2 : 3))
        #expect(bucket?.maximum == (value == 0 ? 80 : 99))
    }
    #expect(try await store.samples(.heartRate, from: at(0), to: at(60), source: token.id).count == 3)
    await store.close()
}

@Test func longLegacyChartKeepsMeasuredAndOpticalPrecedenceAcrossCacheBoundaries() async throws {
    let box = try Sandbox()
    defer { box.destroy() }
    try box.seed("""
        INSERT INTO hrSample VALUES
          ('my-whoop',0,30,0),('my-whoop',5.2,85,0),('my-whoop',5.9,105,0),
          ('my-whoop',8,29,0),('my-whoop',9,241,0),('my-whoop',1799,240,0),
          ('my-whoop',1800,80,0),('my-whoop',1801,0,0);
        INSERT INTO ppgHrSample VALUES
          ('other',12,100,1),('my-whoop',1800,120,1),('my-whoop',1801,100,1);
        """)
    let original = try Data(contentsOf: box.legacy)
    let store = try HealthStore(url: box.db, legacyURL: box.legacy)
    let first = try await store.buckets(.heartRate, from: at(0), to: at(1800), interval: 1800, source: "my-whoop")
    #expect(first.map(\.count) == [3])
    #expect(first.map(\.minimum) == [30])
    #expect(first.map(\.maximum) == [240])
    #expect(first.map(\.mean) == [125])
    let both = try await store.buckets(.heartRate, from: at(0), to: at(3600), interval: 1800, source: "my-whoop")
    #expect(both.map(\.mean) == [125, 90])
    #expect(both.map(\.count) == [3, 2])
    await store.close()
    let reopened = try HealthStore(url: box.db, legacyURL: box.legacy)
    let combined = try await reopened.buckets(.heartRate, from: at(0), to: at(3600), interval: 1800, source: "my-whoop")
    #expect(combined == both)
    await reopened.close()
    #expect(try Data(contentsOf: box.legacy) == original)
}
