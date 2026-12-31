import Foundation
import CoreBluetooth
import Testing
@testable import NOOPBluetooth

@MainActor
final class MockRadio: Radio {
    var receive: ((RadioEvent) -> Void)?
    var started = 0, scanning = false
    var links: [(UUID, UUID)] = []
    var subscriptions: [UUID] = []
    var hasBatteryProfile = false
    var batteryReads: [UUID] = []
    func readBattery(_ link: UUID) -> Bool {
        batteryReads.append(link)
        return hasBatteryProfile
    }
    var writes: [(Data, UInt64)] = []
    var link: UUID { links.last!.1 }

    func start() { started += 1 }
    func scan(_ enabled: Bool) { scanning = enabled }
    func connect(_ device: UUID, link: UUID) { links.append((device, link)) }
    func cancel() {}
    func subscribe(_ link: UUID) { subscriptions.append(link) }
    func write(_ bytes: Data, link: UUID, ticket: UInt64) {
        #expect(self.link == link)
        writes.append((bytes, ticket))
    }
    func send(_ event: RadioEvent) { receive?(event) }
    func written() { send(.written(link, writes.last!.1)) }
    func notify(_ bytes: [UInt8], _ channel: UInt8 = 5) {
        send(.value(link, channel, Data(bytes)))
    }
}

@MainActor
final class Store {
    enum Failure: Error { case full }
    var batches: [StrapBatch] = []
    var pause = false, reject = false
    var gate: CheckedContinuation<Void, Never>?
    func commit(_ batch: StrapBatch) async throws {
        batches.append(batch)
        if pause { await withCheckedContinuation { gate = $0 } }
        if reject { throw Failure.full }
    }
    func resume() { gate?.resume(); gate = nil }
}

@MainActor
func eventually(_ condition: () -> Bool) async throws {
    let until = ContinuousClock.now + .seconds(3)
    while !condition(), ContinuousClock.now < until {
        try await Task.sleep(for: .milliseconds(1))
    }
    try #require(condition())
}

@MainActor
final class Fixture {
    let radio = MockRadio(), store = Store()
    let device: StrapDevice
    let client: StrapClient
    var family: StrapFamily { device.family }
    var writes: [UInt8] { radio.writes.map { $0.0[family.headerSize + 2] } }
    var seq: UInt8 { radio.writes.last!.0[family.headerSize + 1] }
    static var hello: [UInt8] { [1, 9] + Array(repeating: 0, count: 105) }

    init(_ family: StrapFamily = .whoop5, allowsHistory: Bool = true) {
        device = Captures.device(family)
        client = StrapClient(radio: radio, now: { Captures.now }, allowsHistory: allowsHistory,
                             commit: { [store] in try await store.commit($0) })
    }

    func response(_ command: UInt8, _ data: [UInt8], origin: UInt8? = nil,
                  result: UInt8 = 1, channel: UInt8 = 3) {
        radio.notify(Wire.encode(family, [36, 77, command, origin ?? seq, result] + data), channel)
    }

    func identify() {
        client.start(savedID: device.id)
        radio.send(.power(nil))
        radio.send(.identified(radio.link, device))
    }

    func verify() {
        identify()
        radio.written()
        for i in family.channels { radio.send(.listening(radio.link, i)) }
        if family == .whoop5 {
            radio.written()
            response(145, Self.hello)
        }
        #expect(client.status == .ready(device))
        client.current?.autoSync?.cancel()
        drain()
    }

    func drain() {
        for _ in 0..<32 {
            guard let c = client.current else { return }
            if c.sendDelay != nil {
                c.sendDelay?.cancel()
                c.sendDelay = nil
                client.pump(c)
            }
            if c.writing == nil { return }
            radio.written()
        }
        Issue.record("Unexpected write loop")
    }

    func sync() {
        client.sync()
        client.sync()
        if family == .whoop5 {
            #expect(writes.suffix(1) == [34])
            response(34, [1] + Array(repeating: 0, count: 64))
            radio.written()
        }
        #expect(writes.suffix(1) == [22])
        radio.written()
    }

    func block() {
        radio.notify(Captures.start)
        radio.notify(Captures.new)
        radio.notify(Captures.end)
    }
}

@MainActor
struct SessionTests {
    @Test func coldDisconnectBeforePowerIgnoresRestoredSelection() {
        let f = Fixture(), r = f.radio
        f.client.start(savedID: f.device.id)
        f.client.disconnect()
        r.send(.power(nil))
        r.send(.identified(UUID(), f.device))
        #expect(r.links.isEmpty && r.writes.isEmpty)
        #expect(f.client.status == .idle)
        f.client.connect(f.device.id)
        r.send(.power(nil))
        #expect(r.links.count == 1)
    }

    @Test func burstDuringSlowWriteDoesNotMergeAcrossSameDeviceReconnect() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        var commits: [UUID] = []
        f.client.onLiveCommit = { commits.append($0) }
        f.store.pause = true
        r.notify([0, 90], 37)
        try await eventually { f.store.gate != nil }
        defer { f.store.resume() }
        let previous = r.link
        for _ in 0..<200 { r.notify([0, 77], 37) }
        f.client.disconnect()
        f.verify()
        r.send(.value(previous, 37, Data([0, 45])))
        for _ in 0..<50 { r.notify([0, 80], 37) }
        #expect(f.client.livePending.count == 2)
        f.store.pause = false
        f.store.resume()
        await f.client.flushLive()
        #expect(f.store.batches.map { $0.samples.count } == [1, 200, 50])
        #expect(f.store.batches.map { $0.samples[0].bpm } == [90, 77, 80])
        #expect(f.client.liveQueued == 0)
        #expect(commits == [f.device.id])
    }

    @Test func overflowRequestsRecoveryAndDrainsAcceptedReadings() async {
        let f = Fixture()
        f.verify()
        for _ in 0..<256 { f.radio.notify([0, 82], 37) }
        #expect(f.client.status == .ready(f.device))
        f.radio.notify([0, 99], 37)
        #expect(f.client.status == .reconnecting(f.device.id))
        f.client.disconnect()
        await f.client.flushLive()
        #expect(f.store.batches.count == 1 && f.store.batches.first?.samples.count == 256)
        #expect(f.store.batches.first?.samples.last?.bpm == 82)
    }

    @Test func staleLiveFailureCannotFlagNewSession() async throws {
        let f = Fixture()
        f.verify()
        f.store.pause = true
        f.radio.notify([0, 90], 37)
        try await eventually { f.store.gate != nil }
        f.client.disconnect()
        f.verify()
        f.store.reject = true
        f.store.resume()
        await f.client.flushLive()
        f.client.disconnect()
        var idleCount = 0
        for await event in f.client.events {
            if case .issue = event { Issue.record("Stale live failure") }
            if event == .status(.idle) { idleCount += 1 }
            if idleCount == 2 { break }
        }
    }

    @Test func explicitFlushRetriesAnAlreadyFailedBatchOnceWithoutNewInput() async throws {
        let f = Fixture(allowsHistory: false)
        f.verify()
        f.store.reject = true
        f.radio.notify([0, 76], 37)
        try await eventually { f.client.liveWriter == nil && f.client.liveInFlight != nil }
        #expect(f.store.batches.count == 1)
        #expect(await !f.client.flushLive())
        #expect(f.store.batches.count == 2 && f.client.liveInFlight != nil)
        f.store.reject = false
        #expect(await f.client.flushLive())
        #expect(await f.client.flushLive())
        #expect(f.store.batches.count == 3)
        #expect(f.store.batches.allSatisfy { $0 == f.store.batches.first && !$0.historical })
        #expect(f.client.liveInFlight == nil && !f.client.syncPending)
    }

    @Test func failedFlushDrainsRetainedDataBeforeQueuedSamples() async throws {
        let f = Fixture()
        f.verify()
        var commits: [UUID] = []
        f.client.onLiveCommit = { commits.append($0) }
        f.store.pause = true
        f.radio.notify([0, 77], 37)
        try await eventually { f.store.gate != nil }
        #expect(commits.isEmpty)
        f.radio.notify([0, 78], 37)
        f.store.reject = true
        f.store.pause = false
        f.store.resume()
        try await eventually { f.client.liveWriter == nil }
        #expect(commits.isEmpty)
        f.store.reject = false
        #expect(await f.client.flushLive())
        #expect(f.store.batches.map { $0.samples.first?.bpm } == [77, 77, 78])
        #expect(f.store.batches[0] == f.store.batches[1])
        #expect(commits == [f.device.id, f.device.id])
    }

    @Test func silentPulseOnlyAlertsUntilExplicitOwnerRetry() throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family, allowsHistory: false)
            let client = f.client
            client.setWorkout(true)
            f.verify()
            let c = try #require(client.ready)
            let deadline = c.lastLive.advanced(by: .seconds(family == .whoop4 ? 120 : 600))
            let writes = f.writes.count
            client.checkSignal(c, at: deadline.advanced(by: .seconds(-1)))
            #expect(client.signal.state == .monitoring)
            client.checkSignal(c, at: deadline)
            #expect(client.signal.state == .silent && c.signalTimer == nil)
            client.retrySignal(for: UUID())
            #expect(f.writes.count == writes && client.status == .ready(f.device))
            client.retrySignal(for: f.device.id)
            #expect(client.signal.state == .requesting)
            f.drain()
            client.retrySignal(for: f.device.id)
            #expect(f.writes.count == writes + 1 && f.writes.last == 3)
            #expect(client.signal.state == .requesting && !client.syncPending)
            client.checkSignal(c, at: deadline.advanced(by: .seconds(15)))
            #expect(client.signal.state == .silent)
            f.radio.notify([0, 77], 37)
            #expect(client.signal.state == .monitoring && c.signalTimer != nil)
            client.disconnect()
            client.checkSignal(c, at: deadline.advanced(by: .seconds(30)))
            #expect(client.signal.state == .monitoring && f.radio.links.count == 1)
        }
    }

    @Test func newPulseMovesDeadlineAndHistoryBlocksManualRetry() throws {
        let f = Fixture()
        f.verify()
        let c = try #require(f.client.ready)
        let old = c.lastLive
        c.lastLive = old.advanced(by: .seconds(590))
        f.client.checkSignal(c, at: old.advanced(by: .seconds(600)))
        #expect(f.client.signal.state == .monitoring)
        f.sync()
        let writes = f.writes
        f.client.checkSignal(c, at: c.lastLive.advanced(by: .seconds(600)))
        f.client.retrySignal(for: f.device.id)
        #expect(f.client.signal.state == .silent && f.writes == writes)
        #expect(f.client.syncPending)
        f.client.disconnect()
    }

    @Test func linkIssuesDiscardAllOperatingSystemDetail() {
        let secret = UUID().uuidString
        let error = NSError(domain: CBErrorDomain, code: CBError.Code.connectionTimeout.rawValue,
                            userInfo: [NSLocalizedDescriptionKey: secret])
        #expect(StrapLinkIssue(error: error, connecting: false) == .timedOut)
        let other = NSError(domain: secret, code: error.code)
        #expect(StrapLinkIssue(error: other, connecting: true) == .failed)
        #expect(StrapLinkIssue(error: other, connecting: false) == .disconnected)
        #expect(!StrapLinkIssue(error: error, connecting: true).rawValue.contains(secret))
    }

    @Test func backgroundHandoffWaitsForTheSelectedTargetThenBoundsDiscovery() throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family, allowsHistory: false), radio = f.radio
            f.verify()
            let old = radio.link
            radio.send(.lost(old, "lost"))
            #expect(f.client.status == .reconnecting(f.device.id))
            f.client.setBackground(true)
            let c = try #require(f.client.current)
            #expect(radio.links.count == 2 && radio.links.last?.0 == f.device.id)
            #expect(c.link != old && c.deadline != nil && !radio.scanning)
            radio.send(.pending(c.link))
            #expect(c.phase == .pending && c.deadline == nil)
            radio.send(.connected(old))
            radio.send(.identified(old, f.device))
            radio.send(.lost(old, "stale"))
            #expect(c.phase == .pending && c.deadline == nil)
            f.client.setBackground(false)
            #expect(c.deadline != nil && radio.links.count == 2)
            f.client.setBackground(true)
            #expect(c.deadline == nil)
            radio.send(.connected(c.link))
            radio.send(.pending(c.link))
            #expect(c.phase == .discovering && c.deadline != nil)
            f.verify()
            #expect(!f.client.syncPending && !f.writes.contains(22))
            f.client.setBackground(false)
            radio.send(.lost(c.link, "second short link"))
            f.client.setBackground(true)
            f.client.setBackground(false)
            radio.send(.power(nil))
            #expect(radio.links.count == 2 && f.client.status == .reconnecting(f.device.id))
            f.client.disconnect()
            f.client.setBackground(true)
            #expect(radio.links.count == 2 && f.client.status == .idle)
        }
    }

    @Test func restoredTargetMustStillVerifyAndPowerLossRetiresTheWait() throws {
        let f = Fixture(.whoop4), r = f.radio
        f.client.setBackground(true)
        f.client.start(savedID: f.device.id)
        r.send(.power(nil))
        let old = try #require(f.client.current)
        r.send(.pending(old.link))
        #expect(old.deadline == nil && !r.scanning)
        r.send(.power("off"))
        f.client.setBackground(false)
        f.client.setBackground(true)
        #expect(r.links.count == 1 && f.client.current == nil)
        r.send(.power(nil))
        let fresh = try #require(f.client.current)
        r.send(.connected(fresh.link)) // Restored already connected, no pending phase.
        r.send(.connected(old.link))
        r.send(.identified(old.link, f.device))
        #expect(fresh.deadline != nil && f.client.activeID == nil && r.writes.isEmpty)
        f.client.disconnect()
        r.send(.identified(fresh.link, f.device))
        r.send(.pending(fresh.link))
        #expect(r.links.count == 2 && r.writes.isEmpty && f.client.current == nil)
    }

    @Test func backgroundCannotAccelerateIncompleteVerification() {
        let f = Fixture(.whoop4)
        f.identify()
        f.radio.send(.lost(f.radio.link, "not verified"))
        f.client.setBackground(true)
        f.client.setBackground(false)
        #expect(f.radio.links.count == 1 && f.client.status == .reconnecting(f.device.id))
        f.client.disconnect()
    }

    @Test func disconnectedBroadcastAllowsStopButNeverNewStart() {
        let f = Fixture(.whoop4)
        f.identify()
        f.client.setBroadcast(true)
        #expect(f.client.broadcast == nil)
        f.verify()
        #expect(!f.writes.contains(14))
        f.client.setBroadcast(true)
        f.drain()
        f.radio.send(.lost(f.radio.link, "lost"))
        f.client.setBackground(true)
        f.verify()
        #expect(f.writes.filter { $0 == 14 }.count == 2 && f.client.broadcastStatus.requested == true)
        f.radio.send(.lost(f.radio.link, "lost again"))
        f.client.setBroadcast(false)
        f.client.setBroadcast(true)
        #expect(f.client.broadcast?.1 == false)
        f.client.connect(f.device.id)
        f.verify()
        #expect(f.client.broadcastStatus.requested == false && f.client.broadcastStatus.stage == .sent)
        f.client.disconnect()
    }

    @Test func shortLinkDelayIsBoundedAndStableSessionRestoresImmediateRecovery() {
        var policy = ShortLinkBackoff()
        let repeated = (0..<8).map { _ in policy.delay(after: .seconds(2), background: true, workout: false) }
        #expect(repeated == [0, 4, 8, 16, 32, 60, 60, 60])
        #expect(policy.delay(after: .seconds(29), background: false, workout: true) == 8)
        #expect(policy.delay(after: .seconds(30), background: true, workout: false) == 0)
        #expect(policy.delay(after: .seconds(1), background: false, workout: false) == 2)
    }

    @Test func rapidVerifiedDropsBackOffButManualReconnectAlwaysStartsImmediately() {
        for family in StrapFamily.allCases {
            let f = Fixture(family, allowsHistory: false)
            f.client.setBackground(true)
            f.client.setWorkout(true)
            f.verify()
            let first = f.radio.link
            f.radio.send(.lost(first, "lost"))
            #expect(f.radio.links.count == 2)
            f.verify()
            f.radio.send(.lost(first, "late"))
            #expect(f.client.status == .ready(f.device))
            f.radio.send(.lost(f.radio.link, "lost again"))
            #expect(f.radio.links.count == 2 && f.client.status == .reconnecting(f.device.id))
            f.client.connect(f.device.id)
            #expect(f.radio.links.count == 3)
            f.verify()
            #expect(!f.client.syncPending && !f.writes.contains(22))
            f.radio.send(.lost(f.radio.link, "fresh run"))
            #expect(f.radio.links.count == 4)
            f.client.disconnect()
        }
    }

    @Test func flushWaitsForAcceptedWritesDuringSuspension() async throws {
        let f = Fixture()
        f.verify()
        f.store.pause = true
        f.radio.notify([0, 71], 37)
        try await eventually { f.store.gate != nil }
        defer { f.store.resume() }
        f.radio.notify([0, 72], 37)
        let lease = Task { await f.client.flushLive() }
        await Task.yield()
        lease.cancel()
        #expect(f.store.batches.count == 1)
        f.store.pause = false
        f.store.resume()
        #expect(await lease.value)
        #expect(f.store.batches.flatMap { $0.samples.compactMap(\.bpm) } == [71, 72])
        #expect(f.client.liveWriter == nil && f.client.livePending.isEmpty)
        f.client.disconnect()
    }

    @Test func disconnectThenImmediateReleaseDrainsAcceptedSamplesOnly() async throws {
        let store: Store, radio: MockRadio
        weak var client: StrapClient?
        do {
            let f = Fixture()
            store = f.store
            radio = f.radio
            client = f.client
            f.verify()
            radio.notify([0, 70], 37)
            f.client.disconnect()
            radio.notify([0, 95], 37)
        }
        try await eventually { client == nil }
        #expect(store.batches.flatMap { $0.samples.compactMap(\.bpm) } == [70])
    }

    @Test func coldQuiesceNeedsNoCaptureOrRadioStart() async throws {
        let f = Fixture()
        try await f.client.quiesce()
        f.client.start(savedID: f.device.id)
        f.client.scan()
        f.radio.send(.power(nil))
        #expect(f.radio.started == 0 && !f.radio.scanning && f.radio.links.isEmpty)
        #expect(f.store.batches.isEmpty && f.client.liveWriter == nil)
    }

    @Test func quiesceBlocksReactivationAndLateSamplesUntilExplicitRelease() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        var commits: [UUID] = []
        f.client.onLiveCommit = { commits.append($0) }
        f.client.scan()
        f.store.pause = true
        r.notify([0, 71], 37)
        try await eventually { f.store.gate != nil }
        defer { f.store.resume() }
        r.notify([0, 72], 37)
        let old = r.link
        var switched = false
        let change = Task {
            try await f.client.quiesce()
            switched = true
        }
        try await eventually { f.client.status == .idle }
        #expect(!r.scanning && !switched)
        f.client.resumeAfterQuiesce() // Cannot release during a drain.
        f.client.connect(f.device.id)
        f.client.scan()
        f.client.start(savedID: f.device.id)
        f.client.setBackground(true)
        r.send(.lost(old, "late"))
        r.send(.power("offline"))
        r.send(.power(nil))
        r.send(.identified(old, f.device))
        r.send(.value(old, 37, Data([0, 99])))
        f.client.setBackground(false)
        #expect(!r.scanning && r.links.count == 1 && f.client.status == .idle)
        f.store.pause = false
        f.store.resume()
        try await change.value
        #expect(switched)
        #expect(commits.isEmpty)
        r.send(.value(old, 37, Data([0, 100])))
        f.client.connect(f.device.id)
        #expect(r.links.count == 1 && f.client.liveWriter == nil)
        #expect(f.store.batches.flatMap { $0.samples.compactMap(\.bpm) } == [71, 72])
        f.client.resumeAfterQuiesce()
        f.client.connect(f.device.id)
        #expect(r.links.count == 2 && r.link != old)
        f.client.disconnect()
    }

    @Test func quiesceSurfacesLateFailureAndRetriesOriginalBatchesInOrder() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.store.pause = true
        r.notify([0, 80], 37)
        try await eventually { f.store.gate != nil }
        defer { f.store.resume() }
        r.notify([0, 81], 37)
        let change = Task { try await f.client.quiesce() }
        try await eventually { f.client.status == .idle }
        f.store.pause = false
        f.store.reject = true
        f.store.resume()
        await #expect(throws: Store.Failure.full) { try await change.value }
        #expect(f.client.liveQueued == 1 && f.store.batches.count == 1)
        f.client.connect(f.device.id)
        #expect(r.links.count == 1)
        f.client.resumeAfterQuiesce()
        f.verify()
        f.store.reject = false
        try await f.client.quiesce()
        #expect(f.store.batches.map { $0.samples[0].bpm } == [80, 80, 81])
        #expect(f.store.batches[0] == f.store.batches[1])
        #expect(f.client.liveQueued == 0 && f.client.liveInFlight == nil)
        try await f.client.quiesce()
        #expect(f.store.batches.count == 3)
    }

    @Test func failedWriterBeforeSwitchIsNotMistakenForEmptyQueue() async throws {
        let f = Fixture()
        f.verify()
        f.store.reject = true
        f.radio.notify([0, 81], 37)
        await f.client.flushLive()
        #expect(f.client.liveWriter == nil)
        await #expect(throws: Store.Failure.full) { try await f.client.quiesce() }
        f.store.reject = false
        try await f.client.quiesce()
        #expect(f.store.batches.count == 3)
        #expect(f.store.batches.allSatisfy { $0 == f.store.batches.first })
    }

    @Test func cancelledSwitchStillDrainsAndStaysFenced() async throws {
        let f = Fixture()
        f.verify()
        f.store.pause = true
        f.radio.notify([0, 82], 37)
        let change = Task { try await f.client.quiesce() }
        try await eventually { f.store.gate != nil && f.client.status == .idle }
        change.cancel()
        f.store.resume()
        await #expect(throws: CancellationError.self) { try await change.value }
        #expect(f.client.liveInFlight == nil && f.client.liveWriter == nil)
        f.client.scan()
        #expect(!f.radio.scanning)
    }

    @Test func broadcastOnlyReportsLatestRequestedDelivery() {
        for family in StrapFamily.allCases {
            let f = Fixture(family)
            f.verify()
            let status = f.client.broadcastStatus
            let command: UInt8 = family == .whoop4 ? 14 : 119
            #expect(status.stage == .unknown && status.requested == nil)
            f.client.setBroadcast(true)
            #expect(status.stage == .requested && status.requested == true)
            f.radio.written()
            #expect(status.stage == .sent)
            let first = f.seq
            f.client.setBroadcast(false)
            f.response(command, [], origin: first, result: 0)
            #expect(status.stage == .requested && status.requested == false)
            f.drain()
            #expect(status.stage == .sent)
            f.response(command, [], result: 0)
            #expect(status.stage == .declined && f.client.broadcast == nil)
            f.client.disconnect()
            #expect(status.stage == .unknown && status.requested == nil)
        }
    }

    @Test func restorationHoldLeavesRadioAndBatteryActiveButDefersAllNewHistory() throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family), client = f.client
            client.holdAutomaticHistory(true)
            client.setBackground(true)
            f.verify()
            let c = try #require(client.ready)
            #expect(c.autoSync == nil && c.signalTimer != nil)
            client.setBackground(false)
            client.maintain(c)
            client.refreshBattery()
            f.drain()
            #expect(f.writes.last == 26)
            #expect(!client.syncIfDue() && !client.sync() && !client.syncPending)
            client.setBackground(true)
            f.radio.send(.lost(c.link, "lost"))
            f.verify()
            #expect(client.ready?.autoSync == nil && !client.syncPending)
            client.holdAutomaticHistory(false)
            #expect(client.syncPending && client.ready?.history == nil)
            client.holdAutomaticHistory(true)
            #expect(!client.syncPending)
            client.setWorkout(true)
            client.holdAutomaticHistory(false)
            #expect(!client.syncPending && !client.syncIfDue())
            #expect(f.writes.allSatisfy { ![22, 23, 34].contains($0) })
            client.setWorkout(false)
            f.drain()
            #expect(client.ready?.history != nil && f.writes.last == (family == .whoop4 ? 22 : 34))
            client.disconnect()
        }
    }

    @Test func restorationHoldDoesNotAbortExistingTransferOrStartAnother() throws {
        let f = Fixture(.whoop4)
        f.verify()
        f.sync()
        let c = try #require(f.client.ready)
        f.client.holdAutomaticHistory(true)
        #expect(f.client.syncPending && c.history != nil)
        f.radio.notify(Wire.encode(.whoop4, [49, 1, 3]))
        f.client.holdAutomaticHistory(false)
        #expect(!f.client.syncPending && f.writes.filter { $0 == 22 }.count == 1)
        f.client.disconnect()
    }

    @Test func onlyScheduledOrActiveTransfersArePending() {
        let f = Fixture(.whoop4)
        #expect(!f.client.syncIfDue() && !f.client.sync())
        f.verify()
        #expect(!f.client.syncPending)
        #expect(f.client.sync())
        #expect(f.client.syncIfDue() && f.client.syncPending)
        f.radio.written()
        f.radio.notify(Wire.encode(.whoop4, [49, 1, 3]))
        #expect(!f.client.syncPending && !f.client.syncIfDue())
        f.client.disconnect()
    }

    @Test func policyLimitsAndLegacyThreshold() {
        var policy = SyncPolicy(hourly: true, threshold: 0, minutes: -5)
        #expect(policy.threshold == 20)
        #expect(policy.backgroundMinutes(battery: 1) == 15)
        policy.powerSaving = true
        #expect(policy.backgroundMinutes(battery: 90) == 60)
        policy.hourly = false
        policy.minutes = 30
        #expect(policy.backgroundMinutes(battery: 20) == 45)
        #expect(policy.backgroundMinutes(battery: 21) == 30)
        #expect(policy.backgroundMinutes(battery: nil) == 30)
        policy.minutes = 60
        #expect(policy.backgroundMinutes(battery: 0) == 60)
    }

    @Test func backgroundCadenceDoesNotBlockManualHistory() throws {
        let f = Fixture()
        f.verify()
        let c = try #require(f.client.ready)
        c.autoSync = nil
        c.lastHistory = .now.advanced(by: .seconds(-1000))
        f.client.setSyncPolicy(SyncPolicy(powerSaving: true))
        f.client.setBackground(true)
        #expect(f.client.maintenanceSeconds(c) == 900)
        f.client.battery(c, 18)
        #expect(f.client.maintenanceSeconds(c) == 2700)
        f.client.syncIfDue()
        #expect(c.history == nil)
        f.client.sync()
        #expect(c.history != nil)
        f.client.disconnect()
    }

    @Test func automaticSyncWaitsForWorkoutAndHonorsVerifiedBattery() throws {
        let f = Fixture()
        f.verify()
        let c = try #require(f.client.ready)
        c.autoSync = nil
        c.lastHistory = .now.advanced(by: .seconds(-1000))
        f.client.setSyncPolicy(.init(powerSaving: true, threshold: 35))
        f.client.setBackground(true)
        f.client.battery(c, 40)
        f.client.battery(Connection(id: c.id), 5)
        #expect(c.level == 40)
        f.client.setWorkout(true)
        #expect(f.client.maintenanceSeconds(c) == 180)
        f.client.syncIfDue()
        #expect(c.history == nil)
        f.client.setWorkout(false)
        f.client.syncIfDue()
        #expect(c.history != nil)
        f.client.disconnect()
    }

    @Test func searchIsIndependentOfTheVerifiedLink() {
        let f = Fixture()
        f.verify()
        let before = f.radio.links.count
        f.client.scan()
        #expect(f.client.search.phase == .searching && f.radio.scanning)
        #expect(f.client.status == .ready(f.device))
        f.radio.send(.found(f.device))
        f.radio.send(.found(f.device))
        #expect(f.client.search.devices == [f.device])
        f.client.stopScanning()
        f.radio.send(.found(f.device))
        #expect(!f.radio.scanning && f.client.search.phase == .stopped)
        #expect(f.client.search.devices.isEmpty && f.client.status == .ready(f.device))
        f.client.scan()
        f.client.finishSearch()
        f.radio.send(.found(f.device))
        #expect(f.client.search.phase == .finished && f.client.search.devices.isEmpty)
        #expect(!f.radio.scanning && f.client.status == .ready(f.device))
        #expect(f.radio.links.count == before)
        f.client.disconnect()
    }

    @Test func waitingForPowerCanBeCancelledAndResultsExpireOnRetry() {
        let f = Fixture()
        #expect(f.client.search.phase == .idle && f.radio.started == 0)
        f.client.scan()
        #expect(f.client.search.phase == .waiting)
        f.client.stopScanning()
        f.radio.send(.power(nil))
        #expect(!f.radio.scanning && f.client.status == .idle)
        f.client.scan()
        f.radio.send(.found(f.device))
        f.client.finishSearch()
        #expect(f.client.search.devices == [f.device] && !f.radio.scanning)
        f.client.scan()
        #expect(f.client.search.devices.isEmpty)
        f.radio.send(.found(f.device))
        f.radio.send(.power("offline"))
        #expect(f.client.search.phase == .waiting && !f.radio.scanning)
        #expect(f.client.search.devices.isEmpty)
        f.client.finishSearch()
        f.radio.send(.power(nil))
        #expect(!f.radio.scanning && f.radio.links.isEmpty)
        f.client.stopScanning(reset: true)
        #expect(f.client.search.phase == .idle)
    }

    @Test func permissionAndSelection() {
        let f = Fixture(), r = f.radio
        #expect(r.started == 0)
        f.client.scan()
        #expect(r.started == 1 && !r.scanning)
        r.send(.power("Bluetooth denied"))
        #expect(f.client.status == .unavailable("Bluetooth denied"))
        #expect(r.links.isEmpty)
        r.send(.power(nil))
        #expect(r.scanning)
        r.send(.found(f.device))
        #expect(r.links.isEmpty)
        f.client.connect(f.device.id)
        #expect(!r.scanning)
        #expect(r.links.count == 1)
        r.send(.identified(r.link, Captures.device(.whoop5)))
        r.send(.identified(UUID(), f.device))
        #expect(f.writes.isEmpty)
        r.send(.identified(r.link, f.device))
        #expect(f.writes == [145])
        f.client.disconnect()
        r.written()
        r.send(.power(nil))
        #expect(f.client.status == .idle && r.subscriptions.isEmpty)
    }

    @Test func proofRequiresCompleteSubscriptionOriginChannelAndATT() {
        let f = Fixture(), r = f.radio
        f.identify()
        #expect(f.seq == 1)
        f.client.buzz()
        f.client.sync()
        r.send(.written(r.link, 999))
        #expect(r.subscriptions.isEmpty)
        r.written()
        for i: UInt8 in [3, 4, 5, 5] { r.send(.listening(r.link, i)) }
        #expect(f.writes == [145])
        r.send(.listening(r.link, 7))
        #expect(f.writes == [145, 145])
        #expect(f.seq != 1)
        f.response(145, Fixture.hello, origin: 1)
        f.response(145, Fixture.hello, channel: 4)
        f.response(145, Fixture.hello, result: 2)
        #expect(f.client.current?.proofResponse == false)
        f.response(145, Fixture.hello)
        #expect(f.client.activeID == nil)
        r.written()
        #expect(f.client.activeID == f.device.id)
        #expect(f.writes == [145,145,146])
    }

    // 2.0.4 exercised both delegate orders for result 2. Its long hello
    // decoder fixture is synthetic, so no final outcome can be inferred.
    @Test(arguments: [true, false])
    func pendingHelloKeepsRequestUntilFinalResponse(attFirst: Bool) {
        let f = Fixture(), radio = f.radio
        f.identify()
        radio.written()
        for channel in f.family.channels { radio.send(.listening(radio.link, channel)) }
        if attFirst { radio.written() }
        let request = f.seq
        let pending: [UInt8] = [1] + Array(repeating: 0, count: 106)
        f.response(145, pending, origin: request, result: 2)
        if !attFirst { radio.written() }
        f.response(145, Fixture.hello, origin: request, result: 2)
        #expect(f.client.activeID == nil)
        #expect(f.writes == [145, 145])
        f.response(145, Fixture.hello, origin: request)
        #expect(f.client.activeID == f.device.id)
        #expect(f.writes == [145, 145, 146])
        f.client.disconnect()
    }

    @Test func invalidVerificationCannotUnlockControl() {
        for data: [UInt8] in [[1], [1] + Array(repeating: 0, count: 106)] {
            let f = Fixture(), r = f.radio
            f.identify()
            r.written()
            for i in f.family.channels { r.send(.listening(r.link, i)) }
            r.written()
            f.response(145, data)
            f.client.setWorkout(true)
            f.client.buzz()
            f.client.setAlarm(nil)
            #expect(f.client.status == .reconnecting(f.device.id))
            #expect(f.writes == [145,145])
            f.client.disconnect()
        }
    }

    @Test func standardMeasurementIsIndependentOfProprietaryVerification() async throws {
        let f = Fixture(), r = f.radio
        f.identify()
        r.notify([0, 81], 37)
        r.notify(Captures.new)
        try await eventually { f.store.batches.count == 1 }
        let batch = try #require(f.store.batches.first)
        #expect(batch.deviceID == f.device.id && !batch.historical)
        #expect(batch.samples.first?.transport == .standard)
        #expect(batch.samples.first?.bpm == 81)
        #expect(f.client.activeID == nil)
        #expect(f.writes == [145])
    }

    @Test func reselectRejectsStaleCallbacksEvenForSameUUID() {
        let f = Fixture(.whoop4), r = f.radio
        f.verify()
        let old = r.link
        f.client.setBackground(true)
        r.send(.lost(old, "disconnected"))
        #expect(r.link != old)
        r.send(.identified(r.link, f.device))
        let written = r.writes.last!.1
        r.send(.written(old, written))
        r.send(.value(old, 37, Data([0, 64])))
        r.send(.lost(old, "stale"))
        #expect(f.client.livePending.isEmpty)
        #expect(f.client.current?.phase == .bonding)
        #expect(r.subscriptions == [old])
    }

    @Test func typedControlsAreFamilySpecific() {
        for family in StrapFamily.allCases {
            let f = Fixture(family)
            f.verify()
            #expect(f.writes == (family == .whoop4 ? [26,10,10,63,11,26,3] : [145,145,146,147,26,3]))
            let start = f.writes.count
            f.client.buzz()
            f.client.buzz()
            f.client.setWorkout(true)
            f.client.setWorkout(true)
            f.client.setBroadcast(true)
            f.drain()
            #expect(Array(f.writes.dropFirst(start)) == (family == .whoop4 ? [79,68,3,14] : [19,3,119]))
        }
    }

    @Test func alarmMustReadBackExactTargetAndConfirmWrite() throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family), r = f.radio
            f.verify()
            let target: UInt32 = 1_800_000_400
            f.client.setAlarm(Date(timeIntervalSince1970: Double(target)))
            let c = try #require(f.client.current)
            for _ in 0..<5 where c.writing?.command != .readAlarm {
                if c.writing?.command == .readClock {
                    var time: [UInt8] = family == .whoop4 ? [] : [1]
                    time.appendLE(1_800_000_000)
                    f.response(family == .whoop4 ? 11 : 147, time + [0, 0])
                }
                r.written()
                c.sendDelay?.cancel()
                c.sendDelay = nil
                f.client.pump(c)
            }
            #expect(c.writing?.command == .readAlarm)
            let payload = Command.alarm(target).body(family, at: 0).data
            f.response(67, payload, origin: f.seq &+ 1)
            #expect(c.alarm?.matched == false)
            f.response(67, payload)
            #expect(c.alarm?.matched == true)
            r.written()
            #expect(c.alarm == nil)
            f.client.setAlarm(nil)
            f.drain()
            f.response(67, payload)
            #expect(c.alarm?.matched == false)
        }
    }

    @Test func noConfirmationWithoutClock() {
        let f = Fixture()
        f.verify()
        f.client.setAlarm(Captures.now.addingTimeInterval(400))
        f.drain()
        f.response(67, Command.alarm(1_800_000_400).body(.whoop5, at: 0).data)
        #expect(f.client.current?.alarm?.matched == true)
        #expect(f.client.current?.alarm?.clockVerified == false)
    }

    @Test func clockSkewAbortsAlarm() {
        let f = Fixture(), r = f.radio
        f.verify()
        f.client.setAlarm(Captures.now.addingTimeInterval(900))
        r.written()
        f.client.current?.sendDelay?.cancel()
        f.client.current?.sendDelay = nil
        f.client.pump(f.client.current!)
        f.response(147, [1,0,0,0,0])
        f.drain()
        #expect(f.client.current?.alarm == nil)
        #expect(!f.writes.contains(66))
    }

    @Test func batteryProfileRequiresVerifiedCurrentFiveAndFallsBackOnFailure() {
        let f = Fixture(), r = f.radio
        r.hasBatteryProfile = true
        f.identify()
        r.written()
        for channel in f.family.channels { r.send(.listening(r.link, channel)) }
        f.client.refreshBattery()
        #expect(r.batteryReads.isEmpty)
        r.written()
        f.response(145, Fixture.hello)
        f.drain()
        #expect(r.batteryReads == [r.link] && !f.writes.contains(26))
        r.notify([95, 0], 19)
        #expect(f.client.ready?.level == nil)
        r.notify([95], 19)
        #expect(f.client.ready?.level == 95)
        f.client.refreshBattery()
        r.send(.batteryReadFailed(UUID()))
        #expect(r.batteryReads.count == 2 && !f.writes.contains(26))
        r.send(.batteryReadFailed(r.link))
        #expect(f.writes.last == 26)
        f.client.disconnect()
        let old = Fixture(.whoop4)
        old.radio.hasBatteryProfile = true
        old.verify()
        old.client.refreshBattery()
        old.radio.notify([100], 19)
        #expect(old.radio.batteryReads.isEmpty && old.client.ready?.level == nil)
    }

    @Test func queuedBatteryObservationsKeepTheirChargeTimeAndLink() async throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family), client = f.client
            func charge(_ code: UInt8, secondsAgo: UInt32) {
                var payload: [UInt8] = [48, 1, code, 0]
                payload.appendLE(1_800_000_000 - secondsAgo)
                f.radio.notify(Wire.encode(family, payload))
            }
            f.verify()
            let old = try #require(client.ready)
            let first = Captures.now.addingTimeInterval(-8)
            let second = Captures.now.addingTimeInterval(-2)
            charge(8, secondsAgo: 10)
            client.battery(old, 12, observedAt: first)
            charge(7, secondsAgo: 5)
            client.battery(old, 15, observedAt: second)
            client.battery(old, 8, observedAt: first)
            charge(8, secondsAgo: 1)
            client.disconnect()
            f.verify()
            let current = try #require(client.ready)
            client.battery(old, 99)
            client.battery(current, 16)
            charge(7, secondsAgo: 0)
            #expect(client.isCharging == true)

            // Deliberately delay all event consumption until after reconnect.
            client.stream.finish()
            var readings = [StrapBattery]()
            for await event in client.events {
                if case .battery(let reading) = event { readings.append(reading) }
            }
            #expect(readings.map(\.level) == [12, 15, 16])
            #expect(readings.map(\.charging) == [false, true, nil])
            #expect(readings.map(\.observedAt) == [first, second, Captures.now])
            #expect(readings.allSatisfy { $0.deviceID == f.device.id })
            #expect(readings.map { client.isCurrent($0) } == [false, false, true])
            let latest = try #require(readings.last)
            let detached = StrapBattery(deviceID: latest.deviceID, level: latest.level,
                                        charging: latest.charging, observedAt: latest.observedAt)
            #expect(!client.isCurrent(detached))
            client.disconnect()
            #expect(!client.isCurrent(latest))
        }
    }

    @Test func fastGaugeClockDoesNotBlockCurrentReadOrBypassRawBounds() async throws {
        let f = Fixture(.whoop4)
        f.verify()
        let c = try #require(f.client.ready)
        func gauge(_ offset: UInt32, tenths: UInt8) {
            var payload: [UInt8] = [48, 1, 3, 0]
            payload.appendLE(1_800_000_000 + offset)
            payload += [0, 0, 0, 0, 0, tenths, 0, 0, 0, 216, 14, 0, 0, 0, 1]
            f.radio.notify(Wire.encode(.whoop4, payload))
        }
        gauge(46, tenths: 20)
        #expect(c.level == nil && c.lastEvent[3] == nil)
        gauge(45, tenths: 180)
        #expect(c.level == 18 && c.batteryDate == Captures.now)
        #expect(c.chargeReading?.date == Captures.now && c.lastEvent[3] == 1_800_000_045)
        f.client.battery(c, 21)
        gauge(45, tenths: 90)
        #expect(c.level == 21)
        f.client.stream.finish()
        var readings = [StrapBattery]()
        for await event in f.client.events {
            if case .battery(let reading) = event { readings.append(reading) }
        }
        #expect(readings.map(\.level) == [18, 21])
        #expect(readings.allSatisfy { $0.observedAt == Captures.now && $0.charging == true })
        f.client.disconnect()
    }

    @Test func chargingNeedsFreshCompleteOwnedWhoop4Event() throws {
        func event(_ family: StrapFamily, charging: UInt8, seconds: UInt32 = 1_800_000_000) -> [UInt8] {
            var payload: [UInt8] = [48, 1, 3, 0]
            payload.appendLE(seconds)
            payload += [0, 0, 0, 0, 0, 155, 0, 0, 0, 216, 14, 0, 0, 0, charging]
            return Wire.encode(family, payload)
        }
        let f = Fixture(.whoop4), r = f.radio
        f.verify()
        let c = try #require(f.client.ready)
        f.client.setSyncPolicy(.init(powerSaving: true))
        f.client.setBackground(true)
        f.client.battery(c, 18, observedAt: Captures.now.addingTimeInterval(-5))
        let full = event(.whoop4, charging: 1)
        r.notify(Wire.encode(.whoop4, Array(full[4..<26])))
        r.notify(event(.whoop4, charging: 2))
        r.notify(event(.whoop4, charging: 1, seconds: 1_799_999_954))
        #expect(c.level == 18 && f.client.backgroundMinutes == 45 && f.client.isCharging == nil)
        r.notify(full)
        #expect(c.level == 16 && f.client.backgroundMinutes == 15 && f.client.isCharging == true)
        f.client.setSyncPolicy(.init(powerSaving: true, hourly: true))
        #expect(f.client.backgroundMinutes == 60)
        f.client.setSyncPolicy(.init(powerSaving: true))
        c.chargeReading = (true, .now.advanced(by: .seconds(-901)), Captures.now)
        #expect(f.client.backgroundMinutes == 45 && f.client.isCharging == nil)
        f.client.disconnect()
        f.verify()
        #expect(f.client.isCharging == nil && f.client.ready?.level == nil)
        f.sync()
        r.notify(Wire.encode(.whoop4, [49, 1, 1]))
        r.notify(event(.whoop4, charging: 1, seconds: 1_799_999_954))
        #expect(f.client.ready?.level == nil)
        r.notify(full)
        #expect(f.client.ready?.level == 16 && f.client.isCharging == true)
        #expect(f.client.ready?.history?.frames.last == full)
        let newer = Fixture()
        newer.verify()
        newer.radio.notify(event(.whoop5, charging: 1))
        #expect(newer.client.ready?.level == nil && newer.client.isCharging == nil)
    }

    @Test func chargeEdgesUseFamilyAndObservationOrderAndIgnoreHistory() throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family), r = f.radio
            f.verify()
            func edge(_ code: UInt8, _ seconds: UInt32) {
                var payload: [UInt8] = [48, 1, code, 0]
                payload.appendLE(seconds)
                r.notify(Wire.encode(family, payload))
            }
            edge(21, 1_799_999_990)
            #expect(f.client.isCharging == nil)
            #expect((f.client.power.pack != nil) == (family == .whoop5))
            edge(7, 1_799_999_992)
            edge(8, 1_799_999_991)
            #expect(f.client.isCharging == true)
            edge(8, 1_799_999_995)
            #expect(f.client.isCharging == false)
            f.client.battery(try #require(f.client.ready), 68)
            f.client.battery(try #require(f.client.ready), 34, observedAt: Captures.now.addingTimeInterval(-5))
            #expect(f.client.ready?.level == 68)
            f.sync()
            r.notify(Wire.encode(family, [49, 1, 1]))
            edge(7, 1_800_000_000)
            #expect(f.client.isCharging == false)
        }
    }

    @Test func workoutKeepsOneLiveRequestPerVerifiedLinkWithImmediateData() async throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family)
            f.verify()
            let frame = Wire.encode(family, [40, 0, 0, 0, 0, 0, 0, 0, 81, 1, 0, 3])
            f.radio.notify(frame)
            let old = f.radio.link
            f.client.setWorkout(true)
            f.drain()
            #expect(f.writes.filter { $0 == 3 }.count == 1)
            f.client.setBackground(true)
            f.radio.send(.lost(old, "lost"))
            f.verify()
            f.radio.send(.value(old, 5, Data(frame)))
            #expect(f.client.ready?.realtimeAt == nil)
            f.radio.notify(frame)
            #expect(f.writes.filter { $0 == 3 }.count == 2)
            try #require(await f.client.flushLive())
            let received = f.store.batches.flatMap(\.samples)
            #expect(received.count == 2 && received.allSatisfy { $0.bpm == 81 && $0.rr == [768] })
            f.client.disconnect()
        }
    }

    @Test func workoutStillRequestsRealtimeAfterStandardOnlyOrStaleOrRemovedReading() throws {
        for condition in ["standard", "stale", "removed", "queued"] {
            let f = Fixture(.whoop4)
            f.verify()
            let c = try #require(f.client.ready)
            if condition == "standard" { f.radio.notify([0, 82], 37) }
            if condition == "stale" { c.realtimeAt = .now.advanced(by: .seconds(-3)) }
            if condition == "removed" {
                c.realtimeAt = .now
                var event: [UInt8] = [48, 0, 10, 0]
                event.appendLE(1_800_000_000)
                f.radio.notify(Wire.encode(.whoop4, event))
                #expect(c.realtimeAt == nil)
            }
            if condition == "queued" { f.client.enqueue(c, [.battery, .realtime(true)]) }
            f.client.setWorkout(true)
            f.drain()
            #expect(f.writes.filter { $0 == 3 }.count == 2)
            f.client.disconnect()
        }
    }

    @Test func onlyIdleVerifiedOwnerCanStartBackgroundHistory() async throws {
        let f = Fixture(.whoop4)
        #expect(!f.client.backgroundHistoryEligible)
        f.verify()
        #expect(f.client.backgroundHistoryEligible)
        f.client.holdAutomaticHistory(true)
        #expect(!f.client.backgroundHistoryEligible)
        f.client.setWorkout(true)
        f.client.holdAutomaticHistory(false)
        #expect(!f.client.backgroundHistoryEligible)
        try await f.client.quiesce()
        #expect(!f.client.backgroundHistoryEligible)
        let isolated = Fixture(.whoop4, allowsHistory: false)
        isolated.verify()
        #expect(!isolated.client.backgroundHistoryEligible)
        isolated.client.disconnect()
    }

    @Test func workoutRearmsStaleLiveWithoutInterruptingHistoryOrPollingBattery() throws {
        let f = Fixture(.whoop4)
        f.verify()
        let c = try #require(f.client.ready)
        f.client.setWorkout(true)
        f.drain()
        let before = f.writes.count
        f.client.maintain(c)
        #expect(f.writes.count == before)
        c.lastLive = .now.advanced(by: .seconds(-31))
        f.client.maintain(c)
        f.client.maintain(c)
        #expect(f.writes.dropFirst(before) == [3] && c.queue.isEmpty)
        f.drain()
        f.sync()
        c.lastBatteryRequest = .now.advanced(by: .seconds(-181))
        f.client.maintain(c)
        #expect(f.writes.last == 22 && c.queue.isEmpty)
    }

    @Test func batteryAndHistoryDeadlinesRemainIndependentAcrossPolicyChanges() throws {
        let f = Fixture(), client = f.client
        client.setBackground(true)
        f.verify()
        let c = try #require(client.ready)
        c.autoSync = nil
        let t = ContinuousClock.now
        c.lastHistory = t
        c.lastBatteryRequest = t.advanced(by: .seconds(-800))
        // Repeated manual completions must never push the gauge back another interval.
        #expect(client.maintenanceDeadline(c, at: t) == t.advanced(by: .seconds(100)))
        c.lastBatteryRequest = t.advanced(by: .seconds(-5))
        #expect(client.maintenanceDeadline(c, at: t) == t.advanced(by: .seconds(900)))
        c.lastBatteryRequest = t.advanced(by: .seconds(-6))
        #expect(client.maintenanceDeadline(c, at: t) == t.advanced(by: .seconds(894)))
        c.lastHistory = t.advanced(by: .seconds(-1200))
        client.setSyncPolicy(.init(powerSaving: true))
        client.battery(c, 14)
        #expect(client.maintenanceDeadline(c, at: t) == t.advanced(by: .seconds(1500)))
        var charging: [UInt8] = [48, 0, 21, 0]
        charging.appendLE(1_800_000_000)
        f.radio.notify(Wire.encode(f.family, charging))
        #expect(client.maintenanceDeadline(c, at: t) == t.advanced(by: .seconds(1500)))
        charging[2] = 7
        f.radio.notify(Wire.encode(f.family, charging))
        #expect(client.maintenanceDeadline(c, at: t) == t)
        client.maintain(c)
        #expect(f.writes.last == 34)
        client.stopHistory(c, .stalled, retry: false)
        #expect(client.maintenanceDeadline(c, at: t) >= t.advanced(by: .seconds(900)))
        client.disconnect()
    }

    @Test func gaugeDueDuringTransferResumesOnceAfterCompletionOrFailure() async throws {
        for success in [false, true] {
            let f = Fixture(.whoop4), client = f.client
            f.verify()
            f.sync()
            let c = try #require(client.ready)
            let before = f.writes.count
            c.lastBatteryRequest = .now.advanced(by: .seconds(-1000))
            client.scheduleMaintenance(c)
            client.maintain(c)
            #expect(c.maintenance == nil && f.writes.count == before)
            if success {
                f.radio.notify(Wire.encode(f.family, [49, 1, 3]))
            } else {
                client.stopHistory(c, .stalled)
                #expect(client.syncPending)
            }
            try await eventually { f.writes.count > before }
            f.drain()
            client.maintain(c)
            #expect(f.writes.dropFirst(before) == [26])
            client.disconnect()
        }
    }

    @Test func healthyGaugeDoesNotDelayWorkoutRearmOrManualRefresh() throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family), client = f.client
            f.radio.hasBatteryProfile = family == .whoop5
            client.holdAutomaticHistory(true)
            f.verify()
            let c = try #require(client.ready)
            client.setWorkout(true)
            f.drain()
            let before = f.writes.count, reads = f.radio.batteryReads.count
            c.lastLive = .now.advanced(by: .seconds(-31))
            c.lastBatteryRequest = .now.advanced(by: .seconds(-181))
            client.battery(c, 30)
            client.maintain(c)
            f.drain()
            #expect(f.writes.dropFirst(before) == [3])
            #expect(f.radio.batteryReads.count == reads && !client.syncPending)
            client.refreshBattery()
            f.drain()
            if family == .whoop5 { #expect(f.radio.batteryReads.count == reads + 1) }
            else { #expect(f.writes.last == 26) }
            client.disconnect()
        }
    }

    @Test func contactTransitionsAreForwardedAndStoredWithoutAPulse() async throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family)
            f.verify()
            for (code, seconds) in [(UInt8(10), UInt32(1_799_999_999)), (9, 1_800_000_000)] {
                var event = [48, 0, code, 0]
                event.appendLE(seconds)
                f.radio.notify(Wire.encode(family, event))
                f.radio.notify(Wire.encode(family, event))
            }
            #expect(await f.client.flushLive())
            f.client.stream.finish()
            var rows: [StrapSample] = []
            for await event in f.client.events {
                if case .sample(let sample) = event { rows.append(sample) }
            }
            #expect(rows.map(\.worn) == [false, true])
            #expect(rows.allSatisfy { $0.transport == .event && $0.bpm == nil && $0.deviceID == f.device.id })
            #expect(f.store.batches.flatMap(\.samples) == rows)
            f.client.disconnect()
        }
    }

    @Test func freshTapOnlyOnce() async {
        let f = Fixture(), r = f.radio
        f.verify()
        for t: UInt32 in [1_799_999_700,1_800_000_000,1_800_000_000,1_799_999_999] {
            var event: [UInt8] = [48,0,14,0]
            event.appendLE(t)
            r.notify(Wire.encode(f.family, event))
        }
        f.client.refreshBattery()
        f.response(26, [78,0,0,0])
        f.client.stream.finish()
        var taps = 0, charge = 0
        for await event in f.client.events {
            if case .tap(f.device.id, Captures.now) = event { taps += 1 }
            if case .battery(let reading) = event, reading.deviceID == f.device.id { charge = reading.level }
        }
        #expect(taps == 1)
        #expect(charge == 78)
    }
}

@MainActor
struct OffloadTests {
    @Test func monitorSleepsUntilFirstIdleOrProgressDeadline() {
        let t = Offload()
        let now = ContinuousClock.now
        t.lastActivity = now
        t.lastProgress = now.advanced(by: .seconds(-110))
        #expect(t.watchdogDelay(at: now, background: true) == 10)
        #expect(t.watchdogDelay(at: now, background: false) == 60)
        #expect(t.watchdogDelay(at: now.advanced(by: .seconds(11)), background: true) == 0)
        t.lastActivity = now.advanced(by: .seconds(-55))
        #expect(t.watchdogDelay(at: now, background: true) == 5)
    }

    @Test func delayedRangeCannotStartHistoryOnReconnectedLink() throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.client.setBackground(true)
        f.client.sync()
        let old = r.link, oldSeq = f.seq
        r.written()
        f.response(34, [], result: 2)
        #expect(f.writes.last == 34 && f.client.ready?.history?.requested == false)
        r.send(.lost(old, "link lost"))
        #expect(old != r.link && f.client.ready == nil)
        f.verify()
        f.client.sync()
        let current = f.seq
        r.written()
        f.response(34, [], result: 2)
        var range: [UInt8] = [1] + Array(repeating: 0, count: 32)
        for time: UInt32 in [1_799_999_000, 0, UInt32.max, 1_799_999_999] {
            range.appendLE(time)
            range.appendLE(0)
        }
        r.send(.value(old, 3, Data(Wire.encode(.whoop5, [36, 1, 34, oldSeq, 1] + range))))
        f.response(34, range, origin: oldSeq)
        #expect(f.writes.last == 34 && f.client.ready?.history?.requested == false)
        f.response(34, range, origin: current)
        let bounds = try #require(f.client.ready?.history?.bounds)
        #expect(bounds.contains(1_799_999_000) && !bounds.contains(0))
        #expect(f.writes.filter { $0 == 22 }.count == 1)
    }

    @Test func progressCallbackCanDisconnectBeforeDeferredCompletion() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.sync()
        f.client.onSyncProgress = { [weak client = f.client] _ in client?.disconnect() }
        f.block()
        try await eventually { f.writes.last == 23 }
        r.notify(Wire.encode(.whoop5, [49, 1, 3]))
        r.written()
        #expect(f.client.status == .idle && !f.client.syncPending)
        f.client.stream.finish()
        for await event in f.client.events {
            if case .synced = event { Issue.record("Published a retired completion") }
        }
    }

    @Test func whoop4LiveFloodDoesNotFillOrExtendHistory() async throws {
        let f = Fixture(.whoop4), r = f.radio
        f.verify()
        f.sync()
        let transfer = try #require(f.client.ready?.history)
        let start = Wire.encode(.whoop4, [49, 1, 1])
        r.notify(start)
        let idle = transfer.lastActivity
        let raw = Wire.encode(.whoop4, [43, 1, 0] + Array(repeating: 0, count: 1917))
        for _ in 0..<140 { r.notify(raw) }
        #expect(transfer.frames.isEmpty && transfer.lastActivity == idle)
        #expect(!transfer.stalled(at: idle.advanced(by: .seconds(59))))
        #expect(transfer.stalled(at: idle.advanced(by: .seconds(60))))
        let token: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        let end = Wire.encode(.whoop4, [49, 1, 2] + Array(repeating: 0, count: 10) + token)
        r.notify(Captures.old + end)
        try await eventually { f.writes.last == 23 }
        for _ in 0..<140 { r.notify(raw) }
        #expect(transfer.deferred.isEmpty)
        r.written()
        #expect(f.store.batches.first?.frames == [Data(start), Data(Captures.old), Data(end)])
        #expect(transfer.sampleCount == 1)
    }

    @Test func onlyDurableDistinctConfirmedBoundariesAdvanceProgress() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        var progress: [StrapSyncProgress] = []
        f.client.onSyncProgress = { progress.append($0) }
        f.sync()
        let c = try #require(f.client.ready)
        c.historyAttempts = 2
        f.block()
        try await eventually { f.writes.last == 23 }
        #expect(progress.isEmpty && c.historyAttempts == 2)
        r.written()
        let first = try #require(progress.first)
        #expect(first.deviceID == f.device.id && first.transferID == c.history?.id)
        #expect(first.blocks == 1 && first.samples == 1 && c.historyAttempts == 0)
        #expect(first.latestSample == f.store.batches.first?.samples.first?.date)
        r.notify(Captures.end)
        r.written()
        #expect(progress.count == 1)
        c.historyAttempts = 1
        var body = Array(Captures.end[8..<(Captures.end.count - 4)])
        body[17] += 1 // same first word, distinct wrap state
        r.notify(Captures.new + Wire.encode(.whoop5, body))
        try await eventually { f.writes.suffix(3) == [23, 23, 23] }
        r.written()
        #expect(progress.last?.samples == 2 && progress.last?.blocks == 2)
        #expect(c.historyAttempts == 1)
        r.notify(Wire.encode(.whoop5, [49, 1, 3]))
        f.sync()
        f.block()
        try await eventually { f.writes.last == 23 }
        f.client.disconnect()
        r.written()
        #expect(progress.count == 2)
    }

    @Test func emptyCompletionBackoffNeverBlocksManualOrReconnect() async throws {
        let f = Fixture()
        f.verify()
        let c = try #require(f.client.ready)
        for expected in [15, 15, 30, 60, 60] {
            f.sync()
            f.radio.notify(Wire.encode(.whoop5, [49, 2, 3]))
            #expect(f.client.backgroundMinutes == expected)
        }
        c.lastHistory = .now.advanced(by: .seconds(-1000))
        #expect(!f.client.syncIfDue())
        f.sync()
        f.block()
        try await eventually { f.writes.last == 23 }
        f.radio.written()
        #expect(f.client.backgroundMinutes == 15)
        f.client.disconnect()
        f.verify()
        #expect(f.client.ready?.emptyTransfers == 0)
    }

    @Test func maximumBlockKeepsExactFramesAndRenewsOnlyOnAcknowledgement() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.sync()
        let transfer = try #require(f.client.current?.history)
        let initial = transfer.lastProgress
        r.notify(Captures.start)
        let frame = Captures.new
        for _ in 0..<4094 { r.notify(frame) }
        r.notify(Captures.end)
        try await eventually { f.writes.last == 23 }
        let batch = try #require(f.store.batches.first)
        #expect(batch.samples.count == 4094)
        #expect(batch.frames.count == 4096)
        #expect(batch.frames.first == Data(Captures.start))
        #expect(batch.frames.last == Data(Captures.end))
        #expect(transfer.lastProgress == initial)
        r.written()
        let confirmed = transfer.lastProgress
        #expect(confirmed > initial)
        r.notify(Captures.end)
        f.drain()
        #expect(transfer.lastProgress == confirmed)
    }

    @Test func acknowledgementRequiresDurableCommit() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.sync()
        f.store.pause = true
        f.block()
        try await eventually { f.store.gate != nil }
        defer { f.store.resume() }
        #expect(!f.writes.contains(23))
        #expect(f.client.status == .syncing(f.device))
        let batch = try #require(f.store.batches.first)
        let replay = try StrapReplay.decode([Data(Captures.start), Data(Captures.new), Data(Captures.end)],
                                            family: .whoop5, deviceID: f.device.id, observedAt: Captures.now)
        #expect(batch == replay)
        #expect(batch.cursor == 112193)
        #expect(batch.endToken == Data(Captures.end[21..<29]))
        #expect(batch.samples.first?.rr == [602, 613])
        r.notify(Captures.end)
        #expect(f.store.batches.count == 1)
        f.store.resume()
        try await eventually { f.writes.last == 23 }
        #expect(r.writes.last?.0 == Data(Captures.frame(f.family, .acknowledge(batch.endToken!), f.seq)))
        r.notify(Wire.encode(.whoop5, [49, 1, 3]))
        #expect(f.client.status == .syncing(f.device))
        r.written()
        #expect(f.client.status == .ready(f.device))
    }

    @Test func singleStartRepeatedEndsAndDuplicateACK() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.sync()
        f.block()
        try await eventually { f.writes.last == 23 }
        r.written()
        r.notify(Captures.end)
        #expect(f.writes.suffix(2) == [23, 23])
        #expect(f.store.batches.count == 1)
        var body = Array(Captures.end[8..<(Captures.end.count - 4)])
        body[13] += 1
        let unmapped = Wire.encode(.whoop5, [47, 90, 0])
        r.notify(unmapped + Captures.new + Wire.encode(.whoop5, body))
        #expect(f.store.batches.count == 1)
        r.written()
        try await eventually { f.writes.suffix(3) == [23, 23, 23] }
        let next = try #require(f.store.batches.last)
        #expect(f.store.batches.count == 2)
        #expect(next.frames.first == Data(Captures.start))
        #expect(next.frames[1] == Data(unmapped))
        #expect(next.samples.count == 1)
        #expect(next.cursor == 112194)
        #expect(try StrapReplay.decode(next.frames, family: .whoop5, deviceID: f.device.id, observedAt: Captures.now) == next)
    }

    @Test func isolatedClientOnlyReceivesLiveReadingsEvenAfterReconnect() async throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family, allowsHistory: false), client = f.client
            #expect(!client.sync() && f.radio.started == 0)
            for _ in 0..<2 {
                client.holdAutomaticHistory(true)
                f.verify()
                client.holdAutomaticHistory(false)
                let c = try #require(client.ready)
                #expect(c.autoSync == nil)
                c.lastHistory = .now.advanced(by: .seconds(-86_400))
                client.setBackground(true)
                #expect(!client.syncIfDue())
                client.setBackground(false)
                client.setWorkout(true)
                client.setWorkout(false)
                client.maintain(c)
                #expect(!client.sync() && !client.syncPending)
                client.enqueue(c, [.range, .history, .acknowledge(Data(repeating: 1, count: 8))])
                f.drain()
                if family == .whoop5 { f.block() }
                f.radio.notify([0, 83], 37)
                await client.flushLive()
                #expect(c.history == nil)
                #expect(f.writes.allSatisfy { ![22, 23, 34].contains($0) })
                #expect(f.store.batches.last?.samples.first?.bpm == 83)
                #expect(f.store.batches.allSatisfy { !$0.historical && $0.endToken == nil })
                client.disconnect()
                client.connect(f.device.id)
            }
            client.disconnect()
        }
    }

    @Test func syncLossIsDistinctFromUnrelatedAdvisoriesAndLinkLoss() async {
        let f = Fixture(), r = f.radio
        f.verify()
        f.client.issue("Advisory")
        r.send(.lost(r.link, "lost when idle"))
        f.client.connect(f.device.id)
        f.verify()
        f.sync()
        r.send(.lost(r.link, "lost during sync"))
        f.client.connect(f.device.id)
        f.verify()
        f.sync()
        r.send(.power("off"))
        f.client.stream.finish()
        var failures: [StrapSyncFailure] = []
        for await event in f.client.events {
            if case .syncFailed(let id, let reason) = event {
                #expect(id == f.device.id)
                failures.append(reason)
            }
            if case .synced = event { Issue.record("A dropped transfer cannot complete") }
        }
        #expect(failures == [.interrupted, .interrupted])
    }

    @Test func watchdogFailurePrecedesGenuineRetryCompletion() async throws {
        let f = Fixture()
        f.verify()
        f.sync()
        let c = try #require(f.client.ready)
        let history = try #require(c.history)
        history.lastActivity = .now.advanced(by: .seconds(-61))
        f.client.monitor(c, history)
        try await eventually { c.history == nil }
        f.sync()
        f.radio.notify(Wire.encode(.whoop5, [49, 1, 3]))
        f.client.stream.finish()
        var results: [StrapEvent] = []
        for await event in f.client.events {
            switch event {
            case .syncFailed, .synced: results.append(event)
            default: break
            }
        }
        #expect(results == [.syncFailed(f.device.id, .stalled), .synced(f.device.id, Captures.now)])
    }

    @Test func failedCommitWithholdsACKAndSchedulesRetry() async throws {
        let f = Fixture()
        f.verify()
        f.sync()
        f.store.reject = true
        f.block()
        try await eventually { f.client.current?.history == nil }
        #expect(f.client.current?.autoSync != nil)
        #expect(f.client.current?.historyAttempts == 1)
        #expect(!f.writes.contains(23))
        f.store.reject = false
        f.sync()
        f.block()
        try await eventually { f.writes.last == 23 }
        #expect(f.store.batches.count == 2)
        #expect(f.store.batches.first == f.store.batches.last)
        f.client.stream.finish()
        var failures: [StrapSyncFailure] = []
        for await event in f.client.events {
            if case .syncFailed(_, let reason) = event { failures.append(reason) }
            if case .synced = event { Issue.record("An unconfirmed ACK is not a completed transfer") }
        }
        #expect(failures == [.saveFailed])
    }

    @Test func lateCommitCannotAcknowledgeOnNewConnection() async throws {
        let f = Fixture(), r = f.radio
        f.verify()
        f.sync()
        f.store.pause = true
        f.block()
        try await eventually { f.store.gate != nil }
        let old = r.link
        f.client.disconnect()
        f.client.connect(f.device.id)
        f.verify()
        #expect(old != r.link)
        f.store.resume()
        f.store.pause = false
        f.sync()
        f.block()
        try await eventually { f.writes.last == 23 }
        r.written()
        #expect(f.writes.filter { $0 == 23 }.count == 1)
        #expect(f.store.batches.count == 2)
    }

    @Test func historyBeforeRequestIsIgnored() {
        let f = Fixture(), r = f.radio
        f.verify()
        f.client.refreshBattery()
        f.client.sync()
        f.block()
        #expect(f.store.batches.isEmpty)
        #expect(f.client.current?.history?.startMarker == nil)
        r.written()
        f.response(34, [1] + Array(repeating: 0, count: 64))
        f.block()
        #expect(f.client.current?.history?.startedOnWire == false)
        #expect(f.client.current?.history?.startMarker == nil)
    }

    @Test func incompleteOrDamagedHistoryNeverAdvances() {
        let invalid = Wire.encode(.whoop5, [49, 1, 2])
        let reserved = Wire.encode(.whoop5, [49, 1, 2] + Array(repeating: 0, count: 10) + Array(repeating: 254, count: 8))
        var broken = Captures.new
        broken[91] ^= 1
        let complete = Wire.encode(.whoop5, [49, 1, 3])
        for frames in [[Captures.new], [Captures.end], [Captures.start, broken, Captures.end],
                       [Captures.start, invalid], [Captures.start, Captures.new, complete],
                       [Captures.start, Captures.new, reserved]] {
            let f = Fixture()
            f.verify()
            f.sync()
            for bytes in frames { f.radio.notify(bytes) }
            #expect(f.client.current?.history == nil)
            #expect(f.store.batches.isEmpty && !f.writes.contains(23))
        }
    }

    @Test func whoop4OffloadNoRangePreflight() async throws {
        let f = Fixture(.whoop4), r = f.radio
        f.verify()
        f.sync()
        #expect(!f.writes.contains(34))
        r.notify(Wire.encode(.whoop4, [49, 7, 1]))
        r.notify(Array(Captures.old.prefix(7)))
        r.notify(Array(Captures.old.dropFirst(7)))
        let token: [UInt8] = [8, 7, 6, 5, 4, 3, 2, 1]
        r.notify(Wire.encode(.whoop4, [49, 7, 2] + Array(repeating: 0, count: 10) + token))
        try await eventually { f.writes.last == 23 }
        let batch = try #require(f.store.batches.first)
        #expect(batch.cursor == 0x05060708)
        #expect(batch.endToken == Data(token))
        #expect(batch.samples.first?.bpm == 109)
    }

    @Test func replayRejectsIncompleteAndAmbiguousFraming() throws {
        let id = UUID()
        let live = Data(Captures.hex("aa1800ff28000f3de10100003c01e8030000000000000000c64efbea"))
        let sample = try StrapReplay.decode([live], family: .whoop4, deviceID: id, observedAt: Captures.now)
        #expect(!sample.historical && sample.samples.first?.bpm == 60 && sample.samples.first?.rr == [1000])
        let frames = [Data(Captures.start), Data(Captures.new), Data(Captures.end)]
        for invalid: [Data] in [[], [live], [frames[0]], [frames[1], frames[2]],
                                [frames[0], frames[1] + frames[1], frames[2]], frames + frames] {
            #expect(throws: StrapReplay.Failure.self) {
                try StrapReplay.decode(invalid, family: .whoop5, deviceID: id, observedAt: Captures.now)
            }
        }
    }
}

@MainActor
struct WorkloadTests {
    @Test func openIntervalsCarryFractionalSecondsAcrossReconnects() {
        let zero = ContinuousClock.now
        var ledger = WorkloadLedger(at: zero)
        for i in 0..<10 {
            let instant = zero.advanced(by: .seconds(i))
            ledger.enter(.connected, at: instant)
            ledger.enter(.syncing, at: instant + .milliseconds(100))
            ledger.enter(.offline, at: instant + .milliseconds(700))
        }
        ledger.enter(.syncing, at: zero + .seconds(10))
        let t = zero + .seconds(11)
        let snapshot = ledger.snapshot(at: t)
        #expect(snapshot == ledger.snapshot(at: t))
        #expect(snapshot.elapsedSeconds == 11 && snapshot.connectedSeconds == 8 && snapshot.syncingSeconds == 7)
        #expect(ledger.snapshot(at: t + .seconds(2)).syncingSeconds == 9)
    }

    @Test func dropsRetainWorkloadAndIgnoreRetiredLinks() async throws {
        for family in StrapFamily.allCases {
            let f = Fixture(family), r = f.radio, client = f.client
            client.setBackground(true)
            f.verify()
            let old = r.link
            let initial = client.workload
            r.notify([0, 81], 37)
            r.notify([0], 37) // malformed callbacks cost traffic but never count as samples
            f.sync()
            r.send(.lost(old, "fixture"))
            f.verify()
            r.send(.value(old, 37, Data([0, 64])))
            r.send(.batteryRead(old))
            r.send(.lost(old, "late"))
            try #require(await client.flushLive())
            let snapshot = client.workload
            #expect(snapshot.connectionAttempts == 2 && snapshot.verifiedLinks == 2)
            #expect(snapshot.linkFailures == 1 && snapshot.syncFailures == 1)
            #expect(snapshot.syncStarts == 1 && snapshot.syncCompletions == 0)
            #expect(snapshot.writes == r.writes.count)
            #expect(snapshot.writtenBytes == r.writes.reduce(0) { $0 + $1.0.count })
            #expect(snapshot.standardValues == 2 && snapshot.standardBytes == 3)
            #expect(snapshot.receivedValues >= initial.receivedValues + 2 && snapshot.receivedBytes >= 3)
            #expect(snapshot.liveSamples == 1 && snapshot.batteryReads == 0)
            #expect(snapshot.realtimeRequests == 2)
            client.connect(UUID())
            #expect(client.workload.connectionAttempts == 1 && client.workload.writes == 0)
            #expect(client.workload.liveSamples == 0 && client.workload.linkFailures == 0)
            client.disconnect()
        }
    }

    @Test func resetsNeverRescheduleAndOnlyConfirmedBlocksCount() async throws {
        let f = Fixture(), r = f.radio, client = f.client
        f.verify()
        r.send(.batteryRead(r.link))
        #expect(client.workload.batteryReads == 1)
        f.sync()
        f.block()
        try await eventually { f.writes.last == 23 }
        let writes = r.writes.count
        #expect(client.workload.acknowledgedBlocks == 0)
        client.resetWorkload()
        #expect(client.workload == StrapWorkload() && r.writes.count == writes && client.syncPending)
        r.written()
        r.notify(Captures.end)
        r.written()
        r.notify(Wire.encode(.whoop5, [49, 1, 3]))
        let snapshot = client.workload
        #expect(snapshot.writes == 1 && snapshot.acknowledgedBlocks == 1 && snapshot.historicalSamples == 1)
        #expect(snapshot.syncCompletions == 1 && snapshot.syncStarts == 0)
        #expect(snapshot.receivedValues == 2 && snapshot.receivedBytes == Captures.end.count + 16)
        f.sync()
        r.send(.power("off"))
        #expect(client.workload.linkFailures == 1 && client.workload.syncFailures == 1)
        client.disconnect()
    }
}

@MainActor
struct ZoneCueRadioTests {
    @Test func oneImmediatePatternUsesFamilySpecificRepeatCounts() {
        for family in StrapFamily.allCases {
            for top in [true, false] {
                let f = Fixture(family), client = f.client
                f.verify()
                client.setWorkout(true)
                f.drain()
                f.radio.notify([6, 81], 37)
                let before = f.writes.count
                client.cueZone(top: top, owner: f.device.id, pulse: Captures.now)
                f.drain()
                client.cueZone(top: top, owner: f.device.id, pulse: Captures.now)
                #expect(f.writes.count == before + 1)
                let payload: [UInt8] = family == .whoop4 ? [79, 2, top ? 3 : 1, 0, 0, 0]
                    : [19, 1, 47, 152, 0, 0, 0, 0, 0, 0, 0, 0, top ? 2 : 0]
                #expect(f.radio.writes.last?.0 == Data(Wire.encode(family, [35, f.seq] + payload)))
                #expect(!f.writes.contains(68))
                client.disconnect()
            }
        }
    }

    @Test func workoutCuesNeverQueueBehindAWriteOrSurviveLostContext() throws {
        for condition in ["unknown", "idle", "wrong", "pulse", "late", "alarm", "busy", "sync", "removed", "newLink"] {
            let f = Fixture(.whoop4), client = f.client
            f.verify()
            if condition != "idle" { client.setWorkout(true) }
            f.drain()
            f.radio.notify([condition == "unknown" ? 0 : 6, 81], 37)
            let c = try #require(client.ready)
            switch condition {
            case "late": c.lastLive = .now.advanced(by: .seconds(-4))
            case "alarm": c.alarm = AlarmRequest(target: nil, retry: false)
            case "busy": client.refreshBattery()
            case "sync": f.sync()
            case "removed":
                var body: [UInt8] = [48, 1, 10, 0]
                body.appendLE(UInt32(Captures.now.timeIntervalSince1970))
                f.radio.notify(Wire.encode(.whoop4, body), 4)
                #expect(c.worn == false)
            case "newLink":
                client.disconnect()
                f.verify()
            default: break
            }
            let before = f.writes.count
            let id = condition == "wrong" ? UUID() : f.device.id
            let pulse = condition == "pulse" ? Captures.now.addingTimeInterval(-1) : Captures.now
            client.cueZone(top: true, owner: id, pulse: pulse)
            f.drain()
            #expect(f.writes.count == before, "deferred cue on \(condition)")
            client.disconnect()
        }
    }
}
