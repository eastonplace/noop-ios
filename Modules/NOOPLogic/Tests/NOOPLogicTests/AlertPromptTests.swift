import Foundation
import Testing
import NOOPLogic

private let noon = Date(timeIntervalSince1970: 1_800_014_400)
private let utc = DayClock(TimeZone(secondsFromGMT: 0)!)

private func eligible(_ prefs: PromptPolicy, _ kind: AlertPrompt, at time: Date = noon, age: Double = 0,
                      quiet: QuietHours = .init(), worn: Bool? = true, pulse: Bool = true,
                      alarm: Date? = nil, ring: Date? = nil) -> Bool {
    prefs.permits(kind, observed: time.addingTimeInterval(-age), now: time, quiet: quiet,
                  worn: worn, pulse: pulse, nextAlarm: alarm, lastRing: ring, clock: utc)
}

@Test func checkInsRequireSeparateConsentFreshEvidenceAndNoAlarm() throws {
    for kind in AlertPrompt.allCases {
        var prefs = PromptPolicy()
        let worn = kind != .removed
        #expect(prefs.empty)
        #expect(!eligible(prefs, kind, worn: worn))
        prefs.set(kind, enabled: true, at: noon.addingTimeInterval(-10))
        #expect(eligible(prefs, kind, worn: worn))
        #expect(!eligible(prefs, kind, age: 11, worn: worn))
        #expect(!eligible(prefs, kind, age: -1, worn: worn))
        #expect(!eligible(prefs, kind, at: noon.addingTimeInterval(60), age: 31, worn: worn))
        #expect(!eligible(prefs, kind, quiet: .init(start: 720, end: 810), worn: worn))
        #expect(!eligible(prefs, kind, worn: worn, alarm: noon.addingTimeInterval(1800)))
        #expect(!eligible(prefs, kind, worn: worn, ring: noon.addingTimeInterval(-1800)))
        prefs.reserve(kind, at: noon)
        prefs.set(kind, enabled: false, at: noon)
        prefs.set(kind, enabled: true, at: noon)
        let archived = try PropertyListEncoder().encode(prefs)
        let restored = try PropertyListDecoder().decode(PromptPolicy.self, from: archived)
        #expect(!eligible(restored, kind, worn: worn))
        #expect(eligible(restored, kind, at: noon.addingTimeInterval(86400), worn: worn) == (kind != .recharge))
        #expect(!kind.message.contains("%"))
    }
}

@Test func contactAndTimeAreSpecificToEachCheckIn() {
    var prefs = PromptPolicy()
    for kind in AlertPrompt.allCases { prefs.set(kind, enabled: true, at: noon.addingTimeInterval(-86400)) }
    #expect(!eligible(prefs, .removed, worn: nil))
    #expect(!eligible(prefs, .removed))
    #expect(eligible(prefs, .removed, worn: false, pulse: false))
    for kind in [AlertPrompt.returned, .movement, .patterns] {
        #expect(!eligible(prefs, kind, pulse: false))
        #expect(!eligible(prefs, kind, worn: false))
    }
    #expect(!eligible(prefs, .movement, worn: nil))
    #expect(!eligible(prefs, .movement, at: noon.addingTimeInterval(-10801)))
    #expect(eligible(prefs, .movement, at: noon.addingTimeInterval(-10800)))
    #expect(!eligible(prefs, .movement, at: noon.addingTimeInterval(18000)))
    #expect(!eligible(prefs, .patterns, at: noon.addingTimeInterval(10800)))
    prefs.reserve(.recharge, at: noon)
    let replay = prefs.rearm(level: 60, at: noon)
    let rebound = prefs.rearm(level: 59, at: noon.addingTimeInterval(1))
    let charge = prefs.rearm(level: 60, at: noon.addingTimeInterval(1))
    #expect(!replay && !rebound && charge)
    #expect(eligible(prefs, .recharge, at: noon.addingTimeInterval(2)))
}

@Test func chargeAheadRequiresRecentSameNativeDischargeWithoutCharging() throws {
    func evidence(_ level: Int, via: String = "event", charging: Bool = false) throws -> BatteryUse {
        let rows = (0...24).map { hour in
            BatteryUse.Reading(source: "A", transport: via, date: noon.addingTimeInterval(Double(-3600 * hour)),
                               percent: Double(level + hour), chargeFlag: charging && hour == 0 ? 1 : 0)
        }
        return try #require(BatteryUse(readings: rows, source: "A", now: noon))
    }
    let ready = try evidence(24)
    #expect(ready.needsChargeSoon(level: 24, at: noon))
    #expect(!ready.needsChargeSoon(level: 23, at: noon))
    #expect(!ready.needsChargeSoon(level: 24, at: noon.addingTimeInterval(1)))
    #expect(try !evidence(25).needsChargeSoon(level: 25, at: noon))
    #expect(try !evidence(15).needsChargeSoon(level: 15, at: noon))
    #expect(try !evidence(20, via: "legacy").needsChargeSoon(level: 20, at: noon))
    #expect(try !evidence(20, charging: true).needsChargeSoon(level: 20, at: noon))
}

@Test func movementRequiresContinuousRecentRealisticVectors() {
    func trace(_ amount: Double) -> [MovementBreak.Sample] {
        (0...540).map { i in
            .init(noon.addingTimeInterval(Double(i - 540) * 5), i.isMultiple(of: 2) ? amount : 0, 0, 1)
        }
    }
    let still = trace(0.005)
    #expect(MovementBreak.supported(still, now: noon))
    #expect(!MovementBreak.supported(trace(0), now: noon))
    #expect(!MovementBreak.supported(trace(0.19), now: noon))
    #expect(!MovementBreak.supported(trace(.nan), now: noon))
    #expect(!MovementBreak.supported(Array(still.dropFirst()), now: noon))
    #expect(!MovementBreak.supported(still, now: noon.addingTimeInterval(121)))
    var gap = still
    gap.removeSubrange(10...15)
    #expect(!MovementBreak.supported(gap, now: noon))
    var duplicate = still
    duplicate.insert(still[30], at: 30)
    #expect(!MovementBreak.supported(duplicate, now: noon))
    var active = still
    active[200...260] = trace(0.2)[200...260]
    #expect(!MovementBreak.supported(active, now: noon))
}

@Test func reconnectAndOffWristTimeCannotCreateMovementOrContactAlerts() {
    var link = AlertContact()
    let start = link.observe(true, pulse: true, at: noon)
    let replay = link.observe(true, pulse: true, at: noon.addingTimeInterval(20))
    #expect(start == nil && replay == nil)
    #expect(!link.sustained(at: noon.addingTimeInterval(2699)))
    #expect(link.sustained(at: noon.addingTimeInterval(2700)))
    let removed = link.observe(false, pulse: false, at: noon.addingTimeInterval(2701))
    let stale = link.observe(true, pulse: true, at: noon)
    #expect(removed?.kind == .removed && stale == nil)
    #expect(!link.sustained(at: noon.addingTimeInterval(5402)))
    let returned = link.observe(true, pulse: true, at: noon.addingTimeInterval(5403))
    #expect(returned?.kind == .returned)
    #expect(!link.sustained(at: noon.addingTimeInterval(5404)))
    link = AlertContact()
    let initial = link.observe(false, pulse: false, at: noon.addingTimeInterval(5405))
    #expect(initial == nil)
}

@Test func reattachmentNeedsAFreshBeatAndUsesOriginalContactTime() {
    var contact = AlertContact()
    func observe(_ worn: Bool, _ seconds: Double, pulse: Bool = false) -> (kind: AlertPrompt, at: Date)? {
        contact.observe(worn, pulse: pulse, at: noon.addingTimeInterval(seconds))
    }
    #expect(observe(true, 0) == nil)
    #expect(observe(false, 1)?.kind == .removed)
    #expect(observe(true, 2) == nil)
    #expect(observe(true, 3) == nil)
    let returned = observe(true, 29, pulse: true)
    #expect(returned?.kind == .returned && returned?.at == noon.addingTimeInterval(2))
    #expect(observe(true, 30, pulse: true) == nil)
    #expect(observe(false, 31)?.kind == .removed)
    #expect(observe(true, 32) == nil)
    #expect(observe(true, 63, pulse: true) == nil)
    #expect(observe(false, 64)?.kind == .removed)
    #expect(observe(true, 65) == nil)
    #expect(observe(false, 66)?.kind == .removed)
    #expect(observe(true, 65, pulse: true) == nil)
    #expect(observe(true, 67) == nil)
    contact = AlertContact()
    #expect(observe(true, 68, pulse: true) == nil)
}
