import Foundation
import NOOPBluetooth
import NOOPMetrics
import NOOPPipeline

/// A short RR measurement is deliberately outside the daily scoring path.
struct CheckResult: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let date: Date
    let rmssd: Double
    let meanRate: Double
    let intervals: Int
    let transport: StrapSample.Transport

    private static let group = "spot.hrv"
    private var key: String {
        // Ascending keyset scans yield the most recent entries first.
        let epoch = min(9_999_999_999, max(0, date.timeIntervalSince1970))
        return String(format: "%010lld-", 9_999_999_999 - Int64(epoch)) + id.uuidString
    }
    func save(in session: SourceSession) async throws {
        try await session.save(self, in: Self.group, for: key)
    }
    func delete(in session: SourceSession) async throws {
        try await session.set(nil, in: Self.group, for: key)
    }
    static func recent(in session: SourceSession, after: Self? = nil) async throws -> [Self] {
        try await session.check()
        let keys = try await session.store.blobIDs(namespace: group, source: session.id, after: after?.key ?? "", limit: 20)
        var output: [Self] = []
        for key in keys {
            guard let row = try await session.load(Self.self, in: group, for: key),
                  row.key == key, row.rmssd.isFinite, row.meanRate.isFinite else { continue }
            output.append(row)
        }
        return output
    }
}

struct SpotCheck {
    static let seconds = 60
    let device: UUID
    let start: Date
    private(set) var channel: StrapSample.Transport?
    private(set) var beats = [Double]()
    private var first: Double?
    private var last: Double?
    private var latest: Date?
    private var overflow = false

    init(device: UUID, start: Date) {
        self.device = device
        self.start = start
        beats.reserveCapacity(120)
    }

    /// A single transport owns a capture. Identical consecutive RR values can
    /// be real. Preserve their order and reject duplicate notifications by time.
    mutating func append(_ sample: StrapSample, elapsed: Double) {
        guard !overflow, sample.deviceID == device, sample.worn != false, !sample.rr.isEmpty,
              sample.transport == .standard || sample.transport == .realtime,
              channel == nil || channel == sample.transport,
              sample.date > (latest ?? .distantPast), sample.date >= start,
              (0..<60).contains(elapsed), abs(sample.date.timeIntervalSince(start) - elapsed) <= 2,
              sample.date.timeIntervalSince(start) < 60 else { return }
        guard beats.count + sample.rr.count < 300 else { overflow = true; return }
        if let last, elapsed - last > 3 { beats.append(0) } // break pairs across dropouts
        if first == nil { first = elapsed }
        channel = sample.transport
        latest = sample.date
        last = elapsed
        beats.append(contentsOf: sample.rr.map(Double.init))
    }

    func finish() -> CheckResult? {
        let valid = beats.filter { (300...2000).contains($0) }
        let duration = valid.reduce(0, +)
        guard !overflow, let channel, let first, let last, last - first >= 45,
              valid.count >= 30, valid.count * 5 >= beats.count * 4,
              (45_000...64_000).contains(duration),
              let score = BeatAnalysis.rmssd(milliseconds: beats) else { return nil }
        return CheckResult(id: UUID(), date: start, rmssd: score, meanRate: 60_000 * Double(valid.count) / duration,
                           intervals: valid.count, transport: channel)
    }
}
