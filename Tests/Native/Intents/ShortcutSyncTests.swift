import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import Testing
@testable import NOOP

private let syncStart = Date(timeIntervalSince1970: 1_735_689_600)
private func time(_ offset: Int) -> Date { syncStart.addingTimeInterval(Double(offset)) }

private func withLibrary(_ check: (SourceSession) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("Sync-\(UUID())")
    let store = try await StoreLocation.open(under: root)
    defer { try? FileManager.default.removeItem(at: root) }
    do {
        let source = Source(id: "one", model: "WHOOP 5", peripheralID: UUID())
        try await check(SourceSession.activate(source, in: store))
    } catch {
        await store.close()
        throw error
    }
    await store.close()
}

private func input(_ from: Int = 0, _ to: Int = 1800, fields: ShortcutColumns = .all) throws -> ShortcutSyncFile {
    try ShortcutSyncFile(start: time(from), end: time(to), now: time(to), clock: DayClock(.gmt), fields: fields)
}

private func save(_ rows: [SensorSample], in source: SourceSession) async throws {
    try await source.store.ingest(.init(id: UUID().uuidString, samples: rows), for: source.token)
}

struct ShortcutSyncTests {
    @Test func completeWindowsOnlyAndBoundedDates() throws {
        let last = try ShortcutSyncFile(start: nil, end: nil, now: time(1811), clock: DayClock(.gmt), fields: .heartRate)
        #expect(last.start == Int(time(900).timeIntervalSince1970))
        #expect(last.end == Int(time(1800).timeIntervalSince1970))
        #expect(try input(1, 1801).start == last.start)
        #expect(try input(0, 7 * 86400).start == Int(syncStart.timeIntervalSince1970))
        #expect(throws: ShortcutExportError.invalidRange) { try input(0, 7 * 86400 + 900) }
        #expect(throws: ShortcutExportError.invalidRange) { try input(1, 899) }
        #expect(throws: ShortcutExportError.invalidRange) {
            try ShortcutSyncFile(start: nil, end: time(1800), now: time(900), clock: DayClock(.gmt), fields: .steps)
        }
        // Flooring Now before applying the limit could disclose an older
        // quarter even when that quarter started more than seven days ago.
        #expect(throws: ShortcutExportError.invalidRange) { try input(0, 7 * 86400 + 1) }
        #expect(ShortcutSyncFile.filename == "noop_sync.txt")
    }

    @Test func compatibleRowsAreRepeatableAndRestrictedToRequestedColumns() async throws {
        try await withLibrary { owner in
            let beats: [SensorSample] = (0..<60).map { second in
                .init(.rr, at: time(second), value: second.isMultiple(of: 2) ? 900 : 940, transport: "historical")
            }
            try await save(beats + [
                .init(.heartRate, at: time(1), value: 60, transport: "historical"),
                .init(.heartRate, at: time(1), value: 160, transport: "realtime"),
                .init(.heartRate, at: time(2), value: 61, transport: "standard"),
                .init(.heartRate, at: time(1800), value: 88, transport: "historical"),
                .init(.stepCounter, at: time(899), value: 65534, transport: "historical"),
                .init(.stepCounter, at: time(900), value: 2, transport: "historical"),
                .init(.stepCounter, at: time(910), value: 1, transport: "historical")
            ], in: owner)
            let request = try input()
            let first = try await request.export(from: owner, confirm: {}, verify: {})
            #expect(String(decoding: first, as: UTF8.self) == "61,40.0,,2025-01-01 00:00\n,,4,2025-01-01 00:15")
            #expect(try await request.export(from: owner, confirm: {}, verify: {}) == first)
            let onlyHR = try await input(fields: .heartRate).export(from: owner, confirm: {}, verify: {})
            #expect(String(decoding: onlyHR, as: UTF8.self) == "61,,,2025-01-01 00:00")
        }
    }

    @Test func noFallbackToHealthOtherSourcesOrSparseBeats() async throws {
        try await withLibrary { owner in
            let rows: [SensorSample] = (0..<50).map { second in
                .init(.rr, at: time(second * 10), value: 950, transport: "standard")
            }
            try await save(rows + [
                .init(.heartRate, at: time(30), value: 90, transport: "healthKit"),
                .init(.heartRate, at: time(31), value: 80, transport: "whoop4_historical"),
                .init(.heartRate, at: time(35), value: 86, transport: "raw"),
                .init(.heartRate, at: time(32), value: 70, transport: "legacy"),
                .init(.heartRate, at: time(33), value: 60, transport: "standard", suspect: true),
                .init(.steps, at: time(34), value: 100, transport: "healthKit")
            ], in: owner)
            let next = try await SourceSession.activate(Source(id: "two", model: "WHOOP 4", peripheralID: UUID()), in: owner.store)
            try await save([.init(.heartRate, at: time(1), value: 75, transport: "realtime")], in: next)
            let back = try await SourceSession.activate(owner.source, in: owner.store)
            await #expect(throws: ShortcutExportError.noSamples) {
                try await input().export(from: back, confirm: {}, verify: {})
            }
        }
    }

    @Test func whoopFourParsedReadingsExcludeRawPayloadsAndPreferHistoricalPulse() async throws {
        try await withLibrary { first in
            let source = Source(id: "four", model: "WHOOP 4.0", peripheralID: UUID())
            let owner = try await SourceSession.activate(source, in: first.store)
            let beats: [SensorSample] = (0..<60).map { second in
                .init(.rr, at: time(second), value: second.isMultiple(of: 2) ? 900 : 940, transport: "raw")
            }
            try await save(beats + [
                .init(.heartRate, at: time(1), value: 160, transport: "raw"),
                .init(.heartRate, at: time(1), value: 60, transport: "historical"),
                .init(.heartRate, at: time(2), value: 80, transport: "raw", payload: Data("private".utf8)),
                .init(.stepCounter, at: time(3), value: 1, transport: "raw"),
                .init(.stepCounter, at: time(4), value: 11, transport: "raw")
            ], in: owner)
            let data = try await input().export(from: owner, confirm: {}, verify: {})
            #expect(String(decoding: data, as: UTF8.self) == "70,,,2025-01-01 00:00")
            await #expect(throws: ShortcutExportError.noSamples) {
                try await input(fields: .variability).export(from: owner, confirm: {}, verify: {})
            }
        }
    }

    @Test func cancellationAndReturningToSameSourceNeverReuseConsent() async throws {
        try await withLibrary { owner in
            try await save([.init(.heartRate, at: time(1), value: 75, transport: "realtime")], in: owner)
            let request = try input()
            await #expect(throws: CancellationError.self) {
                try await request.export(from: owner, confirm: { throw CancellationError() }, verify: {})
            }
            await #expect(throws: StorageError.staleSource) {
                try await request.export(from: owner, confirm: {
                    _ = try await SourceSession.activate(Source(id: "other", model: "WHOOP 5"), in: owner.store)
                    _ = try await SourceSession.activate(owner.source, in: owner.store)
                }, verify: {})
            }
        }
    }

    @Test func foreignLibraryTokenAndSubstitutedRegistryAreRefusedBeforeConfirmation() async throws {
        try await withLibrary { first in
            try await withLibrary { second in
                // Same id and generation, but independently opened libraries.
                #expect(first.id == second.id)
                #expect(first.token.generation == second.token.generation)
                let foreign = try SourceSession(store: second.store, source: second.source, token: first.token)
                await #expect(throws: StorageError.staleSource) {
                    try await input().export(from: foreign, confirm: { Issue.record("Unexpected confirmation") }, verify: {})
                }
                let swapped = try SourceSession(store: first.store, source: second.source, token: first.token)
                await #expect(throws: ShortcutExportError.unavailable) {
                    try await input().export(from: swapped, confirm: { Issue.record("Unexpected confirmation") }, verify: {})
                }
            }
        }
    }

    @Test func counterWrapAcrossReadBlocksAndNoBlankLines() async throws {
        try await withLibrary { owner in
            try await save([
                .init(.stepCounter, at: time(7198), value: 65535, transport: "historical"),
                .init(.stepCounter, at: time(7201), value: 1, transport: "historical"),
                .init(.stepCounter, at: time(7202), value: 5, transport: "healthKit"),
                .init(.stepCounter, at: time(8100), value: 1, transport: "historical"),
                .init(.stepCounter, at: time(8102), value: 4, transport: "historical")
            ], in: owner)
            let data = try await input(0, 9000, fields: .steps).export(from: owner, confirm: {}, verify: {})
            #expect(String(decoding: data, as: UTF8.self) == ",,2,2025-01-01 02:00\n,,3,2025-01-01 02:15")
        }
    }

    @Test func sparseReadingsRejectEitherSideOfAClockFold() async throws {
        try await withLibrary { owner in
            for (zone, day, offsets) in [
                ("America/New_York", "2026-11-01", [3600, 7200]),
                ("Australia/Lord_Howe", "2026-04-05", [5400, 7200])
            ] {
                let clock = DayClock(try #require(TimeZone(identifier: zone)))
                let midnight = try #require(clock.start(day))
                for seconds in offsets {
                    let at = midnight.addingTimeInterval(Double(seconds))
                    try await save([.init(.heartRate, at: at, value: 68, transport: "historical")], in: owner)
                    // Each request includes exactly one quarter. Comparing only
                    // the lines present in a single file would miss this fold.
                    let request = try ShortcutSyncFile(start: nil, end: nil, now: at.addingTimeInterval(900),
                                                       clock: clock, fields: .heartRate)
                    await #expect(throws: ShortcutExportError.ambiguousTime) {
                        try await request.export(from: owner, confirm: {}, verify: {})
                    }
                }
            }
        }
    }

    @Test func forwardClockChangeKeepsUnambiguousWindowsAndSkipsNonexistentHour() async throws {
        try await withLibrary { owner in
            let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
            let midnight = try #require(clock.start("2026-03-08"))
            let start = midnight.addingTimeInterval(6300)
            try await save([
                .init(.heartRate, at: start, value: 72, transport: "historical"),
                .init(.heartRate, at: start.addingTimeInterval(900), value: 71, transport: "historical")
            ], in: owner)
            let request = try ShortcutSyncFile(start: start, end: nil, now: start.addingTimeInterval(1800),
                                               clock: clock, fields: .heartRate)
            let data = try await request.export(from: owner, confirm: {}, verify: {})
            #expect(String(decoding: data, as: UTF8.self) == "72,,,2026-03-08 01:45\n71,,,2026-03-08 03:00")
        }
    }

    @Test func reconnectAndRepeatedWallClockFailClosed() async throws {
        try await withLibrary { owner in
            let clock = DayClock(try #require(TimeZone(identifier: "America/New_York")))
            let start = try #require(clock.start("2026-11-01"))
            let request = try ShortcutSyncFile(start: start, end: nil, now: start.addingTimeInterval(14400),
                                               clock: clock, fields: .heartRate)
            try await save([3600, 7200].map {
                .init(.heartRate, at: start.addingTimeInterval($0), value: 70, transport: "historical")
            }, in: owner)
            await #expect(throws: ShortcutExportError.ambiguousTime) {
                try await request.export(from: owner, confirm: {}, verify: {})
            }
            await #expect(throws: ShortcutExportError.unavailable) {
                try await request.export(from: owner, confirm: {
                    try await owner.store.selectOnRestart("original", for: owner.token)
                }, verify: {})
            }
        }
    }
}
