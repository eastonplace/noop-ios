import Foundation
import XCTest
import NoopPhase34Core
import WhoopProtocol
import WhoopStore
@testable import NOOP

@MainActor
final class ChargeBaselinePublicationTests: XCTestCase {
    private let day = "2026-11-05"

    private func metric(hrv: Double = 55) -> DailyMetric {
        DailyMetric(day: day, totalSleepMin: 440, efficiency: 0.9, deepMin: 80, remMin: 100,
                    lightMin: 260, disturbances: 2, restingHr: 52, avgHrv: hrv,
                    recovery: nil, strain: nil, exerciseCount: 0)
    }

    func testExactPublicationUpdatesBaselineMetadataAndClearsSupersededFoldMarkers() async throws {
        let store = try await WhoopStore.inMemory()
        let source = Repository.whoopSource
        let computed = source + "-noop"
        let repository = Repository(deviceId: source)
        repository.setStoreForTesting(store)
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-05T12:00:00Z"))
        repository.setTodayHealthSnapshotTestNow(now)
        try await store.upsertDailyMetrics([metric()], deviceId: computed)
        let refreshed = await repository.refresh(days: 3)
        XCTAssertTrue(refreshed)
        XCTAssertEqual(repository.chargeBaselineHrvRegimeEpoch, 0)
        repository.chargeBaselineExcludedOwnDays = ["2026-11-02"]

        let firstBeat = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T12:00:00Z"))
        _ = try await store.insert(Streams(rr: [RRInterval(
            ts: Int(firstBeat.timeIntervalSince1970), rrMs: 800, source: .whoop5Historical)]), deviceId: source)
        try await store.upsertDailyMetrics([metric(hrv: 60)], deviceId: computed)
        try await store.upsertMetricSeries([MetricPoint(
            day: day, key: IntelligenceEngine.computedRowSourceMetricKey,
            value: IntelligenceEngine.wearableFoldRowSource)], deviceId: computed)

        let firstOutcome = try await publishExact(repository: repository, store: store, now: now)
        XCTAssertTrue(firstOutcome.authoritativeDataPublished)
        XCTAssertEqual(repository.vitalRows.first { $0.source == .noopComputed && $0.metric.day == day }?.metric.avgHrv, 60)
        XCTAssertEqual(repository.chargeBaselineExcludedOwnDays, ["2026-11-02", day])
        let expectedEpoch = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-01T00:00:00Z"))
        XCTAssertEqual(repository.chargeBaselineHrvRegimeEpoch, expectedEpoch.timeIntervalSince1970)

        // A later measured row replaces this day's import fold without refreshing unrelated days.
        let before = repository.refreshSeq
        try await store.upsertMetricSeries([MetricPoint(
            day: day, key: IntelligenceEngine.computedRowSourceMetricKey,
            value: IntelligenceEngine.strapRowSource)], deviceId: computed)
        let secondOutcome = try await publishExact(repository: repository, store: store, now: now.addingTimeInterval(1))
        XCTAssertTrue(secondOutcome.authoritativeDataPublished)
        XCTAssertEqual(repository.chargeBaselineExcludedOwnDays, ["2026-11-02"])
        XCTAssertEqual(repository.chargeBaselineHrvRegimeEpoch, expectedEpoch.timeIntervalSince1970)
        XCTAssertGreaterThan(repository.refreshSeq, before)
        await repository.invalidateTodayHealthSnapshot()
    }

    func testEqualImportedScoreCannotBorrowAComputedExplanation() async throws {
        let store = try await WhoopStore.inMemory()
        let source = Repository.whoopSource
        let computed = source + "-noop"
        let repository = Repository(deviceId: source)
        repository.setStoreForTesting(store)
        try await store.upsertMetricSeries([MetricPoint(
            day: day, key: IntelligenceEngine.chargeBreakdownScoreKey, value: 70)], deviceId: computed)

        repository.todayHealthMetricSources[day] = .init(recovery: source, sleepDuration: nil)
        let imported = await repository.chargeBreakdown(day: day, matching: 70)
        XCTAssertNil(imported)
        repository.todayHealthMetricSources[day] = .init(recovery: computed, sleepDuration: nil)
        let measured = await repository.chargeBreakdown(day: day, matching: 70)
        XCTAssertEqual(measured?.score, 70)
        let mismatched = await repository.chargeBreakdown(day: day, matching: 71)
        XCTAssertNil(mismatched)
    }

    private func publishExact(repository: Repository, store: WhoopStore, now: Date) async throws -> RepositoryRefreshOutcome {
        let template = try XCTUnwrap(repository.todayHealthSnapshot)
        let context = try XCTUnwrap(template.context)
        let civilDay = try CivilDay(key: day)
        let candidate = TodayHealthSnapshot(
            scopeId: template.scopeId, context: context, deviceId: Repository.whoopSource,
            displayDay: day, logicalDay: day, localDay: day,
            generatedAt: Int(now.timeIntervalSince1970),
            rawFrontierTs: max(template.rawFrontierTs ?? 0, Int(now.timeIntervalSince1970)) + 1,
            generation: template.generation, authoritativeMetrics: [], dailyMetric: metric(hrv: 60))
        let saved = try await store.saveTodayHealthSnapshot(candidate)
        XCTAssertTrue(saved)
        let storedValue = try await store.todayHealthSnapshot(scopeId: template.scopeId)
        let stored = try XCTUnwrap(storedValue)
        let projection = try VerifiedHealthProjection(
            contextId: context.identifier, deviceId: Repository.whoopSource,
            generation: stored.generation, logicalDay: civilDay, metrics: [:])
        let receipt = try SnapshotCommitReceipt(
            throughReceiptGeneration: stored.generation, analysisGeneration: stored.generation,
            snapshotGeneration: stored.generation, analyzedDays: [civilDay],
            recordedTimeZoneIdentifier: "UTC", projection: projection)
        _ = try await store.recordVerifiedSnapshotCommit(receipt, now: now)
        return try await repository.publishVerifiedExactDays([civilDay], recordedTimeZoneIdentifier: "UTC", snapshot: receipt)
    }
}
