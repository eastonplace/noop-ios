import Foundation
import Testing
@testable import NOOPLogic

struct ClockDisplayTests {
    @Test func preservesRegionalFormattingAndRespectsExplicitPreference() throws {
        let zone = try #require(TimeZone(secondsFromGMT: 0))
        let moment = Date(timeIntervalSince1970: 15 * 3600 + 6 * 60)
        for base in [Locale(identifier: "en_US"), Locale(identifier: "en_GB"), Locale(identifier: "de_DE")] {
            #expect(ClockDisplay.system.locale(base) == base)
            let short = ClockDisplay.twelveHour.locale(base)
            let long = ClockDisplay.twentyFourHour.locale(base)
            #expect(short.region == base.region && long.region == base.region)
            #expect(short.language == base.language && long.language == base.language)
            #expect(short.hourCycle == .oneToTwelve && long.hourCycle == .zeroToTwentyThree)
            let style = Date.FormatStyle(date: .omitted, time: .shortened, timeZone: zone)
            #expect(moment.formatted(style.showingTime(in: short)).contains("3:06"))
            #expect(moment.formatted(style.showingTime(in: long)).contains("15:06"))
            #expect(Date(timeIntervalSince1970: 0).formatted(style.showingTime(in: long)).contains("00:00"))
        }
    }

    @Test func legacyAndUnknownPreferences() throws {
        let name = "test.clock." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(ClockDisplay(defaults: defaults) == .system)
        defaults.set("twelveHour", forKey: "clockFormatPreference")
        #expect(ClockDisplay(defaults: defaults) == .twelveHour)
        defaults.set("twentyFourHour", forKey: "clockFormatPreference")
        #expect(ClockDisplay(defaults: defaults) == .twentyFourHour)
        defaults.set("somethingElse", forKey: "clockFormatPreference")
        #expect(ClockDisplay(defaults: defaults) == .system)
    }
}
