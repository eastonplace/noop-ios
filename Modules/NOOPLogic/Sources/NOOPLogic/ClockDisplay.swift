import Foundation

/// Only changes presentation. The calendar, time zone, wake schedules,
/// measurement instants and interchange file formats keep their own rules.
public enum ClockDisplay: String, Codable, CaseIterable, Sendable {
    case system, twelveHour, twentyFourHour

    public static let key = "clockFormatPreference"

    public init(defaults: UserDefaults) {
        self = defaults.string(forKey: Self.key).flatMap(Self.init(rawValue:)) ?? .system
    }

    public func locale(_ base: Locale) -> Locale {
        if self == .system { return base }
        var parts = Locale.Components(locale: base)
        parts.hourCycle = self == .twelveHour ? .oneToTwelve : .zeroToTwentyThree
        return Locale(components: parts)
    }
}

public extension Date.FormatStyle {
    /// Keep regional date order. Some locales render 24-hour midnight as
    /// "0:00" by default. Give clocks a consistent two-digit hour.
    func showingTime(in locale: Locale) -> Self {
        let style = self.locale(locale)
        return locale.hourCycle == .zeroToTwentyThree ? style.hour(.twoDigits(amPM: .omitted)) : style
    }
}
