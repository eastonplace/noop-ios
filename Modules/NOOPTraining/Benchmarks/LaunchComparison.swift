import Foundation
import Testing
@testable import NOOPTraining

private actor Journal {
    var files: [String: Data] = [:]
    var writes = 0
    func load(_ key: String) -> Data? { files[key] }
    func save(_ key: String, _ data: Data) { files[key] = data; writes += 1 }
}

@MainActor @Test func compareTrainingLaunch() async throws {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let records: [TrainingRecord] = (0..<10_000).map { n in
        let date = start.addingTimeInterval(Double(n) * 3600)
        let id = UUID(uuidString: String(format: "00000000-0000-4000-8000-%012x", n))!
        return TrainingRecord(id: id, title: "Run", sport: "Run", start: date,
                              end: date.addingTimeInterval(1800), meters: 5000, averageBPM: 140)
    }
    var readings: [String: [Double]] = [:]
    for trial in 0...5 {
        let journal = Journal()
        for kind in ["migration", "existing"] {
            let model = TrainingModel()
            model.configure(load: { await journal.load($0) }, save: { await journal.save($0, $1) },
                            publish: { _ in }, complete: { _ in }, legacyWorkouts: { records })
            let cpu = clock()
            let t = ContinuousClock.now
            await model.restore() // launch
            let released = t.duration(to: .now)
            await model.restore()
            let total = t.duration(to: .now)
            let cpuMS = 1000 * Double(clock() - cpu) / Double(CLOCKS_PER_SEC)
            try #require(model.isReady && model.recentWorkoutCount == 10_000 && model.latestID == records.last?.id)
            try #require(await journal.writes == 81)
            try #require(try await model.record(records[0].id) == records[0])
            model.reset()
            if trial > 0 {
                func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
                readings[kind + " host release", default: []].append(ms(released))
                readings[kind + " full restore", default: []].append(ms(total))
                readings[kind + " CPU", default: []].append(cpuMS)
            }
        }
    }
    for key in readings.keys.sorted() { print(key, "median ms", readings[key]!.sorted()[2]) }
}
