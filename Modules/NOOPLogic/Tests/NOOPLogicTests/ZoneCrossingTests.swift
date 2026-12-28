import Foundation
import Testing
import NOOPLogic

private struct Recorder {
    var crossing = ZoneCrossings()
    var workout = UUID()
    var start = Date(timeIntervalSince1970: 1_800_000_000)
    var enabled = Set(ZoneCue.allCases)

    mutating func pulse(_ zone: Int, _ second: Double, lag: Double = 0) -> ZoneCue? {
        let time = start.addingTimeInterval(second)
        return crossing.observe(workout: workout, segment: start, zone: zone, at: time,
                                now: time.addingTimeInterval(lag), enabled: enabled)
    }

    mutating func run(_ zones: [Int], from first: Int = 0) -> [ZoneCue] {
        zones.enumerated().compactMap { pulse($0.element, Double(first + $0.offset)) }
    }
}

@Test func workoutZoneCrossingsRequireMedianAndRespectIndividualChoices() {
    for selection in [Set<ZoneCue>(), [.top], [.recovery], [.top, .recovery]] {
        var model = Recorder()
        model.enabled = selection
        let up = model.run([3, 3, 4, 5, 5, 5, 5, 5])
        let down = model.run([5, 5, 5, 1, 1, 0, 1], from: 48)
        #expect(up == (selection.contains(.top) ? [.top] : []))
        #expect(down == (selection.contains(.recovery) ? [.recovery] : []))
    }
}

@Test func workoutZoneCuesNeverReplayOnStaleMissingOrRestartedData() {
    var steady = Recorder()
    let startup = steady.run([5, 5, 5, 5, 5, 5])
    #expect(startup.isEmpty)
    var low = Recorder()
    let spike = low.run([2, 2, 2, 5, 2, 3])
    #expect(spike.isEmpty)
    let repeated = [5.1, 5.2, 5.3, 5.4].compactMap { low.pulse(5, $0) }
    #expect(repeated.isEmpty)
    for condition in ["stale", "future", "pause", "new", "link", "gap", "bad"] {
        var model = low
        var from = 7
        switch condition {
        case "stale": _ = model.pulse(5, 6, lag: 4)
        case "future": _ = model.pulse(5, 6, lag: -1)
        case "pause": model.start.addTimeInterval(1)
        case "new": model.workout = UUID()
        case "link": model.crossing.interrupt()
        case "gap": from = 10
        default: _ = model.pulse(6, 6)
        }
        let restarted = model.run(Array(repeating: 5, count: 12), from: from)
        #expect(restarted.isEmpty, "unexpected cue after \(condition)")
    }
}

@Test func workoutZoneCuesConsumeCrossingsDuringCooldownInsteadOfDeferring() {
    var model = Recorder()
    let result = model.run([4, 4, 4, 5, 5, 5, 5] + Array(repeating: 1, count: 48))
    #expect(result == [.top])
    model.crossing.interrupt()
    let down = model.run([2, 2, 2, 1, 1, 1, 0], from: 56)
    #expect(down == [.recovery])
}
