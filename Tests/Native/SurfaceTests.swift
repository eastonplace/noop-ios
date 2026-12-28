import Foundation
import NOOPLogic
import NOOPBluetooth
import Testing
@testable import NOOP

struct SurfaceTests {
    @Test func sharingExamplesKeepHiddenDetailsOutOfEveryFace() throws {
        let date = Date()
        let widget = SurfaceExample.widget(at: date, details: false)
        #expect(widget.trace == nil && widget.history == nil && widget.bpm == nil && widget.hrv == nil)
        #expect(widget.coach == nil && widget.resting == nil && widget.measured == nil)
        #expect(widget.recovery != nil && widget.sleep != nil && widget.strain != nil)
        #expect(SurfaceExample.activity(.heart, at: date, details: false, metric: false, display: .system) == nil)
        for kind in [SessionKind.lift, .workout] {
            let face = try #require(SurfaceExample.activity(kind, at: date, details: false,
                                                           metric: true, display: .system))
            #expect(face.trainingTitle == (kind == .lift ? "Lift" : "Workout"))
            #expect(face.trainingSubtitle.isEmpty && face.distance == nil)
            #expect(!face.hasReading && face.state.bpm == nil && face.state.trace == nil)
        }
        let detailed = SurfaceExample.widget(at: date, details: true, highScale: true, display: .twentyFourHour)
        #expect(detailed.highScale && detailed.clockDisplay == .twentyFourHour)
        #expect(detailed.pulse(at: date)?.value == 62 && detailed.history?.count == 14)
    }

    @Test @MainActor func restoredStrapWithSameIDStartsWithNoSharingAndKeepsOldPreferences() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let prefs = Preferences(suite)
        prefs.value.live = LiveChoices(heart: true, workout: true, lift: true, wristCues: true, widgets: true)
        prefs.value.alerts.enabled = [.plan, .target, .morning]
        prefs.value.alerts.showDetails = true
        prefs.value.alarms = [WakeSchedule(minutes: 455, weekdays: [2, 3])]
        prefs.value.phoneBackup = true
        let original = prefs.value
        let initial = prefs.scoped("noop3.receipts.same-strap")
        let library = UUID().uuidString
        prefs.selectLibrary(library)
        #expect(prefs.scoped("noop3.receipts.same-strap") != initial)
        #expect(prefs.value.live == LiveChoices())
        #expect(!prefs.value.autoConnect)
        #expect(prefs.value.alerts.enabled.isEmpty)
        #expect(!prefs.value.alerts.showDetails)
        #expect(prefs.value.phoneBackup && prefs.value.alarms == original.alarms)
        prefs.value.live.lift = true
        let reopened = Preferences(suite)
        #expect(reopened.value == original)
        reopened.selectLibrary(library)
        #expect(reopened.value.live.lift)
        #expect(!reopened.value.live.heart && !reopened.value.live.widgets)
        reopened.selectLibrary(UUID().uuidString)
        #expect(!reopened.value.live.lift)
        reopened.selectLibrary("original")
        #expect(reopened.value == original)
    }

    @Test @MainActor func separateLibraryHasNoInheritedIdentityOrPermissions() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let prior = Preferences(suite)
        prior.value.live = LiveChoices(heart: true, workout: true, widgets: true)
        prior.value.title = "Earlier"
        prior.value.alerts.enabled = Notice.essentials
        prior.value.alarms = [WakeSchedule(minutes: 430)]
        prior.value.phoneBackup = true
        prior.avatar = Data([9, 9])
        let isolated = Preferences(suite, isolated: true)
        isolated.selectLibrary("original")
        #expect(isolated.value.title.isEmpty)
        #expect(!isolated.value.autoConnect && !isolated.value.phoneBackup)
        #expect(isolated.value.alarms.isEmpty && isolated.value.alerts.enabled.isEmpty)
        #expect(isolated.value.live == LiveChoices())
        #expect(isolated.avatar == nil)
        #expect(isolated.changelogKey != prior.changelogKey)
        isolated.avatar = Data([1, 2])
        isolated.value.title = "New history"
        #expect(Preferences(suite, isolated: true).value.title == "New history")
        #expect(Preferences(suite).value == prior.value)
        #expect(Preferences(suite).avatar == prior.avatar)
    }

    @Test @MainActor func restoredPhotosAndConnectionConsentAreIndependent() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let prefs = Preferences(suite)
        prefs.avatar = Data([1])
        prefs.value.autoConnect = false
        prefs.selectLibrary("restored")
        #expect(prefs.avatar == nil && prefs.portrait == nil)
        prefs.avatar = Data([2])
        prefs.selectLibrary("original")
        #expect(prefs.avatar == Data([1]))
        prefs.selectLibrary("restored")
        #expect(prefs.avatar == Data([2]))
        prefs.avatar = nil
        let fresh = Preferences(suite)
        #expect(fresh.avatar == Data([1]))
        fresh.selectLibrary("restored")
        #expect(fresh.avatar == nil && fresh.portrait == nil && !fresh.value.autoConnect)
    }

    @Test @MainActor func damagedPreferencesNeverReactivateDisconnectedWHOOP() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let key = "noop3.preferences.v1"
        let settings = Preferences(suite)
        settings.value.autoConnect = false
        settings.value.title = "Original"
        let record = try #require(suite.data(forKey: key))
        var parts = try #require(PropertyListSerialization.propertyList(from: record, format: nil) as? [String: Any])
        parts.removeValue(forKey: "autoConnect")
        suite.set(try PropertyListSerialization.data(fromPropertyList: parts, format: .binary, options: 0), forKey: key)
        let incomplete = Preferences(suite)
        #expect(!incomplete.value.autoConnect && incomplete.value.title == "Original")
        suite.set(Data([0]), forKey: key)
        #expect(!Preferences(suite).value.autoConnect)
        suite.set("unexpected", forKey: key)
        #expect(!Preferences(suite).value.autoConnect)
        suite.set(Data([0]), forKey: key + ".library.restored")
        settings.selectLibrary("restored")
        #expect(!settings.value.autoConnect && settings.saveFailed)
    }

    @Test @MainActor func timeFormatPersistsWithoutChangingAlarmSchedulesOrPermissions() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        let prefs = Preferences(suite)
        prefs.value.alarms = [WakeSchedule(minutes: 435, weekdays: [2, 3, 4, 5, 6])]
        let before = prefs.value
        #expect(prefs.clockDisplay == .system)
        prefs.clockDisplay = .twentyFourHour
        let reopened = Preferences(suite)
        #expect(reopened.clockDisplay == .twentyFourHour)
        #expect(reopened.value == before)
        reopened.clockDisplay = .twelveHour
        reopened.selectLibrary("other")
        #expect(reopened.clockDisplay == .twelveHour && reopened.value.alarms == before.alarms)
        #expect(Preferences(suite).value == before)
    }

    @Test func aSourceChangeCannotCancelThePhoneWakeBackup() {
        #expect(!Alerts.removableOnSwitch("noop3.schedule.wake.2.390"))
        #expect(!Alerts.removableOnSwitch("smart-alarm-wake-backup.2"))
        #expect(!Alerts.removableOnSwitch("unrelated"))
        #expect(Alerts.removableOnSwitch("noop3.event.workout.id"))
        #expect(Alerts.removableOnSwitch("noop3.schedule.plan.123"))
        #expect(Alerts.removableOnSwitch("noop.notifications.old"))
    }

    @Test @MainActor func missingPropertyDoesNotResetExistingPreferences() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        var state = Personalization()
        state.title = "Morgan"
        state.weight = 78
        state.units = DisplayUnits(metric: true, fahrenheit: false, strain100: true)
        state.live.lift = true
        state.alerts.enabled = [.windDown]
        let data = try PropertyListEncoder().encode(state)
        var plist = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        var live = try #require(plist["live"] as? [String: Any])
        live["widgets"] = nil
        plist["live"] = live
        plist["showCoach"] = nil
        suite.set(try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0),
                  forKey: "noop3.preferences.v1")
        let read = Preferences(suite)
        #expect(read.value == state)
        #expect(!read.saveFailed)
        #expect(!read.value.live.widgets)
    }

    @Test @MainActor func damagedPreferencesCannotResurrectRetiredPermissions() throws {
        let name = "NOOP.test.\(UUID())"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        suite.set("notify", forKey: "notifications.v1.mode.workoutSummary")
        suite.set(Data([5, 6, 7]), forKey: "noop3.preferences.v1")
        let prefs = Preferences(suite)
        #expect(prefs.saveFailed)
        #expect(prefs.value.alerts.enabled.isEmpty)
        #expect(prefs.value.live == LiveChoices())
        #expect(suite.data(forKey: "noop3.preferences.v1") == Data([5, 6, 7]))
    }

    @Test func accessoryDoesNotImplyOldHeartRateIsLiveOrShareTheChat() throws {
        let now = Date()
        func snapshot(_ bpm: Int? = nil, strain: Double = 12.6, available: Bool = true) -> Glance {
            Glance(day: DayClock().key(now), updated: now, recovery: available ? 84 : nil, strain: strain, sleep: 92,
                   target: available ? 14.8 : nil, stress: 1.1, bpm: bpm, measured: bpm == nil ? nil : now,
                   battery: 60, highScale: false)
        }
        var current = snapshot(80)
        #expect(current.pulse(at: now)?.value == 80)
        #expect(current.pulse(at: now.addingTimeInterval(901)) == nil)
        #expect(current.pulse(at: now.addingTimeInterval(-10)) == nil)
        #expect(current.brief?.contains("12") == true)
        current = snapshot()
        current.trace = [SignalPoint(now.addingTimeInterval(-340), 75)]
        #expect(current.pulse(at: now)?.value == 75)
        #expect(current.pulse(at: now.addingTimeInterval(900)) == nil)
        current = snapshot(strain: 16)
        #expect(current.brief?.contains("reached") == true)
        current = snapshot(available: false)
        #expect(current.brief == nil)
        #expect(try PropertyListDecoder().decode(Glance.self, from: PropertyListEncoder().encode(current)) == current)
    }

    @Test @MainActor func aLateReadingAfterOffWristCannotBringBackALiveNumber() throws {
        let id = UUID()
        let clock = Date()
        let feed = HeartFeed()
        func sample(at seconds: Double, worn: Bool?, transport: StrapSample.Transport = .realtime) throws -> StrapSample {
            let raw = StrapSample(deviceID: id, family: .whoop4, transport: transport, date: clock.addingTimeInterval(seconds))
            let data = try JSONEncoder().encode(raw)
            var fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            fields["worn"] = worn
            fields["bpm"] = transport == .event ? nil : 73
            return try JSONDecoder().decode(StrapSample.self, from: JSONSerialization.data(withJSONObject: fields))
        }
        #expect(feed.record(try sample(at: -10, worn: true), now: clock))
        #expect(!feed.record(try sample(at: -3, worn: false), now: clock))
        #expect(!feed.record(try sample(at: -5, worn: true), now: clock))
        #expect(!feed.record(try sample(at: -3, worn: true), now: clock))
        #expect(!feed.record(try sample(at: -1, worn: true, transport: .historical), now: clock))
        #expect(feed.bpm(at: clock) == nil)
        #expect(feed.record(try sample(at: 0, worn: true), now: clock))
        #expect(feed.bpm(at: clock) == 73)
        #expect(feed.bpm(at: clock.addingTimeInterval(21)) == nil)
        feed.clear()
        #expect(feed.record(try sample(at: -12, worn: true), now: clock))
        #expect(feed.record(try sample(at: -6.4, worn: nil), now: clock))
        #expect(!feed.record(try sample(at: -7, worn: false, transport: .event), now: clock))
        #expect(feed.worn == false && feed.bpm(at: clock) == nil && feed.recent.isEmpty)
        #expect(!feed.record(try sample(at: -4, worn: nil), now: clock))
        #expect(!feed.record(try sample(at: -8, worn: true, transport: .event), now: clock))
        #expect(feed.worn == false)
        #expect(!feed.record(try sample(at: -5, worn: true, transport: .event), now: clock))
        #expect(feed.worn == true && feed.bpm(at: clock) == nil)
        #expect(!feed.record(try sample(at: -6, worn: nil), now: clock))
        #expect(feed.record(try sample(at: -1, worn: nil), now: clock))
        #expect(!feed.record(try sample(at: -3, worn: nil), now: clock))
        #expect(feed.last?.at == clock.addingTimeInterval(-1))
    }
}
