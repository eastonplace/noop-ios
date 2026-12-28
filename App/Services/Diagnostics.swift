import Foundation
import MetricKit
import Observation
import OSLog

/// One bounded aggregate. No raw health data, call stacks, network transport or device identifiers.
final class Diagnostics: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = Diagnostics()
    private static let logger = Logger(subsystem: "com.eastonplace.noop", category: "Runtime")
    static let signposts = OSSignposter(logger: logger)
    static func log(_ message: String) { logger.notice("\(message, privacy: .public)") }
    static let recordKey = "noop3.metrics.latest"
    func start() { MXMetricManager.shared.add(self) }
    func didReceive(_ payloads: [MXMetricPayload]) {
        guard let value = payloads.last else { return }
        var result: [String: Double] = ["to": value.timeStampEnd.timeIntervalSince1970]
        result["cpu"] = value.cpuMetrics?.cumulativeCPUTime.converted(to: .seconds).value
        result["memory"] = value.memoryMetrics?.peakMemoryUsage.converted(to: .megabytes).value
        result["foreground"] = value.applicationTimeMetrics?.cumulativeForegroundTime.converted(to: .seconds).value
        result["background"] = value.applicationTimeMetrics?.cumulativeBackgroundTime.converted(to: .seconds).value
        UserDefaults.standard.set(result, forKey: Self.recordKey)
    }
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard let payload = payloads.last else { return }
        let counts = ["hangs": payload.hangDiagnostics?.count ?? 0, "crashes": payload.crashDiagnostics?.count ?? 0]
        UserDefaults.standard.set(counts, forKey: Self.recordKey + ".diagnostic")
    }
}
