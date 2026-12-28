#if targetEnvironment(simulator)
import Darwin
import Foundation
import QuartzCore

// Appended only to disposable Release simulator sources. No timers run between taps.
@MainActor private final class NOOPFrameProbe: NSObject {
    private static let enabled = CommandLine.arguments.contains("__LAB_FLAG__")
    private static let output = FileManager.default.temporaryDirectory.appendingPathComponent("noop-frame-probe.csv")
    private static var csv = "revision,tap,tab,callback_ns,window_ns,cpu_us\n"
    private static var pending = false
    private static var index = 0

    private let start: UInt64
    private let initialCPU: Int64
    private let tab: String
    private var callback: UInt64?
    private var sample: (UInt64, Int64)?

    private init(start: UInt64, tab: String) {
        self.start = start
        initialCPU = Self.cpu()
        self.tab = tab
    }

    static func tap(_ tag: Int) {
        let start = DispatchTime.now().uptimeNanoseconds
        guard enabled else { return }
        precondition(!pending, "Overlapping frame probe windows")
        pending = true
        let probe = NOOPFrameProbe(start: start, tab: [0: "Today", 1: "Trends", 2: "Sleep"][tag] ?? "Unknown")
        // Sample off the main thread so a blocked UI cannot stretch one app's CPU window.
        let deadline = DispatchTime(uptimeNanoseconds: start + 100_000_000)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: deadline) {
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let cpu = Self.cpu()
            DispatchQueue.main.async {
                probe.sample = (elapsed, cpu)
                probe.record()
            }
        }
        let link = CADisplayLink(target: probe, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ link: CADisplayLink) {
        callback = DispatchTime.now().uptimeNanoseconds - start
        link.invalidate()
        record()
    }

    private nonisolated static func cpu() -> Int64 {
        var usage = rusage()
        precondition(getrusage(RUSAGE_SELF, &usage) == 0, "getrusage unavailable")
        let seconds = usage.ru_utime.tv_sec + usage.ru_stime.tv_sec
        return Int64(seconds) * 1_000_000 + Int64(usage.ru_utime.tv_usec) + Int64(usage.ru_stime.tv_usec)
    }

    private func record() {
        guard let callback, let (window, cpu) = sample else { return }
        Self.index += 1
        Self.csv += "__REVISION__,\(Self.index),\(tab),\(callback),\(window),\(cpu - initialCPU)\n"
        do {
            try Self.csv.write(to: Self.output, atomically: true, encoding: .utf8)
        } catch {
            preconditionFailure("Frame probe write failed")
        }
        Self.pending = false
    }
}
#endif
