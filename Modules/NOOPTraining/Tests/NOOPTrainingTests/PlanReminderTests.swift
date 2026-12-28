import Foundation
import NOOPLogic
import Testing
@testable import NOOPTraining

struct PlanReminderTests {
    let clock = DayClock(.gmt)
    let midnight = Date(timeIntervalSince1970: 1_735_689_600)
    func at(_ minute: Int) -> Date { midnight.addingTimeInterval(Double(minute * 60)) }
    func workout(_ minute: Int, remind: Bool = true) -> TrainingPlan {
        TrainingPlan(date: at(minute), title: "Private run", remind: remind, sport: "Running")
    }

    @MainActor @Test func resettingHistoryDropsThePreviousReminderLookup() throws {
        let defaults = try #require(UserDefaults(suiteName: "reminders-" + UUID().uuidString))
        let model = TrainingModel(legacyDefaults: defaults)
        let plan = workout(600)
        #expect(model.reminderState(plan) == .unavailable)
        model.configure(load: { _ in nil }, save: { _, _ in }, publish: { _ in }, complete: { _ in },
                        reminderState: { .scheduled($0.date) })
        #expect(model.reminderState(plan) == .scheduled(plan.date))
        model.reset()
        #expect(model.reminderState(plan) == .unavailable)
    }

    @Test func preferenceAndAuthorizationAreIndependent() {
        let plan = workout(600)
        let prefs = AlertPreferences(enabled: [.plan])
        #expect(plan.reminderState(using: .init(), now: midnight, clock: clock) == .disabled)
        #expect(plan.reminderState(using: prefs, now: midnight, clock: clock, allowed: false) == .permission)
        #expect(workout(600, remind: false).reminderState(using: prefs, now: midnight, clock: clock) == .off)
        var finished = plan
        finished.completedID = UUID()
        #expect(finished.reminderState(using: prefs, now: midnight, clock: clock) == .off)
    }

    @Test func leadTimeUsesTriggerAcrossQuietHoursAndMidnight() {
        var prefs = AlertPreferences(enabled: [.plan], planLead: 30)
        func state(_ start: Int, _ now: Int) -> PlanReminderState {
            workout(start).reminderState(using: prefs, now: at(now), clock: clock)
        }
        #expect(state(509, 420) == .quiet)
        #expect(state(1290, 600) == .quiet)
        #expect(state(15, -120) == .quiet)
        #expect(state(510, 480) == .late)
        #expect(state(510, 481) == .late)
        guard case .requested(let item) = state(510, 479) else { Issue.record("08:00 should be eligible"); return }
        #expect(item.trigger == .once(at(480)))
        prefs.quiet.enabled = false
        guard case .requested(let prior) = state(15, -120) else { Issue.record("Missing previous evening"); return }
        #expect(prior.trigger == .once(at(-15)))
    }

    @Test func bellRequiresCurrentMatchingRequestAndExpiresAtFireTime() {
        let plan = workout(600)
        var prefs = AlertPreferences(enabled: [.plan], planLead: 0)
        guard case .requested(let item) = plan.reminderState(using: prefs, now: midnight, clock: clock)
        else { Issue.record("Expected an unconfirmed request"); return }
        #expect(!item.message.contains(plan.title))
        #expect(item.destination == "noop://plan/\(plan.id)")
        func state(_ plan: TrainingPlan, now: Date) -> PlanReminderState {
            plan.reminderState(using: prefs, now: now, clock: clock, upcoming: [item])
        }
        #expect(state(plan, now: at(599)) == .scheduled(at(600)))
        #expect(state(plan, now: at(600)) == .late)
        #expect(state(workout(600), now: midnight) != .scheduled(at(600)))
        prefs.planLead = 10
        #expect(state(plan, now: midnight) != .scheduled(at(590)))
        prefs.planLead = 0
        prefs.showDetails = true
        guard case .requested(let next) = state(plan, now: midnight)
        else { Issue.record("A changed body needs fresh confirmation"); return }
        #expect(next.message == plan.title)
    }
}
