#if targetEnvironment(simulator)
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

@MainActor
struct ZoneCueTests {
    @Test func zoneCuesRequirePerStrapLibraryOptIn() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "ZoneCues.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let prefs = Preferences(defaults)
        prefs.value.live.wristCues = true
        let first = UUID(), second = UUID(), cues = ZoneCues()
        let store = try HealthStore.openSelected(under: root)
        let a = Source(id: "one", model: "WHOOP 4", peripheralID: first)
        let b = Source(id: "two", model: "WHOOP 5", peripheralID: second)
        let original = try await SourceSession.activate(a, in: store)
        cues.bind(original, preferences: prefs, testing: false)
        #expect(cues.enabled.isEmpty)
        cues.select(.recovery, on: true, device: first)
        #expect(cues.enabled == [.recovery])
        let next = try await SourceSession.activate(b, in: store)
        cues.bind(next, preferences: prefs, testing: false)
        cues.select(.top, on: true, device: first)
        #expect(cues.enabled.isEmpty)
        let back = try await SourceSession.activate(a, in: store)
        cues.bind(back, preferences: prefs, testing: false)
        #expect(cues.enabled == [.recovery])
        cues.bind(back, preferences: prefs, testing: true)
        #expect(cues.enabled.isEmpty && cues.device == nil)
        prefs.selectLibrary(UUID().uuidString)
        cues.bind(back, preferences: prefs, testing: false)
        #expect(cues.enabled.isEmpty)
        await store.close()
    }
}
#endif
