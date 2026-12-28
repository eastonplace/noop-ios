import Foundation
import NOOPBluetooth
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Observation

/// One non-observable rolling window per verified workout stream. Only the
/// explicit switches are persisted. The existing interval switch grants nothing.
@MainActor @Observable
final class ZoneCues {
    private(set) var enabled = Set<ZoneCue>()
    private(set) var device: UUID?
    @ObservationIgnored private var token: SourceToken?
    @ObservationIgnored private var key: String?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored private var crossing = ZoneCrossings()
    @ObservationIgnored private var after = Date.distantFuture

    func bind(_ session: SourceSession, preferences: Preferences, testing: Bool) {
        enabled = []
        crossing = ZoneCrossings()
        device = nil
        key = nil
        defaults = nil
        token = nil
        guard !testing, !session.store.isIsolated, session.source.kind == "liveBLE",
              let id = session.source.peripheralID else { return }
        device = id
        token = session.token
        let suffix = Data((session.id + "." + id.uuidString).utf8).contentID
        let key = preferences.scoped("noop3.zoneCues." + suffix)
        self.key = key
        defaults = preferences.defaults
        enabled = Set((preferences.defaults.stringArray(forKey: key) ?? []).compactMap(ZoneCue.init(rawValue:)))
        after = Date()
    }

    func select(_ cue: ZoneCue, on: Bool, device: UUID) {
        guard device == self.device, let key, let defaults else { return }
        if on { enabled.insert(cue) } else { enabled.remove(cue) }
        defaults.set(enabled.map(\.rawValue).sorted(), forKey: key)
        after = Date()
        interrupt()
    }

    func interrupt() { crossing.interrupt() }

    func observe(_ sample: StrapSample, in hub: Hub) {
        guard !enabled.isEmpty, !hub.launch.quiet else { return }
        let now = Date()
        guard hub.ready, !hub.needsConnection, !hub.changingSource, hub.source?.token == token,
              sample.deviceID == device, sample.date > after, sample.bpm != nil,
              sample.transport == .realtime || sample.transport == .standard,
              hub.wrist.verified, !hub.wrist.busy, hub.wrist.heart.worn == true,
              hub.wrist.heart.last?.at == sample.date,
              let radio = hub.wrist.radio, radio.activeID == device,
              let reading = hub.training.recordedZone(at: sample.date) else {
            interrupt()
            return
        }
        guard let cue = crossing.observe(workout: reading.workout, segment: reading.segment, zone: reading.zone,
                                        at: sample.date, now: now, enabled: enabled),
              !hub.wake.awaitingClear,
              hub.wake.lastRing.map({ now.timeIntervalSince($0) > 300 }) ?? true,
              hub.wake.confirmed.map({ abs($0.timeIntervalSince(now)) > 300 }) ?? true,
              hub.wake.next.map({ $0.date.timeIntervalSince(now) > 1800 }) ?? true else { return }
        radio.cueZone(top: cue == .top, owner: sample.deviceID, pulse: sample.date)
    }
}
