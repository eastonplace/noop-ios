import CryptoKit
import Foundation
import NOOPLogic
import NOOPStorage
import NOOPPipeline
import NOOPMetrics

@main enum Verify {
    enum Failure: Error { case argument, source, mismatch(String) }

    static func require(_ value: Bool, _ description: String) throws {
        if !value { throw Failure.mismatch(description) }
    }

    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.argument }
        let fixture = URL(filePath: CommandLine.arguments[1])
        let snapshot = try Data(contentsOf: fixture)
        let root = FileManager.default.temporaryDirectory.appending(path: "Replay204-\(UUID())")
        let original = root.appending(path: "OpenWhoop/whoop.sqlite")
        try FileManager.default.createDirectory(at: original.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try snapshot.write(to: original)
        let expectedWorkouts = try WorkoutIdentity.originalRows(in: original)
        let clock = DayClock(TimeZone(identifier: "America/New_York")!)
        let store = try await StoreLocation.open(under: root)
        guard let session = try await SourceSession.current(in: store) else { throw Failure.source }
        try require(session.id == "my-whoop" && session.source.brand == "WHOOP", "demo source")
        let rows = try await store.days(from: "2000-01-01", through: "2100-01-01", source: session.id)
        try require(rows.count == 120 && rows.allSatisfy { $0.model == "2.0.4" }, "precisely 120 WHOOP days")
        guard let last = rows.last, let first = rows.first, let date = clock.start(last.day), let begin = clock.start(first.day)
        else { throw Failure.source }
        let raw = try await store.legacyDays(deviceID: session.id, from: first.day, through: last.day)
        try require(raw.count == rows.count, "complete original score series")
        // The demo's final day has both an imported value and a canonical
        // version-2 override. The latter was used by 2.0.4 on its home screen.
        let calculated = try await store.legacyDays(deviceID: session.id + "-noop", from: first.day, through: last.day)
        try require(calculated.count == 1 && calculated.first?.day == last.day &&
                    calculated.first?.strainVersion == 2 && calculated.first?.strain != nil &&
                    calculated.first?.strain != raw.last?.strain, "independent imported and calculated Strain")
        for pair in zip(rows, raw) {
            let prior = calculated.first(where: { $0.day == pair.1.day }) ?? pair.1
            try require(pair.0.day == pair.1.day && pair.0.recovery == pair.1.recovery && pair.0.hrv == pair.1.hrv &&
                    pair.0.strain == prior.strain && pair.0.strainVersion == prior.strainVersion &&
                    pair.0.read(.strain) == prior.strain.map({ $0 * 0.21 }) &&
                    pair.0.efficiency == pair.1.efficiency && pair.0.restingHR == pair.1.restingHR &&
                    pair.0.sleepScore == pair.1.sleepScore && pair.0.totalSleepMin == pair.1.totalSleepMin, "preserve values \(pair.0.day)")
        }
        let stop = clock.shifted(date, by: 1)
        let nights = try await store.sleep(from: begin.addingTimeInterval(-86400), to: stop, source: session.id)
        let workouts = try await store.workouts(from: begin.addingTimeInterval(-86400), to: stop, source: session.id)
        try require(nights.count == 120 && nights.allSatisfy { $0.window()?.stages.isEmpty == false }, "sleep windows and stages")
        let observedWorkouts = workouts.map(WorkoutIdentity.init)
        try require(!expectedWorkouts.isEmpty && observedWorkouts.count == expectedWorkouts.count &&
                    Set(observedWorkouts) == expectedWorkouts, "every original WHOOP workout, exactly once")
        let chart = try await session.overview(for: date, clock: clock, asOf: stop, tiles: Personalization.defaultTiles)
        try require(chart.page.summary == last, "current day")
        try require(!chart.pulse.series.isEmpty, "pulse available")
        let samples = try await store.samples(.heartRate, from: begin, to: stop, source: session.id)
        print("WHOOP history: \(rows.count) score days, \(nights.count) nights, \(workouts.count) workouts, \(samples.count) pulse samples")
        print("On \(last.day): Recovery \(last.recovery ?? -1); HRV \(last.hrv ?? -1); Sleep \(last.sleepScore ?? -1); strain (stored) \(last.strain ?? -1)")
        var edited = nights[0]
        edited.userEdited = true
        edited.adjustedStart = edited.start.addingTimeInterval(180)
        try await session.saveSleep(edited, replacing: nights[0])
        do {
            try await store.save(DaySummary(day: last.day, model: "changed", recovery: 0), for: session.token)
            throw Failure.mismatch("accepted protected day")
        } catch StorageError.protectedRecord {}
        await store.close()

        let reopened = try await StoreLocation.open(under: root)
        guard let again = try await SourceSession.current(in: reopened) else { throw Failure.source }
        let newRows = try await reopened.days(from: first.day, through: last.day, source: again.id)
        try require(newRows == rows, "score values across a restart")
        let importedAgain = try await reopened.legacyDays(deviceID: again.id, from: first.day, through: last.day)
        let calculatedAgain = try await reopened.legacyDays(deviceID: again.id + "-noop", from: first.day, through: last.day)
        try require(importedAgain == raw && calculatedAgain == calculated, "both original score sources")
        let changed = try await reopened.sleep(from: begin.addingTimeInterval(-86400), to: stop, source: again.id)
        try require(changed == [edited] + nights.dropFirst(), "one retained edit, all other nights unchanged")
        let resumedWorkouts = try await reopened.workouts(from: begin.addingTimeInterval(-86400), to: stop, source: again.id)
        try require(resumedWorkouts == workouts, "workout history across a restart")
        let resumedSamples = try await reopened.samples(.heartRate, from: begin, to: stop, source: again.id)
        try require(!samples.isEmpty && resumedSamples == samples, "pulse history across a restart")
        await reopened.close()
        try require(try Data(contentsOf: original) == snapshot, "changed original bytes")
        print("Preserved all 120 days after an edit and restart. Unchanged source SHA-256 \(snapshot.contentID)")
    }
}
