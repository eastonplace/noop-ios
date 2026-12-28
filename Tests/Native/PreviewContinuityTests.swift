#if targetEnvironment(simulator)
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

struct PreviewContinuityTests {
    @MainActor @Test func powerPreviewRestoresOlderBatteryAtRelaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let source = try await SourceSession.activate(Source(id: "local", model: "WHOOP"), in: store)
        let stamp = Date().addingTimeInterval(-600)
        let wrist = Wrist()
        wrist.bind(source, launch: Launch(testRoot: root, testFixture: "power"), connect: false) { _ in
            Issue.record("A simulator example must not emit Bluetooth events")
        }
        wrist.cachedBattery([SensorSample(.battery, at: stamp, value: 47, transport: "event")])
        #expect(wrist.battery == 47)
        #expect(wrist.batteryAt == stamp)
        await store.close()
    }

    @Test func reopeningInteractivePreviewAppendsMissingMinutesAndKeepsEarlierDays() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let source = try await SourceSession.activate(Source(id: "local", model: "WHOOP"), in: store)
        let clock = DayClock(.gmt)
        let date = try #require(clock.start("2026-12-27"))
        let noon = date.addingTimeInterval(12 * 3600)
        let tomorrow = clock.shifted(date, by: 1)
        try await SampleData.prepare(source, clock: clock, state: "planned", now: noon)
        let previous = try await store.days(from: "2026-12-26", through: "2026-12-27", source: source.id)
        let lower = clock.shifted(date, by: -31)
        let runs = try await store.workouts(from: lower, to: tomorrow, source: source.id)
        #expect(previous.count == 2 && !runs.isEmpty)
        for _ in 0..<2 {
            try await SampleData.prepare(source, clock: clock, state: "planned", now: noon.addingTimeInterval(182))
        }
        let segment = try await store.samples(.heartRate, from: noon, to: tomorrow, source: source.id)
        #expect(segment.map(\.timestamp) == [0, 60, 120, 180].map { noon.addingTimeInterval($0) })
        try await SampleData.prepare(source, clock: clock, state: "planned", now: tomorrow.addingTimeInterval(180))
        let latest = try await store.latestSamples(.heartRate, source: source.id)
        #expect(latest.first?.timestamp == tomorrow.addingTimeInterval(120))
        #expect(try await store.days(from: "2026-12-26", through: "2026-12-27", source: source.id) == previous)
        #expect(try await store.workouts(from: lower, to: tomorrow, source: source.id) == runs)
        await store.close()
    }
}
#endif
