import Foundation
import Observation

/// Discovery can run alongside a verified connection. Never replace the
/// connection state to tell a picker that a search is running.
@MainActor @Observable
public final class StrapSearch {
    public enum Phase: Sendable { case idle, waiting, searching, stopped, finished }
    public fileprivate(set) var phase: Phase = .idle
    public fileprivate(set) var devices: [StrapDevice] = []
    public var active: Bool { phase == .waiting || phase == .searching }

    fileprivate func record(_ device: StrapDevice) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            if devices[index] != device { devices[index] = device }
        } else if devices.count < 64 {
            devices.append(device)
        }
    }
}

/// The client is intentionally inert until start or an explicit scan/connect.
/// Consume events for UI state only. Storage must use the separate commit callback.
@MainActor
public final class StrapClient {
    /// Fixed for this client and its source, including all restored connections.
    public let allowsHistory: Bool
    public let events: AsyncStream<StrapEvent>
    public private(set) var status: StrapStatus = .idle
    /// Fired after a durable history commit and its Bluetooth write completion.
    /// Includes automatic and manual transfers. Use .synced for attempt completion.
    public var onSyncProgress: (@MainActor (StrapSyncProgress) -> Void)?
    /// Fired once per successfully stored live batch while its original link is current.
    /// The argument is the device ID. Keep this callback short so the writer can drain.
    public var onLiveCommit: (@MainActor (UUID) -> Void)?
    public let broadcastStatus = BroadcastStatus()
    public let signal = LiveSignal()
    let stream: AsyncStream<StrapEvent>.Continuation
    let radio: any Radio
    let commit: StrapCommit
    let now: () -> Date
    var ledger = WorkloadLedger()
    var current: Connection?
    var background = false
    var workout = false
    var spotCheck = false
    public var requiresLiveHeart: (@MainActor () -> Bool)?
    private(set) var historyHeld = false
    var syncPolicy = SyncPolicy()
    var broadcast: (UUID, Bool)?
    var sequence: UInt8 = 1
    var ticket: UInt64 = 0
    struct LiveRun {
        let link: UUID
        var samples: [StrapSample]
    }
    var livePending: [LiveRun] = []
    var liveQueued = 0
    var liveWriter: Task<Void, Error>?
    var liveInFlight: LiveRun?
    private var quiescent = false
    private var drainWaiters = 0
    private var desired: UUID?
    private var running = false
    private var powered = false
    public let search = StrapSearch()
    private var retries = 0
    private var shortLinks = ShortLinkBackoff()
    private var scanStop: Task<Void, Never>?
    private var reconnect: (task: Task<Void, Never>, handoff: Bool)?

    public convenience init(allowsHistory: Bool = true, commit: @escaping StrapCommit) {
        self.init(radio: AppleRadio(), now: Date.init, allowsHistory: allowsHistory, commit: commit)
    }

    init(radio: any Radio, now: @escaping () -> Date, allowsHistory: Bool = true, commit: @escaping StrapCommit) {
        self.allowsHistory = allowsHistory
        self.radio = radio
        self.now = now
        self.commit = commit
        (events, stream) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(256))
        radio.receive = { [weak self] in self?.handle($0) }
    }

    deinit { stream.finish() }

    public func start(savedID: UUID?) {
        guard !quiescent else { return }
        if running {
            if let savedID, desired != savedID { connect(savedID) }
            return
        }
        desired = savedID
        running = true
        radio.start()
    }

    public func scan() {
        guard !quiescent, !search.active else { return }
        if !running { start(savedID: nil) }
        search.devices.removeAll()
        beginSearch()
    }

    private func beginSearch() {
        search.phase = powered ? .searching : .waiting
        scanStop?.cancel()
        scanStop = later(20) { $0.finishSearch() }
        guard powered else { return }
        if current == nil && desired == nil { transition(.scanning) }
        radio.scan(true)
    }

    public func stopScanning(reset: Bool = false) {
        if search.phase != .idle {
            search.phase = reset ? .idle : .stopped
            search.devices.removeAll()
        }
        endSearch()
    }

    func finishSearch() {
        guard search.active else { return }
        search.phase = .finished
        endSearch()
    }

    private func endSearch() {
        scanStop?.cancel()
        scanStop = nil
        radio.scan(false)
        if status == .scanning { transition(.idle) }
    }

    public func connect(_ id: UUID) {
        guard !quiescent else { return }
        stopScanning(reset: true)
        if desired == id, current != nil { return }
        shortLinks = ShortLinkBackoff()
        retries = 0
        if !running { start(savedID: id); return }
        if desired != id { broadcast = nil }
        retire()
        if desired != id { resetWorkload() }
        desired = id
        beginAttempt()
    }

    public func disconnect() {
        desired = nil
        broadcast = nil
        shortLinks = ShortLinkBackoff()
        retries = 0
        stopScanning(reset: true)
        retire()
        transition(.idle)
    }

    /// Join the active writer or, if it already failed, make one drain
    /// attempt with the retained batch. Cancellation never clears samples.
    @discardableResult public func flushLive() async -> Bool {
        startLiveWriter()
        guard let writer = liveWriter else { return true }
        do { try await writer.value; return true }
        catch { return false }
    }

    /// Disconnect and fence reconnects before revoking this client's source.
    /// A failure retains the original batch for retry. The fence stays up on
    /// both success and failure, including when the caller was cancelled.
    public func quiesce() async throws {
        drainWaiters += 1
        defer { drainWaiters -= 1 }
        if !quiescent {
            quiescent = true
            disconnect()
        }
        startLiveWriter()
        try await liveWriter?.value
        try Task.checkCancellation()
    }

    /// Only after abandoning a switch, with the original source still valid.
    /// The caller may then explicitly scan or reconnect.
    public func resumeAfterQuiesce() {
        guard drainWaiters == 0 else { return }
        quiescent = false
    }

    /// A false result from syncIfDue only means “not due” on an eligible link.
    public var backgroundHistoryEligible: Bool {
        allowsHistory && !historyHeld && !workout && ready != nil && !quiescent
    }

    /// Track an actual transfer or its scheduled start or retry. An attempt
    /// to connect alone does not count as a transfer.
    public var syncPending: Bool {
        guard let c = ready else { return false }
        return c.history != nil || c.autoSync?.isCancelled == false
    }

    /// Set before awaiting workout restoration. Keep the radio, battery and
    /// live stream available but admit no new transfers (including manual).
    /// A transfer already on the wire retains its durable commit/ACK contract.
    public func holdAutomaticHistory(_ value: Bool) {
        guard allowsHistory, historyHeld != value else { return }
        historyHeld = value
        refreshHeartDemand()
        guard let c = ready else { return }
        if value {
            c.autoSync?.cancel()
            c.autoSync = nil
        } else {
            scheduleInitialSync(c)
        }
        scheduleMaintenance(c)
    }

    @discardableResult public func sync() -> Bool {
        guard allowsHistory, !historyHeld else { return false }
        guard let c = ready else {
            if powered, desired != nil, current == nil { retries = 0; beginAttempt() }
            else { issue("Waiting for a verified WHOOP connection.") }
            return false
        }
        requestHistory(c)
        return syncPending
    }

    public func refreshBattery() {
        guard let c = ready else { return }
        if c.device?.family == .whoop5, radio.readBattery(c.link) {
            c.lastBatteryRequest = .now
        } else if !c.contains(.battery) { enqueue(c, [.battery]) }
    }

    public func setAlarm(_ date: Date?) {
        guard let c = ready, let device = c.device else {
            issue("Alarm not confirmed. Connect your WHOOP first.")
            if let desired { stream.yield(.alarm(desired, .unverified)) }
            return
        }
        var target: UInt32?
        if let date {
            let epoch = date.timeIntervalSince1970.rounded(.down)
            guard epoch > now().timeIntervalSince1970, epoch <= Double(UInt32.max) else {
                issue("Choose a future alarm time.")
                stream.yield(.alarm(device.id, .unverified))
                return
            }
            target = UInt32(epoch)
        }
        if let prior = c.alarm, prior.target == target { return }
        stream.yield(.alarm(device.id, .pending(date)))
        arm(c, target: target, retry: false)
    }

    /// Workout crossing only. Never queue behind another request, invoke the
    /// legacy alarm command or retry a missed cue after the opportunity passes.
    public func cueZone(top: Bool, owner: UUID, pulse: Date) {
        guard workout, !quiescent, let c = ready, c.id == owner,
              c.worn == true, c.latestPulse == pulse, (0...3).contains(now().timeIntervalSince(pulse)),
              c.lastLive.duration(to: .now) <= .seconds(3),
              c.lastBuzz.duration(to: .now) >= .seconds(2), c.history == nil, c.alarm == nil,
              c.writing == nil, c.sendDelay == nil, c.queue.isEmpty else { return }
        c.lastBuzz = .now
        enqueue(c, [.zone(top: top)])
    }

    public func buzz() {
        guard let c = ready else { issue("Connect your WHOOP to buzz."); return }
        guard !c.contains(.buzz), !c.contains(.legacyBuzz),
              c.lastBuzz.duration(to: .now) >= .seconds(2) else { return }
        c.lastBuzz = .now
        enqueue(c, c.device?.family == .whoop4 ? [.buzz, .legacyBuzz] : [.buzz])
    }

    public func setBroadcast(_ enabled: Bool) {
        guard let desired else { issue("Choose a WHOOP before changing HR broadcast."); return }
        guard !enabled || ready?.id == desired else {
            issue("Connect your WHOOP before starting HR broadcast.")
            return
        }
        broadcast = (desired, enabled)
        broadcastStatus.update(.requested, target: enabled)
        guard let c = ready else { return }
        c.queue.removeAll { if case .broadcast = $0.command { return true }; return false }
        enqueue(c, [.broadcast(enabled)])
    }

    public func setWorkout(_ active: Bool) {
        guard workout != active else { return }
        workout = active
        refreshHeartDemand()
        guard let c = ready else { return }
        scheduleMaintenance(c)
        if active {
            // The initial request may still be queued, or a fresh proprietary
            // reading can already demonstrate that this exact stream is on.
            guard !c.contains(.realtime(true)) else { return }
            if let last = c.realtimeAt, last.duration(to: .now) <= .seconds(2) { return }
            enqueue(c, [.realtime(true)])
        } else if !background || c.needsInitialSync { requestHistory(c) }
    }

    public func setBackground(_ value: Bool) {
        guard background != value else { return }
        background = value
        refreshHeartDemand()
        if value { stopScanning() }
        if let c = ready {
            if let transfer = c.history, transfer.requested { monitor(c, transfer) }
            if !value, !workout, c.lastHistory.duration(to: .now) > .seconds(180) { requestHistory(c) }
            scheduleMaintenance(c)
        } else if let c = current, c.phase == .pending {
            updateConnectionDeadline(c)
        } else if value, current == nil, reconnect?.handoff == true {
            // Leave a targeted connection with iOS before timers can suspend.
            // Never accelerate a repeated failure or a verification hold.
            beginAttempt()
        }
    }

    var ready: Connection? {
        guard let c = current, c.phase == .ready else { return nil }
        return c
    }

    func transition(_ status: StrapStatus) {
        guard self.status != status else { return }
        self.status = status
        stream.yield(.status(status))
    }

    func issue(_ text: String) { stream.yield(.issue(text)) }

    func later(_ seconds: Double, _ action: @escaping @MainActor (StrapClient) -> Void) -> Task<Void, Never> {
        Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            action(self)
        }
    }

    private func retire() {
        reconnect?.task.cancel()
        reconnect = nil
        broadcastStatus.update(.unknown)
        signal.state = .monitoring
        signal.paused = false
        if let c = current {
            ledger.enter(.offline)
            current = nil
            c.cancelTimers()
            if c.alarm != nil { stream.yield(.alarm(c.id, .unverified)) }
        }
        radio.cancel()
    }

    private func beginAttempt() {
        guard !quiescent, powered, let id = desired, current == nil else { return }
        reconnect?.task.cancel()
        reconnect = nil
        let c = Connection(id: id)
        current = c
        transition(.connecting(id))
        updateConnectionDeadline(c)
        ledger.counts.connectionAttempts += 1
        radio.connect(id, link: c.link)
    }

    private func updateConnectionDeadline(_ c: Connection) {
        c.deadline?.cancel()
        // Only a confirmed standing request may outlive the foreground timer.
        // Scanning, cancellation handoff and discovery remain bounded.
        if c.phase == .pending && background {
            c.deadline = nil
            return
        }
        c.deadline = later(45) { [weak c] client in
            guard let c, c === client.current, c.phase != .ready else { return }
            client.fail(c, "WHOOP verification timed out.")
        }
    }

    private func recordFailure(_ c: Connection) {
        ledger.counts.linkFailures += 1
        if c.history != nil {
            ledger.counts.syncFailures += 1
            stream.yield(.syncFailed(c.id, .interrupted))
        }
    }

    func fail(_ c: Connection, _ reason: String) {
        guard current === c else { return }
        recordFailure(c)
        let failedAuthorization = c.device != nil && c.phase != .ready
        retire()
        issue(reason)
        guard let id = desired, powered else { return }
        retries = min(8, retries + 1)
        if failedAuthorization && retries >= 3 {
            transition(.unavailable("WHOOP verification failed. Check pairing, then retry."))
            return
        }
        transition(.reconnecting(id))
        // A string of short verified links must not repeatedly take the
        // immediate background path. Keep pre-verification retries independent.
        let delay: Int
        if let since = c.verifiedAt {
            delay = shortLinks.delay(after: since.duration(to: .now), background: background, workout: workout)
        } else {
            delay = background && retries == 1 ? 0 : min(60, 1 << retries)
        }
        if delay == 0 { beginAttempt() }
        else {
            let handoff = !background && !failedAuthorization && retries == 1 && shortLinks.allowsImmediate
            reconnect = (later(Double(delay)) { $0.beginAttempt() }, handoff)
        }
    }

    private func handle(_ event: RadioEvent) {
        switch event {
        case .power(let reason):
            let wasPowered = powered
            powered = reason == nil
            guard !quiescent else { return }
            if let reason {
                if search.active {
                    search.phase = .waiting
                    radio.scan(false)
                }
                search.devices.removeAll()
                if let c = current { recordFailure(c) }
                retire()
                transition(.unavailable(reason))
            } else {
                guard !wasPowered else { return }
                if desired == nil { transition(.idle) }
                beginAttempt()
                if search.active { beginSearch() }
            }
        case .found(let device):
            if search.phase == .searching && powered {
                search.record(device)
                stream.yield(.discovered(device))
            }
        case .pending(let link):
            guard let c = current, c.link == link, c.phase == .locating else { return }
            c.phase = .pending
            updateConnectionDeadline(c)
        case .connected(let link):
            guard let c = current, c.link == link, c.phase == .locating || c.phase == .pending else { return }
            c.phase = .discovering
            updateConnectionDeadline(c)
        case .identified(let link, let device):
            guard let c = current, c.link == link, device.id == c.id,
                  c.phase == .discovering || c.phase == .locating else { return }
            c.device = device
            c.phase = .bonding
            transition(.verifying(device))
            enqueue(c, [.handshake])
        case .listening(let link, let channel):
            guard let c = current, c.link == link, c.phase == .subscribing, let device = c.device,
                  device.family.channels.contains(channel) else { return }
            c.notifications.insert(channel)
            guard c.notifications.count == device.family.channels.count else { return }
            if device.family == .whoop5 {
                c.phase = .proving
                enqueue(c, [.proof])
            } else { authorize(c) }
        case .written(let link, let ticket):
            guard let c = current, c.link == link, c.writing?.ticket == ticket else { return }
            completed(c)
        case .value(let link, let channel, let value):
            guard let c = current, c.link == link, let device = c.device else { return }
            ledger.counts.receivedValues += 1
            ledger.counts.receivedBytes += value.count
            if channel == 37 {
                ledger.counts.standardValues += 1
                ledger.counts.standardBytes += value.count
            }
            if c.heart.paused && !c.heart.timely(at: .now) { reconcileHeart(c) }
            receive(c, device, channel, value)
        case .batteryRead(let link):
            guard ready?.link == link else { return }
            ledger.counts.batteryReads += 1
        case .batteryReadFailed(let link):
            guard let c = ready, c.link == link, c.device?.family == .whoop5,
                  c.history == nil, !c.contains(.battery) else { return }
            enqueue(c, [.battery])
        case .lost(let link, let reason):
            guard let c = current, c.link == link else { return }
            fail(c, reason)
        }
    }

    func authorize(_ c: Connection) {
        guard let device = c.device, current === c else { return }
        if device.family == .whoop5 {
            guard c.phase == .proving, c.proofATT, c.proofResponse else { return }
        } else if c.phase != .subscribing { return }
        c.phase = .ready
        c.verifiedAt = .now
        ledger.enter(.connected)
        ledger.counts.verifiedLinks += 1
        c.lastLive = .now
        checkSignal(c, at: .now)
        c.deadline?.cancel()
        retries = 0
        transition(.ready(device))
        var initial: [Command] = device.family == .whoop4 ? [.clock, .legacyClock, .stopRaw] : [.clock]
        initial.append(.readClock)
        if device.family == .whoop4 || !radio.readBattery(c.link) { initial.append(.battery) }
        else { c.lastBatteryRequest = .now }
        initial.append(.realtime(true))
        if let (id, enabled) = broadcast, id == device.id { initial.append(.broadcast(enabled)) }
        enqueue(c, initial)
        scheduleInitialSync(c)
        scheduleMaintenance(c)
    }

    private func scheduleInitialSync(_ c: Connection) {
        guard allowsHistory, !historyHeld, !workout, c.needsInitialSync, c.autoSync == nil else { return }
        c.autoSync = later(1.5) { [weak c] client in
            guard let c, client.ready === c else { return }
            c.autoSync = nil
            guard !client.workout else { return }
            client.requestHistory(c)
        }
    }

    private func historyDeadline(_ c: Connection, interval: Duration) -> ContinuousClock.Instant? {
        guard allowsHistory, !historyHeld, !workout, c.autoSync == nil, c.history == nil else { return nil }
        // A failed transfer has separate bounded retries. Never spin on the
        // previous success date or present a failed attempt as a success.
        let due = c.lastHistory.advanced(by: interval)
        if let failure = c.lastFailure, failure >= due { return failure.advanced(by: interval) }
        return due
    }

    func maintain(_ c: Connection) {
        guard ready === c, c.history == nil else { return }
        let instant = ContinuousClock.now
        let interval = Duration.seconds(maintenanceSeconds(c))
        if instant >= c.batteryAnchor.advanced(by: interval), !c.contains(.battery) { refreshBattery() }
        reconcileHeart(c, at: instant)
        if !c.heart.paused, c.lastLive.duration(to: instant) > .seconds(30), !c.contains(.realtime(true)),
           c.lastRearm.map({ $0.duration(to: instant) >= .seconds(30) }) ?? true {
            c.lastRearm = instant
            enqueue(c, [.realtime(true)])
        }
        if let history = historyDeadline(c, interval: interval), instant >= history { requestHistory(c) }
    }

    /// One wake for independent deadlines. Automatic battery work may join
    /// an imminent history wake; neither history nor explicit reads wait.
    func maintenanceDeadline(_ c: Connection, at instant: ContinuousClock.Instant) -> ContinuousClock.Instant {
        let interval = Duration.seconds(maintenanceSeconds(c))
        let history = historyDeadline(c, interval: interval)
        let check = history ?? instant.advanced(by: workout ? .seconds(30) : interval)
        let gauge = c.batteryAnchor.advanced(by: interval)
        if c.contains(.battery) || (history != nil && gauge.advanced(by: .seconds(5)) >= check) {
            return max(instant, check)
        }
        return max(instant, min(check, gauge))
    }

    func scheduleMaintenance(_ c: Connection) {
        c.maintenance?.cancel()
        c.maintenance = nil
        // Completion and failure both re-arm the timer. Never request a gauge
        // during transfer, including while the durable commit is outstanding.
        guard ready === c, c.history == nil else { return }
        let deadline = maintenanceDeadline(c, at: .now)
        c.maintenance = Task { [weak self, weak c] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard let self, let c, !Task.isCancelled, self.ready === c else { return }
            self.maintain(c)
            self.scheduleMaintenance(c)
        }
    }
}

/// Monotonic link lifetime, independent of the strap and iPhone wall clocks.
/// Do not assume a specific cause or permanently disable automatic reconnect.
struct ShortLinkBackoff {
    private var streak = 0
    var allowsImmediate: Bool { streak <= 1 }

    mutating func delay(after lifetime: Duration, background: Bool, workout: Bool) -> Int {
        streak = lifetime < .seconds(30) ? min(6, streak + 1) : 0
        if background && allowsImmediate { return 0 }
        return min(workout ? 8 : 60, 1 << max(1, streak))
    }
}

@MainActor
final class Connection {
    enum Phase { case locating, pending, discovering, bonding, subscribing, proving, ready }
    let id: UUID
    let link = UUID()
    var device: StrapDevice?
    var phase = Phase.locating
    var verifiedAt: ContinuousClock.Instant?
    var notifications = Set<UInt8>()
    var proofATT = false, proofResponse = false
    var deadline: Task<Void, Never>?
    var signalTimer: Task<Void, Never>?
    var promptTimer: Task<Void, Never>?
    var resumeTimer: Task<Void, Never>?
    var maintenance: Task<Void, Never>?
    var autoSync: Task<Void, Never>?
    var writeTimeout: Task<Void, Never>?
    var sendDelay: Task<Void, Never>?
    var alarmTimeout: Task<Void, Never>?
    var historyTimeout: Task<Void, Never>?
    var rangeTimeout: Task<Void, Never>?
    var queue: [Request] = []
    var writing: Request?
    var latestBroadcastTicket: UInt64?
    var waiting: [UInt8: Request] = [:]
    var fragments: [UInt8: Deframer] = [:]
    var alarm: AlarmRequest?
    var history: Offload?
    var needsInitialSync = true
    var historyAttempts = 0
    var heart = AdaptiveHeart()
    var newestConfirmed: Date?
    var emptyTransfers = 0
    var level: Int?
    var batteryDate: Date?
    var pack: StrapPower.Pack?
    var chargeReading: (charging: Bool, at: ContinuousClock.Instant, date: Date)?
    var charging: Bool? {
        // WHOOP 4 emits this field about every eight minutes. A stale or
        // absent field cannot exempt a low battery from power saving.
        guard let chargeReading, chargeReading.at.duration(to: .now) < .seconds(StrapPower.lifetime) else { return nil }
        return chargeReading.charging
    }
    var lastHistory = ContinuousClock.now.advanced(by: .seconds(-3600))
    var lastFailure: ContinuousClock.Instant?
    var lastRearm: ContinuousClock.Instant?
    var lastLive = ContinuousClock.now
    var realtimeAt: ContinuousClock.Instant?
    var latestPulse: Date?
    var worn: Bool?
    var lastBatteryRequest = ContinuousClock.now
    var lastBatteryObservation: ContinuousClock.Instant?
    var batteryAnchor: ContinuousClock.Instant {
        max(lastBatteryRequest, lastBatteryObservation ?? lastBatteryRequest)
    }
    var lastBuzz = ContinuousClock.now.advanced(by: .seconds(-3))
    var lastEvent: [UInt8: UInt32] = [:]
    init(id: UUID) { self.id = id }
    func contains(_ cmd: Command) -> Bool {
        writing?.command == cmd || queue.contains { $0.command == cmd }
    }
    func cancelTimers() {
        for task in [deadline, signalTimer, promptTimer, resumeTimer, maintenance, autoSync, writeTimeout, sendDelay, alarmTimeout, historyTimeout, rangeTimeout] {
            task?.cancel()
        }
    }
}
