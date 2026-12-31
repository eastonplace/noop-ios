import Foundation
import Observation
import NOOPBluetooth
import NOOPDeviceTools
import NOOPLogic
import NOOPPipeline
import NOOPStorage

/// Signals with different update rates have different observation owners. A pulse must never redraw all four tabs.
@MainActor @Observable
final class HeartFeed {
    private static let freshness: ClosedRange<TimeInterval> = -2...20
    private(set) var last: SignalPoint?
    var expiresAt: Date? { last?.at.addingTimeInterval(Self.freshness.upperBound + 0.01) }
    private(set) var worn: Bool?
    @ObservationIgnored private(set) var recent = [SignalPoint]()
    @ObservationIgnored private var lastContact = Date.distantPast

    // Strap contact events are stamped in whole seconds. An intervening
    // receipt-time pulse says nothing about contact and cannot veto a removal.
    func record(_ value: StrapSample, now: Date) -> Bool {
        guard value.transport != .historical, Self.freshness.contains(now.timeIntervalSince(value.date)),
              value.date >= lastContact, value.date != lastContact || worn != false else { return false }
        if let observed = value.worn {
            lastContact = value.date
            if worn != observed { worn = observed }
            if !observed {
                last = nil
                recent.removeAll(keepingCapacity: true)
                return false
            }
        }
        guard worn != false, value.date >= (last?.at ?? .distantPast),
              let bpm = value.bpm, (30...240).contains(bpm) else { return false }
        let point = SignalPoint(value.date, Double(bpm))
        guard point != last else { return false }
        last = point
        if let previous = recent.last, point.at.timeIntervalSince(previous.at) > 20 {
            recent.removeAll(keepingCapacity: true)
        }
        if recent.last?.at == point.at { recent.removeLast() }
        if recent.count == 24 { recent.removeFirst() }
        recent.append(point)
        return true
    }
    func clear() {
        last = nil
        worn = nil
        lastContact = .distantPast
        recent.removeAll(keepingCapacity: true)
    }
    #if targetEnvironment(simulator)
    func preview() {
        let now = Date()
        let samples = [74, 73, 75, 78, 79, 78, 76, 78, 82, 86, 84, 83, 80, 79, 76, 77, 75, 74, 76, 79, 80, 79, 77, 78]
        recent = samples.enumerated().map { SignalPoint(now.addingTimeInterval(Double($0.offset - 23)), Double($0.element)) }
        worn = true
        last = recent.last
    }
    #endif
    func bpm(at now: Date) -> Int? {
        guard let last, Self.freshness.contains(now.timeIntervalSince(last.at)), worn != false else { return nil }
        return Int(last.value)
    }
}

@MainActor @Observable
final class Wrist {
    let heart = HeartFeed()
    let tools = DeviceTools()
    private(set) var status: StrapStatus = .idle
    private(set) var battery: Int?
    private(set) var batteryAt: Date?
    private(set) var power = StrapPower()
    /// Timestamp of the last completed transfer. A connection, live reading
    /// or partial progress never counts. A later failure takes display priority.
    private(set) var syncAt: Date?
    private(set) var syncIssue: String?
    private(set) var issue: String?
    private(set) var name: String = "WHOOP"
    private(set) var paired = false
    private(set) var preview = false
    @ObservationIgnored private(set) var radio: StrapClient?
    @ObservationIgnored private var stream: Task<Void, Never>?
    @ObservationIgnored private var sessionID: UUID?
    @ObservationIgnored private var historyWait: BackgroundHistoryWait?
    var verified: Bool { radio != nil && status.verifiedDevice?.id == sessionID && sessionID != nil }
    var connected: Bool { verified || preview }
    var signalIssue: String? {
        guard verified, !busy, heart.worn != false, let radio,
              radio.activeID == sessionID, radio.signal.state != .monitoring else { return nil }
        return "No recent heart rate. Check your strap fit and keep your WHOOP nearby."
    }

    var signalRetryPending: Bool { radio?.signal.state == .requesting }

    func retrySignal() {
        guard signalIssue != nil, let sessionID else { return }
        radio?.retrySignal(for: sessionID)
    }

    var busy: Bool {
        switch status {
        case .scanning, .connecting, .verifying, .syncing: true
        default: false
        }
    }
    var state: String {
        if preview { return "Preview" }
        switch status {
        case .idle: return paired ? "Disconnected" : "Connect WHOOP"
        case .scanning: return "Searching"
        case .connecting: return "Connecting"
        case .verifying: return "Verifying"
        case .reconnecting: return "Reconnecting"
        case .ready: return "Connected"
        case .syncing: return "Syncing"
        case .unavailable: return "Unavailable"
        }
    }

    func stop() {
        cancelBackgroundSync()
        tools.stop()
        stream?.cancel()
        stream = nil
        radio?.disconnect()
        radio = nil
        sessionID = nil
        status = .idle
        battery = nil
        batteryAt = nil
        power = StrapPower()
        syncAt = nil
        syncIssue = nil
        paired = false
        preview = false
        issue = nil
        heart.clear()
    }

    func bind(_ source: SourceSession, launch: Launch, connect: Bool,
              emit: @escaping @MainActor (StrapEvent) -> Void) {
        stop()
        let id = source.source.peripheralID
        sessionID = id
        name = source.source.displayName
        paired = id != nil
        #if targetEnvironment(simulator)
        if let fixture = launch.fixture {
            guard fixture != "empty" && fixture != "onboarding", fixture != "histories" || source.id != "past" else { return }
            name = fixture == "histories" ? source.source.displayName : "WHOOP 4.0"
            paired = true
            preview = fixture != "offline"
            syncAt = Date().addingTimeInterval(preview ? -125 : -9800)
            // The power fixture restores its measured series through cachedBattery.
            // A new mock sync time must never displace its last stored reading.
            if fixture != "power" {
                battery = 78
                batteryAt = syncAt
            }
            if fixture == "charging" || fixture == "attached" {
                name = "WHOOP MG"
                let now = Date(), charging = fixture == "charging"
                battery = 68
                batteryAt = now.addingTimeInterval(-22)
                power = StrapPower(chargingAt: charging ? batteryAt : nil,
                                   pack: .init(level: charging ? 42 : 0, observedAt: now.addingTimeInterval(-174)))
            }
            if launch.previewLive { heart.preview() }
            return
        }
        #endif
        guard !launch.quiet else { return }
        let client = StrapClient(allowsHistory: !source.store.isIsolated) { batch in
            _ = try await source.commit(batch)
        }
        radio = client
        tools.bind(client: client, session: source)
        let events = client.events
        stream = Task { [weak self] in
            for await event in events {
                guard let self, !Task.isCancelled else { return }
                self.tools.receive(event)
                if self.consume(event) { emit(event) }
            }
        }
        if connect, let id { client.start(savedID: id) }
    }

    func bandLevel(at now: Date) -> Int? {
        BandBattery.reading(battery, measured: batteryAt, at: now)
    }

    func cachedBattery(_ rows: [SensorSample], now: Date = Date()) {
        if let row = rows.first, row.timestamp <= now, row.timestamp > (batteryAt ?? .distantPast), (0...100).contains(row.value) {
            battery = Int(row.value.rounded())
            batteryAt = row.timestamp
        }
    }

    private func consume(_ event: StrapEvent) -> Bool {
        switch event {
        case .status(let next):
            if let active = next.verifiedDevice, active.id != sessionID { return false }
            let wasVerified = verified
            if case .unavailable(let reason) = status, issue == reason,
               next == .idle || next == .scanning { issue = nil }
            status = next
            if !verified { heart.clear(); power = StrapPower() }
            else if !wasVerified { issue = nil }
            if case .unavailable(let reason) = next { issue = reason }
            if let historyWait {
                switch next {
                case .ready, .syncing: historyWait.connected()
                case .reconnecting: historyWait.reconnecting()
                case .unavailable, .idle: historyWait.cancel()
                case .connecting, .verifying, .scanning: break
                }
            }
        case .discovered: return false // The picker observes the live search directly.
        case .powerChanged:
            guard verified, let radio, radio.activeID == sessionID else { return false }
            power = radio.power
            return false
        case .battery(let reading):
            guard verified, reading.deviceID == sessionID, radio?.isCurrent(reading) == true,
                  (0...100).contains(reading.level), reading.observedAt <= Date(),
                  reading.observedAt >= (batteryAt ?? .distantPast) else { return false }
            battery = reading.level
            batteryAt = reading.observedAt
        case .issue(let reason): issue = reason
        case .sample(let sample):
            guard sample.deviceID == sessionID, verified else { return false }
            let prior = heart.worn
            let changed = heart.record(sample, now: Date())
            return changed || prior != heart.worn
        case .syncFailed(let id, let failure):
            guard id == sessionID, verified, radio?.allowsHistory == true else { return false }
            // An interruption is followed by a reconnect or terminal status.
            // Keep waiting through the client's own scheduled retries.
            if historyWait != nil, failure != .interrupted, radio?.syncPending != true {
                cancelBackgroundSync()
            }
            syncIssue = failure.message
            tools.receive(.issue(failure.message))
        case .synced(let id, let date):
            guard id == sessionID, verified, radio?.allowsHistory == true else { return false }
            syncAt = date
            syncIssue = nil
            historyWait?.synced()
        case .tap(let id, _), .alarm(let id, _): return id == sessionID && verified
        }
        return true
    }

    func find() { radio?.scan() }
    func stopSearch() { radio?.stopScanning(reset: true) }
    func reconnect() { if let sessionID { radio?.connect(sessionID) } }
    func disconnect() {
        cancelBackgroundSync()
        radio?.disconnect()
    }

    func cancelBackgroundSync() { historyWait?.cancel() }

    /// Join a pending transfer through the existing, source-checked event stream.
    /// The radio owns connection, retry policy and outstanding durable commits.
    func backgroundSync() async -> Bool {
        guard historyWait == nil, let client = radio, client.allowsHistory, paired, let id = sessionID,
              !Task.isCancelled else { return false }
        if case .unavailable = client.status { return false }
        let waiter = BackgroundHistoryWait()
        historyWait = waiter
        defer { historyWait = nil }
        let result = await waiter.wait(verified: verified, request: {
            guard client === self.radio, self.verified, client.activeID == id,
                  client.backgroundHistoryEligible else { return .blocked }
            if client.syncIfDue() { return .pending }
            return self.syncIssue == nil ? .current : .blocked
        }, flush: { await client.flushLive() })
        return result && client === radio && sessionID == id && !Task.isCancelled
    }
}

/// One per scheduled sync. No timers run between jobs or in response to live
/// samples. A deadline bounds even silent radio, reconnect and storage stalls.
@MainActor
final class BackgroundHistoryWait {
    enum Admission { case blocked, current, pending }
    private enum Event { case connected, reconnecting, synced, flushed(Bool) }
    private enum Phase { case connecting, transferring, flushing }
    private let events = AsyncStream.makeStream(of: Event.self)
    private var stopped = false

    func connected() { events.continuation.yield(.connected) }
    func reconnecting() { events.continuation.yield(.reconnecting) }
    func synced() { events.continuation.yield(.synced) }
    func cancel() {
        stopped = true
        events.continuation.finish()
    }

    func wait(verified: Bool = false, connectionLimit: Duration = .seconds(15), totalLimit: Duration = .seconds(240),
              flushLimit: Duration = .seconds(10), request: () -> Admission,
              flush: @escaping @MainActor () async -> Bool) async -> Bool {
        guard !Task.isCancelled, !stopped else { return false }
        let deadline = ContinuousClock.now.advanced(by: totalLimit)
        var timer: Task<Void, Never>?
        var writer: Task<Void, Never>?
        var phase = Phase.connecting
        func arm(_ limit: Duration) {
            timer?.cancel()
            let until = min(deadline, ContinuousClock.now.advanced(by: limit))
            timer = Task { [weak self] in
                do { try await Task.sleep(until: until, clock: .continuous) } catch { return }
                if !Task.isCancelled { self?.cancel() }
            }
        }
        defer {
            timer?.cancel()
            writer?.cancel()
            cancel()
        }
        if verified { connected() } else { arm(connectionLimit) }
        for await event in events.stream {
            guard !Task.isCancelled, !stopped, ContinuousClock.now < deadline else { return false }
            switch event {
            case .connected where phase == .connecting:
                switch request() {
                case .blocked: return false
                case .current: return true
                case .pending:
                    phase = .transferring
                    arm(totalLimit)
                }
            case .reconnecting where phase == .transferring:
                phase = .connecting
                arm(connectionLimit)
            case .synced where phase != .flushing:
                phase = .flushing
                arm(flushLimit)
                let signal = events.continuation
                writer = Task {
                    guard !Task.isCancelled else { return }
                    signal.yield(.flushed(await flush()))
                }
            case .flushed(let success): return success
            default: break
            }
        }
        return false
    }
}
