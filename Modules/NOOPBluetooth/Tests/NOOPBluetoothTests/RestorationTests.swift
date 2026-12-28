import Testing
@testable import NOOPBluetooth

struct RestorationTests {
    @Test func inheritedSubscriptionsRequireFreshPositiveConfirmation() {
        for channel: UInt8 in [3, 4, 5, 7, 19, 37] {
            var cycle = NotificationCycle(inherited: true)
            let before = cycle.callback(channel, notifying: true, failed: false)
            let first = cycle.begin(channel, notifying: true)
            let early = cycle.callback(channel, notifying: true, failed: false)
            let repeated = cycle.begin(channel, notifying: true)
            let off = cycle.callback(channel, notifying: false, failed: false)
            let duplicate = cycle.callback(channel, notifying: false, failed: false)
            let ready = cycle.callback(channel, notifying: true, failed: false)
            let extra = cycle.callback(channel, notifying: true, failed: false)
            let lost = cycle.callback(channel, notifying: false, failed: false)
            #expect(before == .ignore && first == .disable && early == .ignore && repeated == .ignore)
            #expect(off == .enable && duplicate == .ignore && ready == .listening)
            #expect(extra == .ignore && lost == .failed)
        }
    }

    @Test func ordinaryLinksAndInactiveCharacteristicsNeverRequestOff() {
        for (restored, active) in [(false, false), (false, true), (true, false)] {
            var cycle = NotificationCycle(inherited: restored)
            let first = cycle.begin(5, notifying: active)
            let ready = cycle.callback(5, notifying: true, failed: false)
            let duplicate = cycle.begin(5, notifying: true)
            #expect(first == .enable && ready == .listening && duplicate == .ignore)
        }
    }

    @Test func failedOffAndLateCallbacksCannotConfirmAnotherChannelOrAttempt() {
        var cycle = NotificationCycle(inherited: true)
        _ = cycle.begin(3, notifying: true)
        _ = cycle.begin(4, notifying: true)
        let failure = cycle.callback(3, notifying: false, failed: true)
        let late = cycle.callback(3, notifying: true, failed: false)
        let other = cycle.callback(4, notifying: false, failed: false)
        let denied = cycle.callback(4, notifying: true, failed: true)
        #expect(failure == .failed && late == .ignore && other == .enable && denied == .failed)
        var next = NotificationCycle(inherited: false)
        let unrelated = next.callback(4, notifying: true, failed: false)
        #expect(unrelated == .ignore)
    }
}
