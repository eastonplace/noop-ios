import Foundation
import CoreBluetooth

/// Only stable, non-identifying categories cross the radio boundary.
public enum StrapLinkIssue: String, Sendable {
    case timedOut = "WHOOP connection timed out."
    case failed = "WHOOP could not connect."
    case disconnected = "WHOOP disconnected."

    init(error: Error?, connecting: Bool) {
        if let error = error as? CBError, error.code == .connectionTimeout { self = .timedOut }
        else { self = connecting ? .failed : .disconnected }
    }
}

/// CoreBluetooth objects never leave Apple's main delegate queue. The link ID is
/// private to an attempt and changes on every reconnect, including restoration.
enum RadioEvent {
    case power(String?)
    case found(StrapDevice)
    case pending(UUID)
    case connected(UUID)
    case identified(UUID, StrapDevice)
    case listening(UUID, UInt8)
    case written(UUID, UInt64)
    case value(UUID, UInt8, Data)
    case batteryRead(UUID)
    case batteryReadFailed(UUID)
    case lost(UUID, String)
}

@MainActor
protocol Radio: AnyObject {
    var receive: ((RadioEvent) -> Void)? { get set }
    func start()
    func scan(_ enabled: Bool)
    func connect(_ device: UUID, link: UUID)
    func cancel()
    func subscribe(_ link: UUID)
    func readBattery(_ link: UUID) -> Bool
    func write(_ bytes: Data, link: UUID, ticket: UInt64)
}

@MainActor
final class AppleRadio: NSObject, Radio, @preconcurrency CBCentralManagerDelegate {
    var receive: ((RadioEvent) -> Void)?
    private var manager: CBCentralManager?
    private var seen: [UUID: CBPeripheral] = [:]
    private var restored: [UUID: CBPeripheral] = [:]
    private var attempt: Attempt?
    private var waitingForDisconnect: CBPeripheral?
    private var next: (UUID, UUID)?
    private var scanning = false
    private var wanted: (UUID, UUID)?
    private static let services = StrapFamily.allCases.map { CBUUID(string: $0.uuid()) }

    func start() {
        guard manager == nil else {
            if let manager { centralManagerDidUpdateState(manager) }
            return
        }
        #if os(iOS)
        let options: [String: Any] = [
            CBCentralManagerOptionRestoreIdentifierKey: "com.openwhoop.ble.central",
            CBCentralManagerOptionShowPowerAlertKey: false
        ]
        #else
        let options: [String: Any] = [:]
        #endif
        manager = CBCentralManager(delegate: self, queue: .main, options: options)
    }

    func scan(_ enabled: Bool) {
        if enabled && !scanning { seen.removeAll() }
        scanning = enabled
        updateScan()
    }

    private func updateScan() {
        guard let manager, manager.state == .poweredOn else { return }
        if scanning || wanted != nil {
            if !manager.isScanning { manager.scanForPeripherals(withServices: Self.services) }
        } else if manager.isScanning { manager.stopScan() }
    }

    func connect(_ device: UUID, link: UUID) {
        guard let manager, manager.state == .poweredOn else {
            receive?(.lost(link, "Bluetooth unavailable"))
            return
        }
        if waitingForDisconnect != nil {
            next = (device, link)
            return
        }
        if let p = restored.removeValue(forKey: device) {
            attach(p, link: link, inherited: p.state == .connected)
        } else if let p = seen[device] ?? manager.retrievePeripherals(withIdentifiers: [device]).first {
            attach(p, link: link)
        } else {
            wanted = (device, link)
            updateScan()
        }
    }

    private func attach(_ p: CBPeripheral, link: UUID, inherited: Bool = false) {
        guard let manager else { return }
        wanted = nil
        updateScan()
        let connection = Attempt(peripheral: p, link: link, inherited: inherited, manager: manager) { [weak self] in
            self?.receive?($0)
        }
        attempt = connection
        p.delegate = connection
        switch p.state {
        case .connected:
            connection.discover()
        case .connecting:
            // Restored with a standing request for the selected target.
            receive?(.pending(link))
        case .disconnected:
            manager.connect(p, options: nil)
            receive?(.pending(link))
        case .disconnecting:
            // Wait for the close callback under the original deadline.
            break
        @unknown default:
            receive?(.lost(link, StrapLinkIssue.failed.rawValue))
        }
    }

    func cancel() {
        wanted = nil
        next = nil
        updateScan()
        guard let active = attempt else { return }
        attempt = nil
        let p = active.peripheral
        p.delegate = nil
        if p.state != .disconnected, manager?.state == .poweredOn {
            waitingForDisconnect = p
            manager?.cancelPeripheralConnection(p)
        }
    }

    func subscribe(_ link: UUID) {
        guard attempt?.link == link else { return }
        attempt?.subscribe()
    }

    func readBattery(_ link: UUID) -> Bool {
        guard attempt?.link == link else { return false }
        return attempt?.readBattery() == true
    }

    func write(_ bytes: Data, link: UUID, ticket: UInt64) {
        guard attempt?.link == link else { return }
        attempt?.write(bytes, ticket: ticket)
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central === manager else { return }
        let reason: String
        switch central.state {
        case .poweredOn:
            receive?(.power(nil))
            updateScan()
            // A restored peripheral is not an authorization. Only the explicitly
            // selected ID may proceed, and it must complete full discovery again.
            for p in restored.values where p !== attempt?.peripheral {
                central.cancelPeripheralConnection(p)
            }
            restored.removeAll()
            return
        case .unauthorized: reason = "Allow Bluetooth for NOOP in Settings."
        case .poweredOff: reason = "Turn on Bluetooth to connect."
        case .unsupported: reason = "Bluetooth is unavailable on this device."
        case .unknown, .resetting: reason = "Waiting for Bluetooth."
        @unknown default: reason = "Bluetooth is unavailable."
        }
        seen.removeAll()
        attempt?.peripheral.delegate = nil
        attempt = nil
        wanted = nil
        next = nil
        waitingForDisconnect = nil
        receive?(.power(reason))
    }

    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard central === manager else { return }
        for p in dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [] {
            restored[p.identifier] = p
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover p: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard central === manager, central.state == .poweredOn else { return }
        if let (id, link) = wanted, p.identifier == id { attach(p, link: link); return }
        guard scanning else { return }
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? [])
            + (advertisementData[CBAdvertisementDataOverflowServiceUUIDsKey] as? [CBUUID] ?? [])
        guard let index = Self.services.firstIndex(where: { services.contains($0) }) else { return }
        guard seen.count < 64 || seen[p.identifier] != nil else { return }
        seen[p.identifier] = p
        let family = StrapFamily.allCases[index]
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        receive?(.found(.init(id: p.identifier, name: name ?? p.name ?? family.title,
                              family: family, rssi: RSSI.intValue == 127 ? nil : RSSI.intValue)))
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        guard p === attempt?.peripheral, p.state == .connected else { return }
        attempt?.discover()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        closed(p, reason: StrapLinkIssue(error: error, connecting: false))
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        closed(p, reason: StrapLinkIssue(error: error, connecting: true))
    }

    private func closed(_ p: CBPeripheral, reason: StrapLinkIssue) {
        if p === waitingForDisconnect {
            waitingForDisconnect = nil
            if let (device, link) = next {
                next = nil
                connect(device, link: link)
            }
        } else if let current = attempt, current.peripheral === p {
            p.delegate = nil
            attempt = nil
            receive?(.lost(current.link, reason.rawValue))
        }
    }
}

/// Ryan BLEManager #613. A connected restoration may inherit a silent
/// subscription. A reported ON before our OFF completes proves nothing.
/// One instance per attempt and one transition sequence per characteristic.
struct NotificationCycle {
    enum Action { case disable, enable, listening, failed, ignore }
    private enum Phase { case disabling, enabling, rearming, active }
    private var states: [UInt8: Phase] = [:]
    private let inherited: Bool

    init(inherited: Bool) { self.inherited = inherited }

    mutating func begin(_ channel: UInt8, notifying: Bool) -> Action {
        guard states[channel] == nil else { return .ignore }
        if inherited && notifying {
            states[channel] = .disabling
            return .disable
        }
        states[channel] = .enabling
        return .enable
    }

    mutating func callback(_ channel: UInt8, notifying: Bool, failed: Bool) -> Action {
        guard let state = states[channel] else { return .ignore }
        if !failed {
            switch state {
            case .disabling:
                guard !notifying else { return .ignore }
                states[channel] = .rearming
                return .enable
            case .rearming where !notifying: return .ignore
            case .active where notifying: return .ignore
            case .enabling, .rearming, .active:
                if notifying {
                    states[channel] = .active
                    return .listening
                }
            }
        }
        states[channel] = nil
        return .failed
    }
}

@MainActor
private final class Attempt: NSObject, @preconcurrency CBPeripheralDelegate {
    let peripheral: CBPeripheral
    let link: UUID
    private let emit: (RadioEvent) -> Void
    private weak var manager: CBCentralManager?
    private var cycle: NotificationCycle
    private var ownsLink: Bool {
        manager?.state == .poweredOn && peripheral.state == .connected && peripheral.delegate === self
    }
    private var family: StrapFamily?
    private var mapped: [UInt8: CBCharacteristic] = [:]
    private var service: CBService?
    private var requested = false
    private var activeTicket: UInt64?
    private var requestedBattery = false
    private var batteryReadAt: ContinuousClock.Instant?
    private let hr = CBUUID(string: "180d")
    private let battery = CBUUID(string: "180f")

    init(peripheral: CBPeripheral, link: UUID, inherited: Bool, manager: CBCentralManager,
         emit: @escaping (RadioEvent) -> Void) {
        self.manager = manager
        cycle = NotificationCycle(inherited: inherited)
        self.peripheral = peripheral
        self.link = link
        self.emit = emit
    }

    func discover() {
        guard !requested else { return }
        requested = true
        emit(.connected(link))
        let custom = StrapFamily.allCases.map { CBUUID(string: $0.uuid()) }
        peripheral.discoverServices(custom + [hr, battery])
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard p === peripheral, service == nil else { return }
        let all = p.services ?? []
        let matches = StrapFamily.allCases.compactMap { family -> (StrapFamily, CBService)? in
            all.first { $0.uuid == CBUUID(string: family.uuid()) }.map { (family, $0) }
        }
        guard error == nil, matches.count == 1, let (family, custom) = matches.first else {
            emit(.lost(link, "No unique supported WHOOP service."))
            return
        }
        self.family = family
        service = custom
        p.discoverCharacteristics(([2] + family.channels).map { CBUUID(string: family.uuid($0)) }, for: custom)
        for s in all where s.uuid == hr || (family == .whoop5 && s.uuid == battery) {
            p.discoverCharacteristics([CBUUID(string: s.uuid == hr ? "2a37" : "2a19")], for: s)
        }
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard p === peripheral, ownsLink, let family else { return }
        if s !== service {
            guard error == nil, s.uuid == hr || s.uuid == battery else { return }
            let measurement = s.uuid == hr
            let id = CBUUID(string: measurement ? "2a37" : "2a19")
            guard let c = s.characteristics?.first(where: { $0.uuid == id }) else { return }
            let channel: UInt8 = measurement ? 37 : 19
            guard mapped[channel] == nil else { return }
            mapped[channel] = c
            if measurement {
                if c.properties.contains(.notify) { listen(channel, c) }
            } else if requestedBattery { _ = readBattery() }
            return
        }
        guard mapped[2] == nil else { return }
        var found: [UInt8: CBCharacteristic] = [:]
        for n in [2] + family.channels {
            let id = CBUUID(string: family.uuid(n))
            guard error == nil, let c = s.characteristics?.first(where: { $0.uuid == id }),
                  n == 2 ? c.properties.contains(.write) : !c.properties.intersection([.notify, .indicate]).isEmpty else {
                emit(.lost(link, "Required WHOOP characteristic unavailable."))
                return
            }
            found[n] = c
        }
        mapped.merge(found) { _, new in new }
        emit(.identified(link, .init(id: p.identifier, name: p.name ?? family.title, family: family, rssi: nil)))
    }

    // Discovery can finish before or after verification. Never initiate a
    // standard battery read until this exact link has passed verification.
    func readBattery() -> Bool {
        guard family == .whoop5, ownsLink else { return false }
        requestedBattery = true
        guard let c = mapped[19] else { return false }
        if c.properties.contains(.notify) { listen(19, c) }
        guard c.properties.contains(.read) else { return false }
        if let batteryReadAt, batteryReadAt.duration(to: .now) < .seconds(8) { return true }
        batteryReadAt = .now
        emit(.batteryRead(link))
        peripheral.readValue(for: c)
        return true
    }

    func subscribe() {
        guard let family else { return }
        for channel in family.channels {
            guard let c = mapped[channel] else { return }
            listen(channel, c)
        }
    }

    private func listen(_ channel: UInt8, _ c: CBCharacteristic) {
        guard ownsLink else { return }
        switch cycle.begin(channel, notifying: c.isNotifying) {
        case .disable: peripheral.setNotifyValue(false, for: c)
        case .enable: peripheral.setNotifyValue(true, for: c)
        default: break
        }
    }

    func write(_ bytes: Data, ticket: UInt64) {
        guard let c = mapped[2], activeTicket == nil, peripheral.state == .connected,
              bytes.count <= peripheral.maximumWriteValueLength(for: .withResponse) else {
            emit(.lost(link, "WHOOP command channel unavailable."))
            return
        }
        activeTicket = ticket
        peripheral.writeValue(bytes, for: c, type: .withResponse)
    }

    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, c === mapped[2], let ticket = activeTicket else { return }
        activeTicket = nil
        if error == nil { emit(.written(link, ticket)) }
        else { emit(.lost(link, "WHOOP did not confirm a Bluetooth write.")) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, ownsLink, let channel = mapped.first(where: { $0.value === c })?.key else { return }
        switch cycle.callback(channel, notifying: c.isNotifying, failed: error != nil) {
        case .enable: p.setNotifyValue(true, for: c)
        case .listening where channel < 10: emit(.listening(link, channel))
        case .failed where channel < 10: emit(.lost(link, "WHOOP notifications unavailable."))
        default: break
        }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard p === peripheral, let channel = mapped.first(where: { $0.value === c })?.key else { return }
        if channel == 19, batteryReadAt != nil {
            batteryReadAt = nil
            guard error == nil, let data = c.value, data.count == 1, let level = data.first, level <= 100 else {
                emit(.batteryReadFailed(link))
                return
            }
        }
        guard error == nil, let data = c.value else {
            if channel < 10 { emit(.lost(link, "WHOOP notification interrupted.")) }
            return
        }
        emit(.value(link, channel, data))
    }

    func peripheral(_ p: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        if p === peripheral, invalidatedServices.contains(where: { $0 === service }) {
            emit(.lost(link, "WHOOP services changed."))
        }
    }
}
