import Foundation
import Testing
import NOOPPipeline
import NOOPStorage
@testable import NOOPBluetooth
@testable import NOOPDeviceTools

private let start = Date(timeIntervalSince1970: 1_800_000_000)
private let wearer = UUID()

private func sample(_ second: Int, transport: StrapSample.Transport = .standard, id: UUID = wearer,
                    rr: [Int]? = nil) -> StrapSample {
    var value = StrapSample(deviceID: id, family: .whoop4, transport: transport, date: start.addingTimeInterval(Double(second)))
    value.rr = rr ?? [second.isMultiple(of: 2) ? 990 : 1010]
    return value
}

private func capture() -> SpotCheck {
    var check = SpotCheck(device: wearer, start: start)
    for i in 0..<60 { check.append(sample(i), elapsed: Double(i)) }
    return check
}

struct SpotCheckTests {
    @Test func singleStreamAndNoRepeatNotifications() throws {
        var check = SpotCheck(device: wearer, start: start)
        for i in 0...60 {
            check.append(sample(i), elapsed: Double(i))
            check.append(sample(i), elapsed: Double(i))
            check.append(sample(i, transport: .realtime), elapsed: Double(i))
        }
        let reading = try #require(check.finish())
        #expect(reading.transport == .standard)
        #expect(reading.meanRate == 60)
        #expect(reading.intervals == 60)
        #expect(reading.rmssd == 20)
    }

    @Test func mismatchedAndDelayedEventsStayOut() {
        var check = SpotCheck(device: wearer, start: start)
        check.append(sample(-1), elapsed: 0)
        check.append(sample(1, id: UUID()), elapsed: 1)
        check.append(sample(2, transport: .historical), elapsed: 2)
        check.append(sample(3), elapsed: 10)
        check.append(sample(60), elapsed: 60)
        #expect(check.channel == nil)
        #expect(check.finish() == nil)
    }

    @Test func insufficientSignalOrImpossibleCoverage() {
        for pattern in [[200], [2200], [400, 800, 1000], [350], []] {
            var check = SpotCheck(device: wearer, start: start)
            for i in 0..<60 { check.append(sample(i, rr: pattern), elapsed: Double(i)) }
            #expect(check.finish() == nil)
        }
    }

    @Test func noDifferenceIsCalculatedAcrossGap() throws {
        var check = SpotCheck(device: wearer, start: start)
        for i in 0..<60 where !(25..<34).contains(i) {
            check.append(sample(i, rr: [i < 25 ? 930 : 1050]), elapsed: Double(i))
        }
        let reading = try #require(check.finish())
        #expect(reading.intervals == 51)
        #expect(reading.rmssd == 0)
    }

    @Test func archiveIsSourceScopedAndStoresNoRawSeries() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = try HealthStore(url: dir.appending(path: "spot.sqlite"))
        let source = Source(id: "A", model: "WHOOP 4", peripheralID: wearer)
        let a = try await SourceSession.activate(source, in: store)
        let record = try #require(capture().finish())
        try await record.save(in: a)
        try await record.save(in: a)
        let json = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!json.contains("beats") && !json.contains(wearer.uuidString))
        #expect(try await CheckResult.recent(in: a) == [record])
        let b = try await SourceSession.activate(.init(id: "B", model: "WHOOP 5"), in: store)
        #expect(try await CheckResult.recent(in: b).isEmpty)
        await #expect(throws: StorageError.self) { try await record.delete(in: a) }
        let again = try await SourceSession.activate(source, in: store)
        #expect(try await CheckResult.recent(in: again) == [record])
        try await record.delete(in: again)
        #expect(try await CheckResult.recent(in: again).isEmpty)
    }
}

struct ReportTests {
    @Test func onlyCoarseLabelsAndElapsedTimeLeaveSession() {
        let secret = "private UUID " + wearer.uuidString
        var log = ConnectionLog()
        for i in 0..<64 { log.add(.tap, at: start.addingTimeInterval(Double(i))) }
        log.add(.alarmVerified, at: start.addingTimeInterval(64))
        log.add(.ready, at: start.addingTimeInterval(65))
        log.add(EventLabel(.unavailable(secret), for: wearer)!, at: start.addingTimeInterval(66))
        #expect(log.rows.count == 64)
        #expect(log.rows.first?.at == start.addingTimeInterval(3))
        let report = log.report(family: .whoop5, policy: SyncPolicy())
        #expect(report.contains("+0s  Verified"))
        #expect(report.contains("+1s  Bluetooth"))
        #expect(!report.contains("Tap") && !report.contains("Alarm"))
        #expect(!report.contains(secret) && !report.contains("1800000000"))
        #expect(EventLabel(.connecting(UUID()), for: wearer) == nil)
        #expect(EventLabel(issue: StrapLinkIssue.timedOut.rawValue) == .timeout)
        #expect(EventLabel(issue: StrapLinkIssue.failed.rawValue) == .failed)
        #expect(EventLabel(issue: StrapLinkIssue.disconnected.rawValue) == .lost)
        let unknown = EventLabel(issue: StrapLinkIssue.failed.rawValue + secret)
        #expect(unknown == .issue)
        log.add(unknown, at: start.addingTimeInterval(67))
        #expect(!log.report(family: nil, policy: SyncPolicy()).contains(wearer.uuidString))
    }

    @MainActor @Test func settingsMigrateAndStopClearsEphemeralState() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "noopPowerSaving")
        defaults.set(true, forKey: "noopLowRefresh")
        defaults.set(25, forKey: "noopPowerSavingBatteryPct")
        let tools = DeviceTools(defaults: defaults)
        #expect(tools.backgroundMinutes == 60)
        #expect(tools.policy.threshold == 25)
        #expect(!tools.alwaysLive)
        tools.policy.alwaysLive = true
        #expect(DeviceTools(defaults: defaults).alwaysLive)
        tools.policy.hourly = false
        tools.policy.minutes = 30
        #expect(SyncPolicy(defaults: defaults).backgroundMinutes(battery: 26) == 30)
        #expect(SyncPolicy(defaults: defaults).backgroundMinutes(battery: 25) == 45)
        #expect(SyncPolicy(defaults: defaults).alwaysLive)
        tools.begin()
        #expect(!tools.running && tools.result == nil && tools.problem != nil)
        tools.stop()
        #expect(tools.problem == nil && tools.saved.isEmpty && !tools.verified)
    }
}

@MainActor
private final class InertRadio: Radio {
    var receive: ((RadioEvent) -> Void)?
    var link: UUID?
    var ticket: UInt64?
    func start() {}
    func scan(_ enabled: Bool) {}
    func connect(_ device: UUID, link: UUID) { self.link = link }
    func cancel() {}
    func subscribe(_ link: UUID) {}
    func readBattery(_ link: UUID) -> Bool { false }
    func write(_ bytes: Data, link: UUID, ticket: UInt64) { self.ticket = ticket }
}

@MainActor @Test func sessionOnlyObservesItsOwnVerifiedFeedAndCancelsOnLoss() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = try HealthStore(url: dir.appending(path: "spot.sqlite"))
    let session = try await SourceSession.activate(.init(id: "A", model: "WHOOP 4", peripheralID: wearer), in: store)
    let radio = InertRadio()
    let client = StrapClient(radio: radio, now: { start }, commit: { _ in })
    let tools = DeviceTools(defaults: UserDefaults(suiteName: UUID().uuidString)!)
    tools.bind(client: client, session: session)
    let device = StrapDevice(id: wearer, name: "Personal name", family: .whoop4, rssi: -77)
    tools.receive(.status(.ready(device)))
    #expect(!tools.verified)
    client.start(savedID: wearer)
    radio.receive?(.power(nil))
    let link = try #require(radio.link)
    radio.receive?(.identified(link, device))
    let ticket = try #require(radio.ticket)
    radio.receive?(.written(link, ticket))
    for channel in device.family.channels { radio.receive?(.listening(link, channel)) }
    tools.receive(.status(client.status))
    #expect(tools.verified)
    tools.receive(.battery(.init(deviceID: UUID(), level: 9, charging: false, observedAt: start)))
    #expect(tools.battery == nil)
    tools.receive(.battery(.init(deviceID: wearer, level: 9, charging: false, observedAt: start)))
    #expect(tools.battery == nil)
    let verifiedLink = try #require(client.ready)
    tools.receive(.battery(StrapBattery(verifiedLink, level: 21, observedAt: start)))
    #expect(tools.battery == 21)
    tools.receive(.battery(StrapBattery(verifiedLink, level: 8, observedAt: start.addingTimeInterval(-1))))
    #expect(tools.battery == 21)
    tools.begin()
    #expect(tools.running)
    var beat = StrapSample(deviceID: wearer, family: .whoop4, transport: .standard, date: Date())
    beat.rr = [1000]
    tools.receive(.sample(beat))
    tools.tick()
    #expect(tools.count == 1)
    beat.worn = false
    tools.receive(.sample(beat))
    #expect(!tools.running && tools.count == 0)
    beat.worn = true
    tools.receive(.sample(beat))
    tools.begin()
    #expect(tools.running)
    client.disconnect()
    tools.receive(.status(client.status))
    #expect(!tools.running && !tools.verified && tools.lastBeat == nil)
    #expect(!tools.log.report(family: tools.family, policy: tools.policy).contains(device.name))
    tools.stop()
    #expect(tools.log.rows.isEmpty)
}
