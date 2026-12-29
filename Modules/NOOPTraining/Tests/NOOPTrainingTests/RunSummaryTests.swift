import Foundation
import Testing
@testable import NOOPTraining

@Test func zoneScrubTracksTimeEvenWithEmptyAndTinyZones() throws {
    let data = try #require(ZoneDistribution(times: [0, 1, 0, 499, 500, 0], maximum: 191))
    #expect(data.observed == 1000)
    #expect(data.zone(at: -1) == 1)
    #expect(data.zone(at: 0) == 1)
    #expect(data.zone(at: 0.0001) == 1)
    #expect(data.zone(at: 0.001) == 3)
    #expect(data.zone(at: 0.5) == 4)
    #expect(data.zone(at: 1) == 4)
    #expect(data.zone(at: 1.2) == 4)
    #expect(data.zone(at: .nan) == nil)
    #expect(data.time(0) == "0:00")
    #expect(data.time(1) == "0:01")
    #expect(data.time(3) == "8:19")
    #expect(data.share(4) == 0.50)
    #expect(data.rangeLabel(0) == "<96 bpm")
    #expect(data.rangeLabel(1) == "96–114 bpm")
    #expect(data.rangeLabel(5) == "172+ bpm")
}

@Test func zoneReadoutAgreesWithRecorderAtEveryBoundary() {
    var matches = true
    for maximum in 80...245 {
        for bpm in 20...250 {
            let index = TrainingHeart.zone(bpm, maxHR: maximum)
            if ZoneDistribution.bpm(index, maximum: maximum)?.contains(bpm) != true { matches = false }
        }
    }
    #expect(matches)
    #expect(ZoneDistribution.bpm(1, maximum: nil) == nil)
    #expect(ZoneDistribution.bpm(5, maximum: 246) == nil)
    #expect(ZoneDistribution.bpm(6, maximum: 190) == nil)
}

@Test func zoneStripHidesInvalidOrMissingTotals() throws {
    for bad in [[Double](), [0, 0, 0, 0, 0, 0], [10, 20, 30], [1, -1, 2, 3, 4, 5],
                [Double.nan, 4, 5, 6, 7, 8], [Double.infinity, 0, 0, 0, 0, 0]] {
        #expect(ZoneDistribution(times: bad, maximum: 180) == nil)
    }
    let valid = try #require(ZoneDistribution(times: [0.2, 0, 0, 0, 0, 3700], maximum: nil))
    #expect(valid.time(0) == "<1s")
    #expect(valid.time(5) == "1:01:40")
    #expect(valid.rangeLabel(5) == nil)
}

@Test func zoneClocksPreserveRecordedSecondsAndLeaveGapsUnclassified() throws {
    let times = [2.125, 1.5, 20.75, 6.75, 9.625, 0.25]
    let data = try #require(ZoneDistribution(times: times, maximum: 192))
    #expect(data.displayedSeconds == [2, 1, 21, 7, 10, 0])
    #expect(data.clock == "0:41")
    #expect(data.time(5) == "<1s")
    #expect(data.missingSeconds(active: 45.25) == 4)
    #expect(data.share(5) == 0.25 / times.reduce(0, +))
    #expect(data.missingSeconds(active: .infinity) == 0)
    for step in 0...100 {
        let fraction = Double(step) / 100
        let equal = try #require(ZoneDistribution(times: Array(repeating: 7 + fraction, count: 6), maximum: nil))
        #expect(equal.displayedSeconds.reduce(0, +) == Int(equal.observed))
        #expect(equal.displayedSeconds.allSatisfy { $0 == 7 || $0 == 8 })
        #expect(equal.displayedSeconds == equal.displayedSeconds.sorted(by: >))
    }
}

private func route(pause: Bool = false, speed: Double = 4) -> TrainingRecord {
    let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let stop = start.addingTimeInterval(pause ? 1250 : 1000)
    var r = TrainingRecord(id: UUID(), title: "Custom", sport: "Running", start: start, end: stop,
                           seconds: 1000, meters: 1000 * speed)
    if pause {
        r.workingPeriods = [DateInterval(start: start, duration: 500),
                            DateInterval(start: start.addingTimeInterval(750), duration: 500)]
    }
    for i in 0...20 {
        let after = pause && i > 10
        let time = Double(i * 50 + (after ? 250 : 0))
        let lat = Double(i * 50) * speed / 6_371_000 * 180 / .pi
        if pause && i == 10 {
            r.route.append(TrainingPoint(date: start.addingTimeInterval(500), latitude: lat, longitude: 0, accuracy: 5))
            r.route.append(TrainingPoint(date: start.addingTimeInterval(750), latitude: lat, longitude: 1, segment: 1, accuracy: 5))
        } else {
            r.route.append(TrainingPoint(date: start.addingTimeInterval(time), latitude: lat,
                                         longitude: after ? 1 : 0, segment: after ? 1 : 0, accuracy: 5))
        }
    }
    return r
}

@Test func runSplitsIgnorePausedClockAndDisplacementInBothUnits() async throws {
    var record = route(pause: true)
    record.sport = "Outdoor Run"
    for metric in [true, false] {
        let units = Units(metric: metric)
        let rows = await RunSplit.measure(record, units: units)
        try #require(rows.count == (metric ? 4 : 3))
        #expect(abs(rows[0].seconds - units.unitMeters / 4) < 0.001)
        #expect(abs(rows.map(\.seconds).reduce(0, +) - 1000) < 0.001)
        #expect(abs(rows.map(\.meters).reduce(0, +) - 4000) < 0.001)
        for row in rows {
            #expect(abs(row.speed - 4) < 0.001)
            #expect((1...16).contains(row.profile.count))
            #expect(row.profile.allSatisfy { abs($0 - 4) < 0.001 })
        }
    }
}

@Test func runSplitsWithholdGapsCorruptionAndUnsupportedSports() async {
    let units = Units(metric: true)
    var record = route()
    record.route.removeSubrange(3...9)
    #expect(await RunSplit.measure(record, units: units).isEmpty)
    record = route()
    record.meters = 12_000
    #expect(await RunSplit.measure(record, units: units).isEmpty)
    record = route(pause: true)
    record.workingPeriods = []
    #expect(await RunSplit.measure(record, units: units).isEmpty)
    record = route(speed: 13)
    #expect(await RunSplit.measure(record, units: units).isEmpty)
    record = route()
    record.route.swapAt(5, 6)
    #expect(await RunSplit.measure(record, units: units).isEmpty)
    record = route()
    record.title = "Morning run"
    for sport in ["Walking", "Cycling", "Treadmill run", "Indoor Running", "Running drills"] {
        record.sport = sport
        #expect(await RunSplit.measure(record, units: units).isEmpty)
    }
}

@Test func runSplitsNoFalseTinyFinish() async throws {
    let rows = await RunSplit.measure(route(speed: 3.003), units: Units(metric: true))
    try #require(rows.count == 3)
    #expect(abs(rows[2].meters - 1003) < 0.001)
    #expect(abs(rows.map(\.seconds).reduce(0, +) - 1000) < 0.001)
}
