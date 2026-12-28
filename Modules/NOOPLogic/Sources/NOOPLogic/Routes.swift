import Foundation

/// External routes may open a screen. They never initiate a recording or mutate health data.
public enum ExternalRoute: Equatable, Sendable {
    case today(String?), train, workout(UUID), plan(UUID), sleep, alarms, trends(Measure?)
    case device, alerts, widgets, journal(String?), coach, heart, active, breathe, beginWorkout

    public init?(url: URL) {
        guard url.scheme == "noop", url.user == nil, url.password == nil, url.port == nil,
              url.query == nil, url.fragment == nil,
              let host = url.host, url.path.utf8.count < 100 else { return nil }
        let path = url.path.split(separator: "/").map(String.init)
        guard path.count <= 1 else { return nil }
        let arg = path.first
        switch host {
        case "today", "journal":
            if let arg, DayClock().start(arg) == nil { return nil }
            self = host == "today" ? .today(arg) : .journal(arg)
        case "workout", "plan":
            guard let arg, let id = UUID(uuidString: arg) else { return nil }
            self = host == "workout" ? .workout(id) : .plan(id)
        case "trends":
            if let arg {
                guard let measure = Measure(rawValue: arg) else { return nil }
                self = .trends(measure)
            } else { self = .trends(nil) }
        default:
            guard arg == nil else { return nil }
            switch host {
            case "breathe": self = .breathe
            case "start-workout": self = .beginWorkout
            case "train": self = .train
            case "sleep": self = .sleep
            case "alarm", "alarms": self = .alarms
            case "device", "devices": self = .device
            case "notifications", "alerts": self = .alerts
            case "widgets": self = .widgets
            case "coach": self = .coach
            case "heart", "live": self = .heart
            case "active", "lift": self = .active
            default: return nil
            }
        }
    }
}
