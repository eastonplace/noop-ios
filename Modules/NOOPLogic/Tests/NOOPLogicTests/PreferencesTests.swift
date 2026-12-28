import Foundation
import Testing
@testable import NOOPLogic

struct PreferencesTests {
    @Test func freshDefaultsNeverInferConsentAndV2ImportsExplicitChoices() throws {
        let name = "Test-\(UUID())"
        let domain = try #require(UserDefaults(suiteName: name))
        defer { domain.removePersistentDomain(forName: name) }
        let empty = Personalization.previous(in: domain)
        #expect(empty.alerts.enabled.isEmpty)
        #expect(empty.live == LiveChoices())
        #expect(empty.alarms.isEmpty && !empty.phoneBackup)
        domain.set(true, forKey: "liveActivity.enabled")
        let legacy = Personalization.previous(in: domain)
        #expect(legacy.live == LiveChoices(heart: true))
        #expect(!legacy.live.widgetVitals)
        domain.set(78.75, forKey: "profile.weightKg")
        domain.set("notify", forKey: "notifications.v1.mode.workoutSummary")
        domain.set("inApp", forKey: "notifications.v1.mode.strainTarget")
        domain.set("hundred", forKey: "effort.scale")
        domain.set(true, forKey: "behavior.smartAlarmEnabled")
        domain.set(450, forKey: "behavior.smartAlarmMinutes")
        domain.set([0, 2, 3, 8], forKey: "behavior.smartAlarmWeekdays")
        let transferred = Personalization.previous(in: domain)
        #expect(transferred.alerts.enabled == [.workout])
        #expect(transferred.weight == 78.75)
        #expect(transferred.units.value(10.5, .strain) == "50")
        #expect(transferred.alarms.first?.weekdays == [2, 3])
        #expect(transferred.phoneBackup)
        domain.set(Data("[]".utf8), forKey: "behavior.wakeAlarms.v1")
        #expect(Personalization.previous(in: domain).alarms.isEmpty)
        let copy = try PropertyListEncoder().encode(transferred)
        #expect(try PropertyListDecoder().decode(Personalization.self, from: copy) == transferred)
    }

    @Test func duplicateBackupsCoalesceAndWindDownRespectsQuietTime() throws {
        let clock = DayClock(.gmt)
        let now = try #require(clock.start("2026-12-27"))
        var tune = Personalization()
        tune.alarms = [WakeSchedule(minutes: 420), WakeSchedule(minutes: 420, weekdays: [2, 3]),
                       WakeSchedule(minutes: 440, weekdays: [4, 5]), WakeSchedule(enabled: false, minutes: 260)]
        #expect(Schedule.backup(tune.alarms).count == 3)
        tune.alerts.enabled = [.windDown, .journal, .weekly]
        let requests = Schedule.routine(tune, now: now, clock: clock, need: 480, journalDone: true)
        #expect(requests.contains(where: { $0.id == "wind.2026-12-28" }))
        #expect(!requests.contains(where: { $0.id == "journal.2026-12-27" }))
        var seen = Set<String>()
        for request in requests {
            #expect(seen.insert(request.id).inserted)
            guard case .once(let date) = request.trigger else { Issue.record("Expected a one-shot reminder"); return }
            #expect(date > now)
            #expect(!tune.alerts.quiet.contains(clock.minute(date)))
            #expect(URL(string: request.destination).flatMap(ExternalRoute.init(url:)) != nil)
        }
    }

    @Test func liveHeartDoesNotOutliveItsReadingAndRestIsNotRateLimited() throws {
        let now = Date()
        let old = LiveStatus(title: "Heart rate", asOf: now, bpm: 55, measuredAt: now.addingTimeInterval(-21))
        #expect(old.bpm == nil && old.measuredAt == nil)
        let state = LiveStatus(title: "Heart rate", asOf: now, bpm: 71, measuredAt: now)
        let similar = LiveStatus(title: "Heart rate", asOf: now.addingTimeInterval(4), bpm: 72, measuredAt: now)
        #expect(!similar.shouldReplace(state, kind: .heart))
        #expect(state.stale == now.addingTimeInterval(21))
        var paused = similar
        paused.paused = true
        #expect(paused.shouldReplace(state, kind: .lift))
        #expect(paused.controlKey != state.controlKey)
        var rest = similar
        rest.restUntil = now.addingTimeInterval(30)
        #expect(rest.shouldReplace(state, kind: .lift))
        #expect(rest.controlKey != state.controlKey)
        #expect(try JSONEncoder().encode(rest).count < 1024)
        var resume = state
        resume.controlToken = "active.9"
        var next = resume
        next.controlToken = "active.11"
        #expect(next.controlKey != resume.controlKey)
        #expect(next.shouldReplace(resume, kind: .lift))
        #expect(try JSONDecoder().decode(LiveStatus.self, from: JSONEncoder().encode(next)) == next)
    }

    @Test func temperatureIsADifferenceAndNoWeightRoundTripIsLost() {
        let us = DisplayUnits()
        #expect(us.converted(1, .temperature) == 1.8)
        #expect(abs(us.converted(78, .weight)/2.20462262185 - 78) < 0.0001)
        #expect(us.value(nil, .strain) == "—")
        #expect(us.value(.nan, .temperature) == "—")
        #expect(us.value(397, .sleepMinutes, units: true) == "6h 37m")
    }

    @Test func manualSyncCountsOnlyDistinctVerifiedProgressAndNeverInventsATotal() {
        let now = Date()
        let id = UUID(), transfer = UUID()
        var sync = ManualSync(device: id, started: now)
        #expect(!LiveChoices().sync)
        #expect(sync.status(at: now)?.detail == "Reading history")
        let otherDevice = sync.committed(device: UUID(), transfer: transfer, blocks: 1, samples: 128, at: now)
        #expect(!otherDevice)
        #expect(sync.blocks == 0)
        let first = sync.committed(device: id, transfer: transfer, blocks: 1, samples: 128, at: now)
        #expect(first)
        let duplicate = sync.committed(device: id, transfer: transfer, blocks: 1, samples: 256, at: now)
        #expect(!duplicate)
        #expect(sync.samples == 128)
        let otherBatch = sync.committed(device: id, transfer: UUID(), blocks: 3, samples: 512, at: now)
        #expect(!otherBatch)
        #expect(sync.blocks == 1)
        let withinWindow = sync.committed(device: id, transfer: transfer, blocks: 2, samples: 256, at: now.addingTimeInterval(1))
        #expect(!withinWindow)
        #expect(sync.blocks == 2)
        let afterWindow = sync.committed(device: id, transfer: transfer, blocks: 3, samples: 512, at: now.addingTimeInterval(5))
        #expect(afterWindow)
        let state = sync.status(at: now.addingTimeInterval(65))
        #expect(state?.detail == "3 blocks saved")
        #expect(state?.expires(for: .sync) == now.addingTimeInterval(80))
        #expect(state?.timerOrigin == now)
        #expect(sync.status(at: now.addingTimeInterval(80)) == nil)
    }
}
