import Foundation
import Observation
import NOOPBluetooth
import NOOPPipeline

extension SyncPolicy {
    init(defaults: UserDefaults) {
        self.init(powerSaving: defaults.bool(forKey: "noopPowerSaving"),
                  hourly: defaults.bool(forKey: "noopLowRefresh"),
                  threshold: defaults.integer(forKey: "noopPowerSavingBatteryPct"),
                  minutes: defaults.integer(forKey: "noop3.backgroundMinutes"))
        alwaysLive = defaults.bool(forKey: "noop3.alwaysLive")
    }

    func persist(_ defaults: UserDefaults) {
        defaults.set(powerSaving, forKey: "noopPowerSaving")
        defaults.set(hourly, forKey: "noopLowRefresh")
        defaults.set(threshold, forKey: "noopPowerSavingBatteryPct")
        defaults.set(alwaysLive, forKey: "noop3.alwaysLive")
        defaults.set(minutes, forKey: "noop3.backgroundMinutes")
    }
}

enum EventLabel: String, Sendable {
    case idle = "Disconnected", scanning = "Searching", connecting = "Connecting"
    case verifying = "Checking connection", ready = "Verified", syncing = "Sync started"
    case reconnecting = "Reconnecting", unavailable = "Bluetooth or WHOOP unavailable"
    case complete = "Sync completed", issue = "Connection or command issue"
    case alarmPending = "Alarm requested", alarmVerified = "Alarm read back"
    case alarmFailed = "Alarm unconfirmed", fired = "Alarm event received"
    case tap = "Tap received"
    case timeout = "Connection timed out", failed = "Could not connect", lost = "Link lost"

    init(issue: String) {
        switch StrapLinkIssue(rawValue: issue) {
        case .timedOut: self = .timeout
        case .failed: self = .failed
        case .disconnected: self = .lost
        case nil: self = .issue
        }
    }

    init?(_ status: StrapStatus, for device: UUID?) {
        switch status {
        case .idle: self = .idle
        case .scanning: self = .scanning
        case .connecting(let id) where id == device: self = .connecting
        case .verifying(let item) where item.id == device: self = .verifying
        case .ready(let item) where item.id == device: self = .ready
        case .syncing(let item) where item.id == device: self = .syncing
        case .reconnecting(let id) where id == device: self = .reconnecting
        case .unavailable: self = .unavailable
        default: return nil
        }
    }

    var shareable: Bool {
        switch self {
        case .tap, .alarmPending, .alarmVerified, .alarmFailed, .fired: false
        default: true
        }
    }
}

struct LogEntry: Identifiable {
    let id = UUID()
    let at: Date
    let label: EventLabel
}

struct ConnectionLog {
    private(set) var rows = [LogEntry]()
    mutating func add(_ label: EventLabel, at date: Date) {
        if rows.count == 64 { rows.removeFirst() }
        rows.append(LogEntry(at: date, label: label))
    }

    // Export is built only from fixed labels and relative durations. No
    // Bluetooth strings, exact wall times, health readings or identifiers.
    func report(family: StrapFamily?, policy: SyncPolicy) -> String {
        let safe = rows.filter(\.label.shareable)
        var lines = ["NOOP • Connection summary", family?.title ?? "Model unavailable",
                     "Background interval \(policy.minutes) min",
                     "Power saving \(policy.powerSaving ? "on" : "off")"]
        if let start = safe.first?.at {
            for row in safe {
                let offset = Int(max(0, row.at.timeIntervalSince(start)))
                lines.append("+\(offset)s  \(row.label.rawValue)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

@Observable @MainActor
public final class DeviceTools {
    @ObservationIgnored private weak var client: StrapClient?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var session: SourceSession?
    @ObservationIgnored private var active: SpotCheck?
    @ObservationIgnored private var started: ContinuousClock.Instant?
    @ObservationIgnored private var worn: Bool?
    private(set) var bound = UUID()
    private(set) var status = EventLabel.idle
    private(set) var verified = false
    private(set) var family: StrapFamily?
    private(set) var log = ConnectionLog()
    private(set) var battery: Int?
    @ObservationIgnored private var batteryAt = Date.distantPast
    @ObservationIgnored private(set) var lastPulse: Date?
    @ObservationIgnored private(set) var lastBeat: Date?
    private(set) var lastSync: Date?
    private(set) var running = false
    private(set) var remaining = SpotCheck.seconds
    private(set) var count = 0
    private(set) var result: CheckResult?
    private(set) var saved = [CheckResult]()
    private(set) var savedCurrent = false
    private(set) var more = false
    private(set) var busy = false
    private(set) var problem: String?

    public var backgroundMinutes: Int { policy.backgroundMinutes(battery: battery) }
    public var alwaysLive: Bool { policy.alwaysLive }
    var paused: Bool { client?.signal.paused == true }

    var policy: SyncPolicy {
        didSet {
            guard policy != oldValue else { return }
            policy.persist(defaults)
            client?.setSyncPolicy(policy)
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.policy = SyncPolicy(defaults: defaults)
    }

    public func bind(client: StrapClient, session: SourceSession) {
        stop()
        self.session = session
        self.client = client
        client.setSyncPolicy(policy)
        receive(.status(client.status))
    }

    func coverage(_ hours: ScopeHours) async throws -> SignalCoverage {
        guard let session else { throw CancellationError() }
        let owner = bound
        let coverage = try await SignalCoverage.read(hours, in: session, at: .now)
        guard owner == bound else { throw CancellationError() }
        return coverage
    }

    public func stop() {
        cancel()
        bound = UUID()
        session = nil
        client = nil
        status = .idle
        verified = false
        family = nil
        worn = nil
        log = ConnectionLog()
        battery = nil
        batteryAt = .distantPast
        lastPulse = nil
        lastBeat = nil
        lastSync = nil
        saved = []
        more = false
        busy = false
    }

    public func receive(_ event: StrapEvent) {
        guard let session, let client else { return }
        let owner = session.source.peripheralID
        let now = Date()
        if case .status(let state) = event {
            guard let label = EventLabel(state, for: owner) else { return }
            status = label
            log.add(label, at: now)
            verified = owner != nil && state.verifiedDevice?.id == owner && client.activeID == owner
            if verified { family = state.verifiedDevice?.family }
            else {
                lastPulse = nil
                lastBeat = nil
                battery = nil
                batteryAt = .distantPast
                worn = nil
                if running { cancel("The connection changed. Reconnect and try again.") }
            }
            return
        }
        if case .issue(let message) = event { log.add(EventLabel(issue: message), at: now); return }
        guard let owner, verified, client.activeID == owner else { return }
        switch event {
        case .sample(let sample) where sample.deviceID == owner && sample.family == family:
            guard sample.transport != .historical, (-1...3).contains(now.timeIntervalSince(sample.date)) else { return }
            if let flag = sample.worn { worn = flag }
            if worn == false {
                lastPulse = nil
                lastBeat = nil
                if running { cancel("WHOOP reported it was off your wrist.") }
                return
            }
            if sample.bpm != nil { lastPulse = sample.date }
            guard !sample.rr.isEmpty else { return }
            lastBeat = sample.date
            if let started { active?.append(sample, elapsed: elapsed(since: started)) }
        case .battery(let reading) where reading.deviceID == owner:
            guard client.isCurrent(reading), reading.observedAt >= batteryAt,
                  (0...100).contains(reading.level) else { return }
            battery = reading.level
            batteryAt = reading.observedAt
        case .synced(let id, let date) where id == owner:
            lastSync = date
            log.add(.complete, at: now)
        case .tap(let id, _) where id == owner: log.add(.tap, at: now)
        case .alarm(let id, let event) where id == owner:
            switch event {
            case .confirmed: log.add(.alarmVerified, at: now)
            case .unverified: log.add(.alarmFailed, at: now)
            case .pending: log.add(.alarmPending, at: now)
            case .fired: log.add(.fired, at: now)
            }
        default: break
        }
    }

    func clearLog() { log = ConnectionLog() }

    func workload(reset: Bool = false) -> StrapWorkload? {
        guard let client else { return nil }
        if reset { client.resetWorkload() }
        return client.workload
    }

    private func elapsed(since start: ContinuousClock.Instant) -> Double {
        let value = start.duration(to: .now).components
        return Double(value.seconds) + Double(value.attoseconds) / 1e18
    }

    func begin() {
        guard !running, !busy else { return }
        cancel()
        guard let owner = session?.source.peripheralID, verified, client?.activeID == owner, worn != false else {
            problem = "Connect WHOOP and wear it on your wrist first."
            return
        }
        started = .now
        active = SpotCheck(device: owner, start: Date())
        running = true
        client?.setSpotCheck(true)
    }

    func tick() {
        guard let started, let active else { return }
        guard client?.activeID == active.device else { cancel("Reconnect WHOOP to try again."); return }
        let seconds = elapsed(since: started)
        remaining = max(0, SpotCheck.seconds - Int(seconds))
        count = active.beats.count
        if remaining == 0 {
            let summary = active.finish()
            cancel(summary == nil ? "Too few usable beat intervals. Check the fit and try again." : nil)
            result = summary
        }
    }

    func cancel(_ reason: String? = nil) {
        started = nil
        active = nil
        if running { client?.setSpotCheck(false) }
        running = false
        remaining = SpotCheck.seconds
        count = 0
        problem = reason
        result = nil
        savedCurrent = false
    }

    enum ArchiveAction { case load, older, save, delete(CheckResult) }

    func history(_ action: ArchiveAction) async {
        guard let session, !busy else { return }
        let generation = bound
        busy = true
        defer { if generation == bound { busy = false } }
        do {
            var after: CheckResult?
            switch action {
            case .load: break
            case .older: after = saved.last
            case .save:
                guard let current = result, !savedCurrent else { return }
                try await current.save(in: session)
                guard generation == bound, result?.id == current.id else { return }
                savedCurrent = true
            case .delete(let entry):
                try await entry.delete(in: session)
                guard generation == bound else { return }
                if entry.id == result?.id { cancel() }
            }
            let page = try await CheckResult.recent(in: session, after: after)
            guard generation == bound else { return }
            saved = after == nil ? page : saved + page
            more = page.count == 20
        } catch {
            if generation == bound && !Task.isCancelled { problem = "Couldn’t update the saved checks. Try again." }
        }
    }
}
