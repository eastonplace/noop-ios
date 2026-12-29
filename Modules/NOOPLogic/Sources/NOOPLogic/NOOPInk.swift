#if os(iOS)
import SwiftUI

/// Shared visual roles for the app and feature modules. Keep these independent
/// of day, library and session state so a color lookup never observes a model.
public enum NOOPInk {
    public static let canvas = Color.black
    public static let text = Color.white
    public static let panel = rgb(0x121214)
    public static let raised = rgb(0x222326)
    public static let secondary = rgb(0xB4B6BA)
    public static let quiet = rgb(0x909398)
    public static let track = rgb(0x333538)
    public static let comparison = rgb(0x85898F)
    public static let rule = Color.white.opacity(0.15)
    public static let strain = rgb(0x009EFE)
    public static let pulse = rgb(0xFF4057)
    public static let night = rgb(0xA8BCD1)
    public static let caution = rgb(0xEEA943)
    public static let high = rgb(0x20D54A)
    public static let moderate = rgb(0xFFDE0A)
    public static let low = rgb(0xFF2342)

    public static func recovery(_ score: Double?) -> Color {
        switch RecoveryBand(score) {
        case .low: low
        case .moderate: moderate
        case .high: high
        case nil: quiet
        }
    }

    private static func rgb(_ hex: UInt32) -> Color {
        Color(.sRGB, red: Double(hex >> 16) / 255,
              green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
}
#endif
