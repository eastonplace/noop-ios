import Foundation
#if RYAN
import StrandAnalytics
import WhoopProtocol
#else
import XCTest
@testable import NOOPMetrics
#endif

// Also run as a standalone -D RYAN executable against StrandAnalytics
// 2a1de76 (TZ=UTC) to compare its real V2 daytime detector on identical
// pulse, cadence and movement. Both runs receive an established 07:00 wake.
#if RYAN
@main enum NapParityTests { static func main() { compareNaps() } }
#else
final class NapParityTests: XCTestCase { func testDaytimeWindows() { compareNaps() } }
#endif
private func compareNaps() {
    let anchor = 1_735_689_600
    for length in [19, 20, 60, 70, 89, 90, 95, 96, 97, 100, 120, 121] {
        #if RYAN
        var hr = [HRSample](), gravity = [GravitySample]()
        #else
        var rows = [MetricSample]()
        #endif
        for second in stride(from: -7200, to: 18 * 3600, by: 1) {
            let night = (-3600..<25200).contains(second)
            let quiet = night || (50400..<(50400 + length * 60)).contains(second)
            let motion = quiet ? 0.004 : 0.20
            let bpm = quiet ? 55 + abs(second) / 60 % 3 : 82
            let ts = anchor + second
            #if RYAN
            hr.append(.init(ts: ts, bpm: bpm))
            gravity.append(.init(ts: ts, x: second.isMultiple(of: 2) ? motion / 2 : -motion / 2, y: 0, z: 1))
            #else
            if second >= 8 * 3600 {
                rows.append(.init(at: Date(timeIntervalSince1970: Double(ts)), heartRate: Double(bpm), motion: motion))
            }
            #endif
        }
        #if RYAN
        let sessions = SleepStager.detectSleep(hr: hr, gravity: gravity, useSleepStagerV2: true, traceSink: { _ in })
        print(length, sessions.map { [$0.start - anchor, $0.end - anchor] })
        #else
        let day = Date(timeIntervalSince1970: Double(anchor))
        let input = DayInput(day: day, timeZone: .gmt, asOf: day.addingTimeInterval(64800),
                             profile: .init(), samples: rows,
                             sleep: [.init(start: day.addingTimeInterval(-3600), end: day.addingTimeInterval(25200))])
        let naps = MetricsEngine.sleepReview(input, optedIn: true, automaticNaps: true).candidates
        XCTAssertEqual(naps.count, (97...120).contains(length) ? 1 : 0, "\(length) minutes")
        #endif
    }
}

#if !RYAN
extension NapParityTests {
    func testWakeSeparationAndDaytimeEvidence() {
        let day = Date(timeIntervalSince1970: 1_735_689_600)
        func minute(_ i: Int) -> Date { day.addingTimeInterval(Double(i * 60)) }
        let run = 720..<820
        let rows = [Double?](repeating: 56, count: 900)
        func allowed(gap: Int, baseline: Double, zone: TimeZone = .gmt) -> Bool {
            let wake = minute(run.lowerBound - gap)
            let input = DayInput(day: day, timeZone: zone, asOf: minute(1300), profile: .init(), samples: [],
                                 sleep: [.init(start: wake.addingTimeInterval(-25200), end: wake, corrected: true)])
            return NapReview.allows(run, start: minute(run.lowerBound), end: minute(run.upperBound),
                                    input: input, bounds: DayBounds(input), baseline: baseline, medians: rows)
        }
        XCTAssertFalse(allowed(gap: 90, baseline: 80))
        XCTAssertTrue(allowed(gap: 91, baseline: 80))
        XCTAssertFalse(allowed(gap: 180, baseline: 60))
        XCTAssertTrue(allowed(gap: 181, baseline: 60))
        XCTAssertFalse(allowed(gap: 181, baseline: 58))
        XCTAssertFalse(allowed(gap: 181, baseline: 80, zone: TimeZone(secondsFromGMT: 8 * 3600)!))
    }
}
#endif
