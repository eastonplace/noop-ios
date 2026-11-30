import Foundation

/// Exact WHOOP 4 broadcast payloads. Disable remains available after the saved preference turns off.
public enum Whoop4BroadcastHR {
    public static func payload(enabled: Bool) -> [UInt8] { [enabled ? 1 : 0] }

    public static func allowsWrite(payload: [UInt8], enabledInPreferences: Bool) -> Bool {
        payload == [0] || (payload == [1] && enabledInPreferences)
    }
}
