import Foundation
import Testing
@testable import NOOPTraining

@MainActor @Test func workoutZoneRequiresAcceptedSignalAndOriginalMaximum() async throws {
    let model = TrainingModel()
    let disk = Fixture()
    disk.connect(model)
    await model.restore()
    let start = Date.now.addingTimeInterval(-120)
    #expect(model.recordedZone(at: start) == nil)
    model.setProfile(maxHR: 200, metric: true)
    await model.start(TrainingLaunch(gps: false), at: start)
    let id = try #require(model.live?.id)
    model.setProfile(maxHR: 170, metric: true)
    for (n, bpm) in [119, 120, 179, 180].enumerated() {
        let date = start.addingTimeInterval(Double(n + 1))
        model.ingest(bpm: bpm, at: date)
        let reading = try #require(model.recordedZone(at: date))
        #expect(reading.zone == [1, 2, 4, 5][n])
        #expect(reading.workout == id && reading.segment == start)
        #expect(model.recordedZone(at: date.addingTimeInterval(-1)) == nil)
    }
    model.apply(.pause, id: id, at: start.addingTimeInterval(6))
    #expect(model.recordedZone(at: start.addingTimeInterval(4)) == nil)
    let resume = start.addingTimeInterval(10)
    model.apply(.resume, id: id, at: resume)
    model.ingest(bpm: 180, at: resume)
    #expect(model.recordedZone(at: resume)?.segment == resume)
    await model.flush()
    model.reset()
    #expect(model.recordedZone(at: resume) == nil)
}
