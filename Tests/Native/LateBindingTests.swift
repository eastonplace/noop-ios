import Foundation
import Testing
@testable import NOOP

@MainActor
struct LateBindingTests {
    @Test func backgroundBeforeStartupOrWhileSwitchingWaitsForFinalBindingOnce() {
        var handoff = BackgroundHandoff()
        let unexpected = handoff.take(ready: true, switching: false, foreground: false)
        handoff.request()
        let premature = handoff.take(ready: false, switching: false, foreground: false)
        handoff.request()
        let previous = handoff.take(ready: true, switching: true, foreground: false)
        let selected = handoff.take(ready: true, switching: false, foreground: false)
        let duplicate = handoff.take(ready: true, switching: false, foreground: false)
        #expect(!unexpected && !premature && !previous && selected && !duplicate)
    }

    @Test func foregroundBeforeBindingCancelsPendingHandoff() {
        var handoff = BackgroundHandoff()
        handoff.request()
        let reopened = handoff.take(ready: true, switching: false, foreground: true)
        let subsequent = handoff.take(ready: true, switching: false, foreground: false)
        #expect(!reopened && !subsequent)
        handoff.request()
        let nextLock = handoff.take(ready: true, switching: false, foreground: false)
        #expect(nextLock)
    }

    @Test func restorationFillsOnlyMissingRequestsOnAnEligibleSource() {
        typealias Job = ApplicationServices.Job
        let valid = BackgroundPlan(quiet: false, isolated: false, enabled: true, ready: true, paired: true,
                                   alarm: Date().addingTimeInterval(3600), historyMinutes: 15)
        let log = LateBindingLog()
        valid.fillMissing([Job.alarm.rawValue, Job.refresh.rawValue], update: log.record)
        valid.fillMissing(Set(Job.allCases.map(\.rawValue)), update: log.record)
        #expect(log.jobs == [.history])
        for blocked in ["quiet", "isolated", "disabled", "cold", "unpaired"] {
            let plan = BackgroundPlan(quiet: blocked == "quiet", isolated: blocked == "isolated",
                                      enabled: blocked != "disabled", ready: blocked != "cold",
                                      paired: blocked != "unpaired", alarm: valid.alarm, historyMinutes: 15)
            plan.fillMissing([], update: log.record)
        }
        #expect(log.jobs == [.history])
    }
}

private final class LateBindingLog: @unchecked Sendable {
    private let lock = NSLock()
    private var events = [ApplicationServices.Job]()
    var jobs: [ApplicationServices.Job] { lock.withLock { events } }
    func record(_ job: ApplicationServices.Job, _ date: Date?) {
        lock.withLock { events.append(job) }
    }
}
