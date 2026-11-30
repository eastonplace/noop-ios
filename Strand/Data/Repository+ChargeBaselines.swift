import Foundation
import StrandAnalytics
import WhoopStore

extension Repository {
    /// The same source-separated, preceding-day rule used by the engine. Published vital rows already
    /// retain imported and computed values separately across narrow refreshes. Wearable-import folds
    /// stored in the computed namespace remain excluded, as they are in IntelligenceEngine.
    func chargeBaselines(asOf day: String) -> ChargeBaselines.Resolved {
        ChargeBaselines.resolve(
            imported: vitalRows.filter { $0.source == .whoopImport }.map(\.metric),
            own: vitalRows.filter {
                $0.source == .noopComputed && !chargeBaselineExcludedOwnDays.contains($0.metric.day)
            }.map(\.metric),
            asOf: day, hrvEpoch: Baselines.hrvBaselineEpoch(),
            recoveryEpoch: Baselines.recoveryBaselineEpoch(), hrvRegimeEpoch: chargeBaselineHrvRegimeEpoch)
    }

    func chargeCalibrationNights(asOf day: String, hasRecovery: Bool) -> Int? {
        guard !hasRecovery else { return nil }
        // Apple Watch uses its own SDNN scoring model. Preserve that existing calibration path.
        let hasStrapHistory = vitalRows.contains {
            ($0.source == .whoopImport || $0.source == .noopComputed) && $0.metric.avgHrv != nil
        }
        guard hasStrapHistory else {
            return RecoveryScorer.calibrationNights(nightlyHrv: days.map(\.avgHrv),
                                                    dayKeys: days.map(\.day), hasRecovery: false)
        }
        let baseline = chargeBaselines(asOf: day).hrv
        return baseline.nValid < Baselines.minNightsSeed ? baseline.nValid : nil
    }

    /// Read the engine's stored explanation for the displayed score. A breakdown from another source
    /// or a previous recomputation must not be rebuilt against today's different baseline.
    func chargeBreakdown(day: String, matching score: Double) async -> IntelligenceEngine.StoredChargeBreakdown? {
        guard let sourceId = todayHealthMetricSources[day]?.recovery,
              computedReadIds.contains(sourceId), let store = await storeHandle() else { return nil }
        var points: [MetricPoint] = []
        do {
            for key in IntelligenceEngine.chargeBreakdownKeys {
                points += try await store.metricSeries(deviceId: sourceId, key: key, from: day, to: day)
            }
        } catch { return nil }
        guard todayHealthMetricSources[day]?.recovery == sourceId,
              let result = IntelligenceEngine.chargeBreakdown(day: day, points: points),
              abs(result.score - score) < 0.001 else { return nil }
        return result
    }
}
