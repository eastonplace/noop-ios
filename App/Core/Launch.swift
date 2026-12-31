import Foundation
import NOOPLogic
import NOOPStorage
import NOOPPipeline

/// QA data and command routes exist only in a simulator. Never attach a test store to a real source.
struct Launch: Sendable {
    let root: URL
    let fixture: String?
    let page: String?
    let route: String?
    let reset: Bool
    let quiet: Bool
    var demo: Bool { fixture != nil }
    var previewLive: Bool {
        #if targetEnvironment(simulator)
        fixture == "activity" && CommandLine.arguments.contains("--live-qa")
        #else
        false
        #endif
    }

    var previewSync: Bool {
        #if targetEnvironment(simulator)
        previewLive && CommandLine.arguments.contains("--sync-qa")
        #else
        false
        #endif
    }

    #if targetEnvironment(simulator)
    init(testRoot: URL, testFixture: String) {
        root = testRoot
        fixture = testFixture
        page = nil
        route = nil
        reset = false
        quiet = true
    }
    #endif

    init() {
        let directory = URL.applicationSupportDirectory
        #if targetEnvironment(simulator)
        let args = CommandLine.arguments
        func arg(_ key: String) -> String? {
            guard let n = args.firstIndex(of: key), args.indices.contains(n+1) else { return nil }
            return args[n+1]
        }
        let state = arg("--demo-state")
        let sample = args.contains("--demo-seed") && !args.contains("--reference-store")
        let name = state.flatMap { ["empty", "partial", "offline", "calibrating", "onboarding", "missed", "nap", "signals", "motion", "activity", "histories", "strava", "strava-on", "power", "charging", "attached", "planned", "run", "live-run", "hybrid", "studio"].contains($0) ? $0 : nil } ?? "normal"
        self.fixture = sample ? name : nil
        self.root = args.contains("--reference-store") ? directory.appending(path: "Reference204")
            : sample ? directory.appending(path: "Simulator-\(name)") : directory
        self.page = arg("--demo-tab")
        self.route = arg("--demo-screen")
        self.reset = sample && args.contains("--demo-reset")
        self.quiet = args.contains("--noop-qa") || args.contains("--demo-seed")
        #else
        self.root = directory
        self.fixture = nil
        self.page = nil
        self.route = nil
        self.reset = false
        self.quiet = false
        #endif
    }

    @MainActor func settings() -> Preferences {
        #if targetEnvironment(simulator)
        if let fixture {
            let suiteName = "NOOP3.fixture.\(fixture)"
            if let suite = UserDefaults(suiteName: suiteName) {
                if reset { suite.removePersistentDomain(forName: suiteName) }
                let settings = Preferences(suite)
                if !suite.bool(forKey: "seeded") {
                    settings.value.onboardingComplete = fixture != "onboarding"
                    settings.value.title = "Jordan"
                    settings.value.age = 29
                    settings.value.weight = 73
                    settings.value.height = 178
                    settings.value.hrMax = 191
                    if fixture == "run" {
                        settings.value.sex = "male"
                        settings.value.waist = 85
                    }
                    settings.value.alarms = [WakeSchedule(minutes: 435, weekdays: [2, 3, 4, 5, 6])]
                    suite.set(true, forKey: "seeded")
                    suite.set(AppChangelog.currentVersion, forKey: "noop.lastSeenChangelogVersion")
                }
                // Carry the earlier demo library forward without erasing plans
                // or an explicit choice of readings in Customize Today.
                if fixture == "planned" && !suite.bool(forKey: "pinnedReadings") {
                    if settings.value.tiles == [.hrv, .restingHR, .stress, .steps, .respiratoryRate, .energy] {
                        settings.value.tiles = Personalization.defaultTiles
                    }
                    suite.set(true, forKey: "pinnedReadings")
                }
                if previewLive {
                    settings.value.live = LiveChoices(heart: !previewSync, workout: true, lift: true, sync: previewSync)
                }
                return settings
            }
        }
        #endif
        // A protected or inconsistent directory must never resurrect prior grants.
        let isolated = (try? HealthStore.isolatedLibraryExists(under: root)) ?? true
        return Preferences(.standard, isolated: isolated)
    }

    func open(clock: DayClock) async throws -> SourceSession {
        #if targetEnvironment(simulator)
        if reset && root.lastPathComponent.hasPrefix("Simulator-") && FileManager.default.fileExists(atPath: root.path) {
            try FileManager.default.removeItem(at: root)
        }
        #endif
        let store = try await StoreLocation.open(under: root)
        let bound: SourceSession
        if let current = try await SourceSession.current(in: store) { bound = current }
        else {
            let sources = try await store.sources()
            let id = sources.contains(where: { $0.id == "local" }) ? UUID().uuidString : "local"
            var source = Source(id: id, model: "WHOOP")
            #if targetEnvironment(simulator)
            if fixture == "missed" || fixture == "motion" || fixture == "nap" || fixture == "power" { source.peripheralID = UUID() }
            if fixture == "charging" || fixture == "attached" {
                source = Source(id: id, model: "WHOOP MG", peripheralID: UUID())
            }
            if fixture == "histories" {
                let old = Source(id: "past", model: "WHOOP 4.0", nickname: "Previous WHOOP")
                let prior = try await SourceSession.activate(old, in: store)
                let point = SensorSample(.heartRate, at: clock.shifted(.now, by: -15), value: 70, transport: "simulator")
                _ = try await store.ingest(SensorBatch(id: "prior", samples: [point]), for: prior.token)
                source = Source(id: "current", model: "WHOOP 5.0", peripheralID: UUID())
            }
            #endif
            bound = try await SourceSession.activate(source, in: store)
        }
        #if targetEnvironment(simulator)
        if let fixture { try await SampleData.prepare(bound, clock: clock, state: fixture) }
        #endif
        return bound
    }
}
