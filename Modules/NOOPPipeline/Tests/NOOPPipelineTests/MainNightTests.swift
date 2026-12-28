import Foundation
import NOOPMetrics
import NOOPStorage
import Testing
@testable import NOOPPipeline

struct MainNightTests {
    let anchor = Date(timeIntervalSince1970: 1_735_689_600)

    private func record(_ count: Int, offset: Int = 0, nap: Bool = false) throws -> StoredSleep {
        let start = anchor.addingTimeInterval(Double(offset))
        let length = nap ? 1800.0 : 28800.0
        let step = length / Double(count)
        let lanes: [StageInterval.Stage] = [.light, .rem, .awake, .deep]
        let stages = (0..<count).map { index in
            StageInterval(start: start.addingTimeInterval(Double(index) * step),
                          end: start.addingTimeInterval(Double(index + 1) * step), stage: lanes[index % lanes.count])
        }
        return try SleepWindow(start: start, end: start.addingTimeInterval(length), isNap: nap, stages: stages).stored()
    }

    /// Opt-in, offline. NOOP_NIGHT_BENCH=1 swift test -c release -j 2 --filter mainNightReadCost
    @Test(.enabled(if: ProcessInfo.processInfo.environment["NOOP_NIGHT_BENCH"] == "1"))
    func mainNightReadCost() throws {
        for count in [96, 960] {
            let selected = try record(count)
            let records = [selected, try record(count / 8, offset: 43200, nap: true)]
            for legacy in [true, false] {
                let iterations = 9600 / count
                var samples = [Double]()
                for _ in 0..<7 {
                    let start = DispatchTime.now().uptimeNanoseconds
                    var sum = 0
                    for _ in 0..<iterations { sum += exclusions(records, legacy: legacy) }
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    #expect(sum == iterations)
                    samples.append(Double(elapsed) / Double(iterations) / 1_000)
                }
                print("Wake exclusions \(count) stages legacy=\(legacy): \(samples.sorted()[3]) µs/page")
            }
            for reads in [1, 8] {
                let iterations = (9600 / count) / reads
                var samples = [Double]()
                for _ in 0..<7 {
                    var sum = 0
                    let start = DispatchTime.now().uptimeNanoseconds
                    for _ in 0..<iterations {
                        let page = DayPage(key: "2025-01-01", nights: records)
                        for _ in 0..<reads { sum += nightCount(page) }
                    }
                    let elapsed = DispatchTime.now().uptimeNanoseconds - start
                    #expect(sum == count * reads * iterations)
                    samples.append(Double(elapsed) / Double(iterations) / 1_000)
                }
                print("Main night \(count) stages x \(reads) reads: \(samples.sorted()[3]) µs/page")
            }
        }
    }

    @inline(never) private func exclusions(_ records: [StoredSleep], legacy: Bool) -> Int {
        let nights = legacy ? records.compactMap { $0.window() } : records.compactMap(\.wakeExclusion)
        return nights.count(where: { $0.isNap || $0.corrected })
    }

    @inline(never) private func nightCount(_ page: DayPage) -> Int { page.mainNight?.stages.count ?? 0 }
}

extension MainNightTests {
    @Test func selectionKeepsTiesAdjustmentsAndCorrectedPriority() throws {
        var first = try record(24)
        let other = try record(96, offset: 1)
        let nap = try record(24, offset: 12, nap: true)
        var invalid = try record(24, offset: 2)
        invalid.userEdited = true
        invalid.end = invalid.start.addingTimeInterval(36 * 3600 + 1)
        let key = "2025-01-01"
        #expect(DayPage(key: key, nights: [nap, invalid]).mainNight == nil)
        #expect(DayPage(key: key, nights: [first, other]).mainNight == first.window())
        first.adjustedStart = first.start.addingTimeInterval(120)
        #expect(DayPage(key: key, nights: [first, other]).mainNight == other.window())
        first.userEdited = true
        #expect(DayPage(key: key, nights: [invalid, nap, first, other]).mainNight == first.window())
        first.adjustedStart = first.end
        #expect(DayPage(key: key, nights: [first, other]).mainNight == other.window())
    }

    @Test func concurrentReadersAndSameTimeEditsStayPageLocal() async throws {
        let item = try record(960)
        let page = DayPage(key: "2025-01-01", nights: [item])
        let identical = DayPage(key: page.key, nights: [item])
        let expected = try #require(item.window())
        await withTaskGroup(of: SleepWindow?.self) { group in
            for _ in 0..<16 { group.addTask { page.mainNight } }
            for await value in group { #expect(value == expected) }
        }
        #expect(page == identical)
        var edit = item
        edit.stagesJSON = "unreadable"
        let updated = DayPage(key: page.key, nights: [edit])
        #expect(updated != page)
        #expect(updated.mainNight?.stages.isEmpty == true)
        #expect(page.mainNight?.stages.count == 960)
    }

    @Test func unsortedStagesClipStablyAndWakeChecksNeedOnlyIntervals() throws {
        var row = StoredSleep(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 100),
            stagesJSON: """
            [{"stage":"WAKE","start":60,"end":70},{"stage":"DEEP","start":0,"end":60},
             {"stage":"x","start":60,"end":120}]
            """)
        row.adjustedStart = Date(timeIntervalSince1970: 15)
        let night = try #require(row.window())
        #expect(night.stages.map(\.stage) == [.deep, .awake, .unknown])
        #expect(night.stages.map { $0.start.timeIntervalSince1970 } == [15, 60, 70])
        #expect(night.asleepMinutes == nil) // 30 of 85 seconds unknown
        var shorter = row
        shorter.end = Date(timeIntervalSince1970: 99)
        #expect(shorter.window()?.asleepMinutes == 0.75) // 29 of 84 seconds unknown
        #expect(row.wakeExclusion == nil)
        row.userEdited = true
        #expect(row.wakeExclusion == SleepWindow(start: night.start, end: night.end, corrected: true))
        row.origin = "nap"
        row.userEdited = false
        #expect(row.wakeExclusion == SleepWindow(start: night.start, end: night.end, isNap: true))
        row.adjustedStart = row.end
        #expect(row.wakeExclusion == nil)
    }
}
