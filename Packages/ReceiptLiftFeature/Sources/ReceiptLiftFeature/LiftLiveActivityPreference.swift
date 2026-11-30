import Foundation

/// Controls the Lift banner only. Session recording, rest alerts, and saved sets do not read this key.
public enum LiftLiveActivityPreference {
    public static let defaultsKey = "liveActivity.lift.enabled"

    public static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: defaultsKey) == nil || defaults.bool(forKey: defaultsKey)
    }
}
