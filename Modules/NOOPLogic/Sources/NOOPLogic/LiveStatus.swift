import Foundation

public enum SessionKind: String, Codable, Hashable, Sendable { case heart, workout, lift, sync }

/// Immutable, small state for ActivityKit. The system runs the timers between updates.
public struct LiveStatus: Codable, Hashable, Sendable {
    public var title, detail: String
    public var paused: Bool
    public var elapsed: TimeInterval
    public var asOf: Date
    public var restUntil: Date?
    public var bpm: Int?
    public var measuredAt: Date?
    public private(set) var trace: [SignalPoint]?
    public var metric: Bool
    public var distance: Double?
    public var controlToken: String?
    public var clockDisplay: ClockDisplay?

    public init(title: String, detail: String = "", paused: Bool = false, elapsed: TimeInterval = 0, asOf: Date,
                restUntil: Date? = nil, bpm: Int? = nil, measuredAt: Date? = nil, metric: Bool = true, distance: Double? = nil,
                controlToken: String? = nil, trace: [SignalPoint] = [], clockDisplay: ClockDisplay? = nil) {
        self.clockDisplay = clockDisplay
        self.controlToken = controlToken
        self.title = String(title.prefix(60))
        if detail.count > 80, let split = detail.range(of: " · ", options: .backwards),
           detail[split.lowerBound...].count <= 26 {
            let suffix = detail[split.lowerBound...]
            self.detail = String(detail.prefix(79 - suffix.count)) + "…" + suffix
        } else { self.detail = String(detail.prefix(80)) }
        self.paused = paused
        self.elapsed = elapsed.isFinite ? min(604_800, max(0, elapsed)) : 0
        self.asOf = asOf
        self.restUntil = restUntil
        self.metric = metric
        self.distance = distance.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let bpm, (30...240).contains(bpm), let measuredAt, (-2...20).contains(asOf.timeIntervalSince(measuredAt)) {
            self.bpm = bpm
            self.measuredAt = measuredAt
            if trace.count > 2 {
                let points = trace.suffix(24).filter {
                    (0...90).contains(measuredAt.timeIntervalSince($0.at)) && (30...240).contains($0.value)
                }
                if points.count > 2, points.last?.at == measuredAt,
                   zip(points, points.dropFirst()).allSatisfy({ $0.at < $1.at }) {
                    self.trace = points
                }
            }
        }
    }

    /// The last whole second accepted on ingress is 20. Give the host a
    /// precise invalidation point even if ActivityKit coalesces stale events.
    public var pulseDeadline: Date? {
        bpm == nil ? nil : measuredAt?.addingTimeInterval(21)
    }

    // A workout uses the recorder's shorter window. The eighth second
    // is still valid, so schedule the invalidation just beyond it.
    public static let workoutPulseLifetime: TimeInterval = 8

    public static func workoutPulseExpiry(_ date: Date) -> Date {
        date.addingTimeInterval(workoutPulseLifetime + 0.01)
    }

    public func pulseDeadline(for kind: SessionKind) -> Date? {
        guard kind == .workout || (kind == .lift && restUntil == nil) else { return pulseDeadline }
        return bpm == nil ? nil : measuredAt.map(Self.workoutPulseExpiry)
    }

    /// Re-evaluate at publication time, not just at sample assembly. A
    /// suspended workout can retain a much older asOf than the current time.
    public func checkingPulse(at now: Date, for kind: SessionKind = .heart) -> Self {
        guard let measuredAt, let deadline = pulseDeadline(for: kind) else { return self }
        if kind == .workout || kind == .lift {
            if !paused && (0...Self.workoutPulseLifetime).contains(now.timeIntervalSince(measuredAt)) { return self }
        } else if now < deadline && measuredAt.timeIntervalSince(now) <= 2 {
            return self
        }
        var clean = self
        clean.bpm = nil
        clean.measuredAt = nil
        clean.trace = nil
        return clean
    }

    public static func freshPulse(_ sample: SignalPoint?, at now: Date) -> SignalPoint? {
        guard let sample, (-2...20).contains(now.timeIntervalSince(sample.at)),
              (30...240).contains(sample.value) else { return nil }
        return sample
    }

    public var timerOrigin: Date { asOf.addingTimeInterval(-elapsed) }
    public var stale: Date { pulseDeadline ?? asOf.addingTimeInterval(180) }
    public func expires(for kind: SessionKind) -> Date {
        if kind == .sync { return asOf.addingTimeInterval(75) }
        if kind == .lift, !paused, let restUntil { return min(restUntil, pulseDeadline ?? restUntil) }
        return pulseDeadline(for: kind) ?? stale
    }
    public var controlKey: String {
        controlToken ?? "\(paused ? "pause" : "run").\(Int(restUntil?.timeIntervalSince1970 ?? 0))"
    }

    public func shouldReplace(_ previous: Self, kind: SessionKind) -> Bool {
        if clockDisplay != previous.clockDisplay || controlToken != previous.controlToken || paused != previous.paused || restUntil != previous.restUntil || title != previous.title ||
            detail != previous.detail || metric != previous.metric || (bpm == nil) != (previous.bpm == nil) { return true }
        let training = kind == .workout || kind == .lift
        if training && paused {
            // A paused clock displays whole elapsed seconds, independent of asOf.
            return elapsed.rounded(.down) != previous.elapsed.rounded(.down) || distance != previous.distance
        }
        let age = asOf.timeIntervalSince(previous.asOf)
        if age < 0 { return true }
        if let bpm, let old = previous.bpm {
            // A delayed sensor must not cause a publish for every sample.
            guard age >= (kind == .heart ? 5 : 3) else { return false }
            if training, let measuredAt, let prior = previous.measuredAt, measuredAt > prior,
               asOf.timeIntervalSince(prior) >= Self.workoutPulseLifetime - 2 { return true }
            return age >= 15 || abs(bpm - old) >= 2
        }
        return age >= 90 || (age >= 10 && abs((distance ?? 0) - (previous.distance ?? 0)) >= 50)
    }
}


/// A user-initiated, verified transfer. The strap provides no reliable total.
public struct ManualSync: Equatable, Sendable {
    public let id = UUID()
    public let started: Date
    private let device: UUID
    private var transfer: UUID?
    public private(set) var blocks = 0
    public private(set) var samples = 0
    public private(set) var updated: Date
    private var lastRefresh: Date

    public init(device: UUID, started: Date) {
        self.device = device
        self.started = started
        self.updated = started
        self.lastRefresh = .distantPast
    }

    /// Only distinct committed blocks advance the transfer. UI callers may
    /// show every count, but refresh the Lock Screen at most once per 5s.
    public mutating func committed(device: UUID, transfer: UUID, blocks: Int, samples: Int, at time: Date) -> Bool {
        guard device == self.device, self.transfer == nil || self.transfer == transfer,
              time >= updated, blocks > self.blocks, samples >= self.samples else { return false }
        self.transfer = transfer
        self.blocks = blocks
        self.samples = samples
        self.updated = time
        guard time.timeIntervalSince(lastRefresh) >= 5 else { return false }
        lastRefresh = time
        return true
    }

    public var progress: String {
        switch blocks {
        case 0: "Reading history"
        case 1: "1 block saved"
        default: "\(blocks.formatted()) blocks saved"
        }
    }

    /// Delayed foreground callbacks cannot extend this session.
    public func status(at now: Date) -> LiveStatus? {
        guard (0..<75).contains(now.timeIntervalSince(updated)) else { return nil }
        return LiveStatus(title: "Syncing WHOOP", detail: progress, elapsed: updated.timeIntervalSince(started), asOf: updated)
    }
}
