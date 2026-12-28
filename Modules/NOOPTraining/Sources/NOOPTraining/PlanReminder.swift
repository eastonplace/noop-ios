import Foundation
import NOOPLogic

/// A saved preference does not prove a notification was accepted. Confirm the
/// exact request, including its timestamp and privacy-sensitive message.
public enum PlanReminderState: Equatable, Sendable {
    case off, unavailable, disabled, permission, late, quiet
    case requested(Reminder)
    case scheduled(Date)
}

public extension TrainingPlan {
    func reminderState(using prefs: AlertPreferences, now: Date, clock: DayClock,
                       allowed: Bool = true, upcoming: [Reminder] = []) -> PlanReminderState {
        guard remind, completedID == nil else { return .off }
        guard prefs.enabled.contains(.plan) else { return .disabled }
        guard allowed else { return .permission }
        let time = date.addingTimeInterval(-60 * Double(prefs.planLead))
        guard time > now else { return .late }
        guard !prefs.quiet.contains(clock.minute(time)) else { return .quiet }
        let item = Reminder(id: "plan.\(id)", trigger: .once(time), title: "Workout reminder",
                            message: prefs.showDetails ? title : "Your next workout is coming up.",
                            destination: "noop://plan/\(id)")
        return upcoming.contains(item) ? .scheduled(time) : .requested(item)
    }
}
