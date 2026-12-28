import Foundation
import Testing
@testable import NOOPLogic

struct PulseExpiryTests {
    let measured = Date(timeIntervalSince1970: 1_790_000_000)

    @Test(arguments: [SessionKind.workout, .lift])
    func workoutPulseExpiresFromMeasurementWithoutLosingControls(kind: SessionKind) {
        let status = LiveStatus(title: "Workout", elapsed: 120, asOf: measured.addingTimeInterval(4),
                                bpm: 142, measuredAt: measured, distance: 750, controlToken: "active.1")
        let expiry = measured.addingTimeInterval(8.01)
        #expect(status.expires(for: kind) == expiry)
        #expect(status.pulseDeadline(for: kind) == expiry)
        #expect(status.checkingPulse(at: measured.addingTimeInterval(8), for: kind) == status)
        let cleared = status.checkingPulse(at: expiry, for: kind)
        #expect(cleared.bpm == nil && cleared.measuredAt == nil && cleared.pulseDeadline(for: kind) == nil)
        #expect(cleared.timerOrigin == status.timerOrigin && cleared.controlKey == status.controlKey)
        #expect(cleared.distance == status.distance)
        #expect(cleared.expires(for: kind) == status.asOf.addingTimeInterval(180))
        #expect(status.checkingPulse(at: expiry, for: .heart).bpm == 142)
        #expect(status.checkingPulse(at: measured.addingTimeInterval(-0.2), for: kind).bpm == nil)
        var paused = status
        paused.paused = true
        #expect(paused.checkingPulse(at: measured, for: kind).bpm == nil)
    }

    @Test(arguments: [SessionKind.workout, .lift])
    func steadyWorkoutPulseRefreshesBeforeExpiryOnlyWithNewData(kind: SessionKind) {
        let status = LiveStatus(title: "Workout", asOf: measured, bpm: 140, measuredAt: measured)
        let later = measured.addingTimeInterval(6)
        let steady = LiveStatus(title: "Workout", asOf: later, bpm: 140, measuredAt: later)
        #expect(steady.shouldReplace(status, kind: kind))
        #expect(!steady.shouldReplace(status, kind: .heart))
        let sameReading = LiveStatus(title: "Workout", asOf: later, bpm: 140, measuredAt: measured)
        #expect(!sameReading.shouldReplace(status, kind: kind))
        #expect(sameReading.expires(for: kind) == status.expires(for: kind))
        #expect(steady.checkingPulse(at: status.expires(for: kind), for: kind).bpm == 140)
    }

    @Test(arguments: [SessionKind.workout, .lift])
    func delayedPulseDoesNotPublishEverySecond(kind: SessionKind) {
        for lag in [0.0, 5.0] {
            func reading(_ second: Int) -> LiveStatus {
                let now = measured.addingTimeInterval(Double(second))
                return LiveStatus(title: "Workout", asOf: now, bpm: 144, measuredAt: now.addingTimeInterval(-lag))
            }
            var previous = reading(0)
            var replacements = 0
            for second in 1...60 {
                let current = reading(second)
                #expect(current.asOf < previous.expires(for: kind))
                if current.shouldReplace(previous, kind: kind) {
                    replacements += 1
                    previous = current
                }
            }
            #expect(replacements == (lag == 0 ? 10 : 20))
        }
    }

    @Test func pausedClockStaysStillAndControlsAndPrivacyRefreshImmediately() throws {
        let token = "paused.\(UUID())"
        let paused = LiveStatus(title: "Morning run", paused: true, elapsed: 3599.8, asOf: measured,
                                distance: 4120, controlToken: token)
        var next = paused
        next.asOf = measured.addingTimeInterval(120)
        next.elapsed = 3599.99
        #expect(!next.shouldReplace(paused, kind: .workout))
        next.elapsed = 3600
        #expect(next.shouldReplace(paused, kind: .workout))
        var hidden = paused
        hidden.distance = nil
        #expect(hidden.shouldReplace(paused, kind: .workout))
        var revised = paused
        revised.controlToken = "paused.\(UUID())"
        #expect(revised.shouldReplace(paused, kind: .workout))
        let resumed = LiveStatus(title: "Morning run", elapsed: 3599.8, asOf: measured,
                                 distance: 4120, controlToken: "active.\(UUID())")
        #expect(resumed.shouldReplace(paused, kind: .workout))
        #expect(paused.shouldReplace(resumed, kind: .workout))
        for status in [paused, resumed] {
            #expect(status.pulseDeadline(for: .workout) == nil)
            let data = try JSONEncoder().encode(status)
            #expect(data.count < 1024)
            #expect(try JSONDecoder().decode(LiveStatus.self, from: data) == status)
        }
    }

    @Test func expiresFromMeasurementEvenAfterDelayedPublication() {
        let points = (-3...0).map { SignalPoint(measured.addingTimeInterval(Double($0)), 78) }
        let state = LiveStatus(title: "Heart rate", asOf: measured.addingTimeInterval(17),
                               bpm: 78, measuredAt: measured, trace: points)
        let deadline = measured.addingTimeInterval(21)
        #expect(state.pulseDeadline == deadline)
        #expect(state.trace == points)
        #expect(state.checkingPulse(at: measured.addingTimeInterval(20)) == state)
        let cleared = state.checkingPulse(at: deadline)
        #expect(cleared.bpm == nil && cleared.measuredAt == nil && cleared.trace == nil)
        #expect(cleared.pulseDeadline == nil)
        #expect(cleared.shouldReplace(state, kind: .heart))
        #expect(cleared.checkingPulse(at: measured.addingTimeInterval(65)) == cleared)
        #expect(state.expires(for: .heart) == measured.addingTimeInterval(21))
    }

    @Test func newPulseOutlivesOldDeadlineAndRestartsAfterSignalLoss() throws {
        let old = LiveStatus(title: "Heart rate", asOf: measured, bpm: 78, measuredAt: measured)
        let later = measured.addingTimeInterval(15)
        let next = LiveStatus(title: "Heart rate", asOf: later, bpm: 78, measuredAt: later)
        let firstDeadline = try #require(old.pulseDeadline)
        #expect(next.shouldReplace(old, kind: .heart))
        #expect(next.checkingPulse(at: firstDeadline) == next)
        #expect(next.pulseDeadline != firstDeadline)
        let lost = LiveStatus(title: "Heart rate", asOf: later)
        #expect(lost.shouldReplace(next, kind: .heart))
        #expect(next.shouldReplace(lost, kind: .heart))
        #expect(lost.pulseDeadline == nil)
        #expect(next.checkingPulse(at: measured).bpm == nil)
    }

    @Test(arguments: [SessionKind.lift, .workout])
    func delayedWakeDoesNotResetWorkoutOrChangeControls(kind: SessionKind) {
        let original = LiveStatus(title: "Workout", detail: "Set 3", elapsed: 187, asOf: measured,
                                  restUntil: measured.addingTimeInterval(90), bpm: 88, measuredAt: measured,
                                  distance: 920, controlToken: "rest.45")
        let next = original.checkingPulse(at: measured.addingTimeInterval(65))
        #expect(next.shouldReplace(original, kind: kind))
        #expect(next.bpm == nil && next.pulseDeadline == nil)
        #expect(next.controlKey == original.controlKey && next.restUntil == original.restUntil)
        #expect(next.timerOrigin == original.timerOrigin && next.elapsed == original.elapsed)
        #expect(next.distance == original.distance && next.detail == original.detail)
        #expect(!next.shouldReplace(next, kind: kind))
    }

    @Test func restTakesOverWhenTheLastPulseExpiresAndTheAppSleeps() {
        let end = measured.addingTimeInterval(300)
        let lift = LiveStatus(title: "Workout", asOf: measured, restUntil: end, bpm: 102, measuredAt: measured)
        #expect(lift.expires(for: .lift) == lift.pulseDeadline)
        let later = lift.checkingPulse(at: measured.addingTimeInterval(24))
        #expect(later.expires(for: .lift) == end)
        let brief = LiveStatus(title: "Bench", asOf: measured, restUntil: measured.addingTimeInterval(5),
                               bpm: 116, measuredAt: measured)
        #expect(brief.expires(for: .lift) == brief.restUntil)
        let old = SignalPoint(measured, 65)
        #expect(LiveStatus.freshPulse(old, at: measured.addingTimeInterval(20)) == old)
        #expect(LiveStatus.freshPulse(old, at: measured.addingTimeInterval(21)) == nil)
        #expect(LiveStatus.freshPulse(SignalPoint(measured, .infinity), at: measured) == nil)
        let name = String(repeating: "Squat ", count: 22) + " · Set 12 of 12"
        let long = LiveStatus(title: "Legs", detail: name, asOf: measured)
        #expect(long.detail.count <= 80 && long.detail.hasSuffix(" · Set 12 of 12"))
    }

    @Test func syncAndHiddenVitalsNeverArmExpiry() {
        let hidden = LiveStatus(title: "Workout", paused: true, elapsed: 424, asOf: measured)
        let sync = LiveStatus(title: "Syncing WHOOP", asOf: measured)
        let later = measured.addingTimeInterval(100)
        #expect(hidden.checkingPulse(at: later) == hidden && hidden.pulseDeadline == nil)
        #expect(sync.checkingPulse(at: later) == sync && sync.pulseDeadline == nil)
        #expect(sync.expires(for: .sync) == measured.addingTimeInterval(75))
    }
}
