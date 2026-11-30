#if os(iOS)
import Foundation
import MetricKit

/// One process-wide subscription. iOS gathers the reports; we only append a summary on delivery.
/// All output uses LiveState's existing redaction, bounded history and local persistence.
@MainActor
final class MetricKitLog {
    static let shared = MetricKitLog()

    private weak var live: LiveState?
    private var attached = false
    private var legacySubscriber: AnyObject?
    private var metricTask: Task<Void, Never>?
    private var diagnosticTask: Task<Void, Never>?

    func attach(to live: LiveState) {
        self.live = live
        guard !attached else { return }
        attached = true
        // Xcode 27 ships Swift 6.4 and the new MetricKit API. Older Xcode builds retain the
        // deployment-floor subscriber without referring to SDK types they do not contain.
        #if compiler(>=6.4)
        if #available(iOS 27.0, *) {
            let manager = MetricManager()
            metricTask = Task { [weak self, manager] in
                for await report in manager.metricReports {
                    guard !Task.isCancelled else { break }
                    self?.live?.append(log: MetricKitLine.day(MetricKitReports.day(from: report)))
                }
            }
            diagnosticTask = Task { [weak self, manager] in
                for await report in manager.diagnosticReports {
                    guard !Task.isCancelled else { break }
                    if let line = MetricKitReports.line(from: report) { self?.live?.append(log: line) }
                }
            }
        } else {
            attachLegacySubscriber()
        }
        #else
        attachLegacySubscriber()
        #endif
    }

    @available(iOS, introduced: 17.0, deprecated: 27.0)
    private func attachLegacySubscriber() {
        let subscriber = LegacyMetricKitSubscriber { [weak self] lines in
            guard let live = self?.live else { return }
            for line in lines { live.append(log: line) }
        }
        legacySubscriber = subscriber
        MXMetricManager.shared.add(subscriber)
    }
}

/// The older API can call its subscriber off the main actor. Convert payloads to Sendable strings
/// on that callback, then hand only the strings to the main-actor log sink.
@available(iOS, introduced: 17.0, deprecated: 27.0)
private final class LegacyMetricKitSubscriber: NSObject, MXMetricManagerSubscriber {
    private let emit: @MainActor @Sendable ([String]) -> Void

    init(emit: @escaping @MainActor @Sendable ([String]) -> Void) {
        self.emit = emit
        super.init()
    }

    func didReceive(_ payloads: [MXMetricPayload]) {
        post(payloads.map { MetricKitLine.day(Self.day(from: $0)) })
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        post(payloads.flatMap(Self.lines(from:)))
    }

    private func post(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        let emit = emit
        Task { @MainActor in emit(lines) }
    }

    private static func day(from payload: MXMetricPayload) -> MetricKitLine.Day {
        var day = MetricKitLine.Day(begin: payload.timeStampBegin, end: payload.timeStampEnd,
                                    appVersion: payload.latestApplicationVersion)
        day.includesMultipleAppVersions = payload.includesMultipleApplicationVersions
        day.foreground = payload.applicationTimeMetrics?.cumulativeForegroundTime.converted(to: .seconds).value
        day.background = payload.applicationTimeMetrics?.cumulativeBackgroundTime.converted(to: .seconds).value
        day.cpu = payload.cpuMetrics?.cumulativeCPUTime.converted(to: .seconds).value
        day.peakMemoryBytes = payload.memoryMetrics?.peakMemoryUsage.converted(to: .bytes).value
        day.diskWriteBytes = payload.diskIOMetrics?.cumulativeLogicalWrites.converted(to: .bytes).value
        if let histogram = payload.applicationResponsivenessMetrics?.histogrammedApplicationHangTime {
            var count = 0
            let buckets = histogram.bucketEnumerator
            while let bucket = buckets.nextObject() as? MXHistogramBucket<UnitDuration> { count += bucket.bucketCount }
            day.hangs = count
        }
        if let exits = payload.applicationExitMetrics {
            let foreground = exits.foregroundExitData, background = exits.backgroundExitData
            day.exits = [
                .init(reason: "normal", count: foreground.cumulativeNormalAppExitCount + background.cumulativeNormalAppExitCount),
                .init(reason: "CPU limit", count: background.cumulativeCPUResourceLimitExitCount),
                .init(reason: "memory limit", count: foreground.cumulativeMemoryResourceLimitExitCount
                      + background.cumulativeMemoryResourceLimitExitCount),
                .init(reason: "memory pressure", count: background.cumulativeMemoryPressureExitCount),
                .init(reason: "watchdog", count: foreground.cumulativeAppWatchdogExitCount + background.cumulativeAppWatchdogExitCount),
                .init(reason: "background task timeout", count: background.cumulativeBackgroundTaskAssertionTimeoutExitCount),
                .init(reason: "locked file", count: background.cumulativeSuspendedWithLockedFileExitCount),
                .init(reason: "crash", count: foreground.cumulativeBadAccessExitCount + background.cumulativeBadAccessExitCount
                      + foreground.cumulativeIllegalInstructionExitCount + background.cumulativeIllegalInstructionExitCount
                      + foreground.cumulativeAbnormalExitCount + background.cumulativeAbnormalExitCount),
            ]
        }
        return day
    }

    private static func lines(from payload: MXDiagnosticPayload) -> [String] {
        func line(_ kind: String, _ version: String, _ detail: String) -> String {
            MetricKitLine.diagnostic(kind, appVersion: version, at: payload.timeStampEnd, detail: detail)
        }
        var lines: [String] = []
        for diagnostic in payload.crashDiagnostics ?? [] {
            var detail: [String] = []
            if let type = diagnostic.exceptionType { detail.append("exception type \(type)") }
            if let signal = diagnostic.signal { detail.append("signal \(signal)") }
            if let reason = diagnostic.terminationReason, !reason.isEmpty { detail.append(reason) }
            lines.append(line("crash", diagnostic.applicationVersion,
                              detail.isEmpty ? "no detail" : detail.joined(separator: ", ")))
        }
        for diagnostic in payload.hangDiagnostics ?? [] {
            lines.append(line("hang", diagnostic.applicationVersion,
                              MetricKitLine.duration(diagnostic.hangDuration.converted(to: .seconds).value)))
        }
        for diagnostic in payload.cpuExceptionDiagnostics ?? [] {
            lines.append(line("CPU exception", diagnostic.applicationVersion,
                              "\(MetricKitLine.duration(diagnostic.totalCPUTime.converted(to: .seconds).value)) of CPU in "
                              + MetricKitLine.duration(diagnostic.totalSampledTime.converted(to: .seconds).value)))
        }
        for diagnostic in payload.diskWriteExceptionDiagnostics ?? [] {
            lines.append(line("disk-write exception", diagnostic.applicationVersion,
                              MetricKitLine.bytes(diagnostic.totalWritesCaused.converted(to: .bytes).value)))
        }
        for diagnostic in payload.appLaunchDiagnostics ?? [] {
            lines.append(line("slow launch", diagnostic.applicationVersion,
                              MetricKitLine.duration(diagnostic.launchDuration.converted(to: .seconds).value)))
        }
        return lines
    }
}

#if compiler(>=6.4)
@available(iOS 27.0, *)
private enum MetricKitReports {
    static func day(from report: MetricReport) -> MetricKitLine.Day {
        var day = MetricKitLine.Day(begin: report.timeRange.start, end: report.timeRange.end,
                                    appVersion: report.environment?.latestApplicationVersion ?? "?")
        day.includesMultipleAppVersions = report.environment?.includesMultipleApplicationVersions ?? false
        guard let entry = report.intervalEntries.fullDayEntry else { return day }
        var exits: [MetricKitLine.Exit] = []
        var reportedExits = false
        for result in entry.values {
            switch result {
            case .totalForegroundTime(let metric): day.foreground = metric.value.converted(to: .seconds).value
            case .totalBackgroundTime(let metric): day.background = metric.value.converted(to: .seconds).value
            case .cpuTime(let metric): day.cpu = metric.value.converted(to: .seconds).value
            case .peakMemory(let metric): day.peakMemoryBytes = metric.value.converted(to: .bytes).value
            case .logicalDiskWrites(let metric): day.diskWriteBytes = metric.value.converted(to: .bytes).value
            case .hangTime(let metric): day.hangs = metric.histogram.buckets.reduce(0) { $0 + $1.count }
            case .foregroundTermination(let metric):
                reportedExits = true
                exits += [
                    .init(reason: "foreground normal", count: metric.normalTerminationCount),
                    .init(reason: "foreground memory limit", count: metric.memoryLimitTerminationCount),
                    .init(reason: "foreground watchdog", count: metric.watchdogTerminationCount),
                    .init(reason: "foreground crash", count: metric.badAccessTerminationCount
                          + metric.illegalInstructionTerminationCount + metric.abnormalTerminationCount),
                ]
            case .backgroundTermination(let metric):
                reportedExits = true
                exits += [
                    .init(reason: "background normal", count: metric.normalTerminationCount),
                    .init(reason: "CPU limit", count: metric.highCPUTerminationCount),
                    .init(reason: "background memory limit", count: metric.memoryLimitTerminationCount),
                    .init(reason: "memory pressure", count: metric.systemPressureTerminationCount),
                    .init(reason: "background watchdog", count: metric.watchdogTerminationCount),
                    .init(reason: "background task timeout", count: metric.taskTimeoutTerminationCount),
                    .init(reason: "locked file", count: metric.fileLockTerminationCount),
                    .init(reason: "background crash", count: metric.badAccessTerminationCount
                          + metric.illegalInstructionTerminationCount + metric.abnormalTerminationCount),
                ]
            default: break
            }
        }
        day.exits = reportedExits ? exits : nil
        return day
    }

    static func line(from report: DiagnosticReport) -> String? {
        let kind: String
        let detail: String
        switch report.result {
        case .crash(let diagnostic):
            kind = "crash"
            var parts: [String] = []
            if let type = diagnostic.exceptionType { parts.append("exception type \(type)") }
            if let signal = diagnostic.signal { parts.append("signal \(signal)") }
            if let reason = diagnostic.terminationReason { parts.append(reason.rawValue) }
            detail = parts.isEmpty ? "no detail" : parts.joined(separator: ", ")
        case .hang(let diagnostic):
            kind = "hang"
            detail = MetricKitLine.duration(diagnostic.hangDuration.converted(to: .seconds).value)
        case .cpuException(let diagnostic):
            kind = "CPU exception"
            detail = "\(MetricKitLine.duration(diagnostic.totalCPUTime.converted(to: .seconds).value)) of CPU in "
                + MetricKitLine.duration(diagnostic.totalSampledTime.converted(to: .seconds).value)
        case .diskWriteException(let diagnostic):
            kind = "disk-write exception"
            detail = MetricKitLine.bytes(diagnostic.totalBytesWritten.converted(to: .bytes).value)
        case .appLaunch(let diagnostic):
            kind = "slow launch"
            detail = MetricKitLine.duration(diagnostic.launchDuration.converted(to: .seconds).value)
        case .memoryException:
            kind = "memory exception"
            detail = "memory limit exceeded"
        @unknown default: return nil
        }
        return MetricKitLine.diagnostic(kind, appVersion: report.environment.applicationVersion,
                                        at: report.timeRange.end, detail: detail)
    }
}
#endif
#endif
