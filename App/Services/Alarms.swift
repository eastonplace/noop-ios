import Foundation
import NOOPBluetooth
import NOOPLogic
import NOOPStorage
import NOOPPipeline
import Observation

/// A preview vibration may never be acknowledged. Keep its reservation apart
/// from the exact alarm's fired receipt and scoped to this library and device.
@MainActor
struct EarlyWakeReceipts {
    private let defaults: UserDefaults
    private let key: String

    init(_ preferences: Preferences, device: UUID) {
        defaults = preferences.defaults
        key = preferences.scoped("noop3.wake.early." + Data(device.uuidString.utf8).contentID)
    }

    @discardableResult
    func reserve(_ alarm: Date, now: Date) -> Bool {
        guard (10...1800).contains(alarm.timeIntervalSince(now)) else { return false }
        // A wearer may change the schedule, then restore the earlier time.
        var dates = (defaults.array(forKey: key) as? [Date] ?? []).filter { $0 > now }
        guard !dates.contains(alarm), dates.count < 32 else { return false }
        dates.append(alarm)
        defaults.set(dates, forKey: key)
        return defaults.array(forKey: key) as? [Date] == dates
    }
}

@MainActor @Observable
final class Alarms {
    private(set) var next: AlarmOccurrence?
    private(set) var evidence = "No active alarms"
    private(set) var confirmed: Date?
    private(set) var lastRing: Date?
    @ObservationIgnored private weak var preferences: Preferences?
    @ObservationIgnored private weak var wrist: Wrist?
    @ObservationIgnored private weak var alerts: Alerts?
    @ObservationIgnored private var session: SourceSession?
    @ObservationIgnored private var tracked = AlarmTracker()
    var awaitingClear: Bool { tracked.awaitingClear }
    @ObservationIgnored private var consumed: Date?
    @ObservationIgnored private var lastProbe = Date.distantPast
    @ObservationIgnored private var candidate: Date?
    @ObservationIgnored private var connected = false
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var deadline: Task<Void, Never>?
    @ObservationIgnored private var probe: Task<Void, Never>?
    @ObservationIgnored var isTraining: @MainActor () -> Bool = { false }
    private var clearKey: String { preferences?.scoped("noop3.wake.clear.\(session?.id ?? "unknown")") ?? "unavailable" }
    private var fireKey: String { preferences?.scoped("noop3.wake.fired.\(session?.id ?? "unknown")") ?? "unavailable" }

    func bind(_ session: SourceSession, preferences: Preferences, wrist: Wrist, alerts: Alerts) {
        stop()
        self.preferences = preferences
        self.wrist = wrist
        self.alerts = alerts
        self.session = session
        if preferences.defaults.bool(forKey: clearKey) { tracked.requireClear() }
        consumed = preferences.defaults.object(forKey: fireKey) as? Date
        refresh()
    }

    func stop() {
        retry?.cancel()
        deadline?.cancel()
        probe?.cancel()
        tracked = AlarmTracker()
        session = nil
        next = nil
        consumed = nil
        confirmed = nil
        lastRing = nil
        connected = false
        candidate = nil
        lastProbe = .distantPast
    }

    func connection(_ ready: Bool) {
        guard connected != ready else { return }
        connected = ready
        if !ready {
            tracked.resetConnection()
            confirmed = nil
            probe?.cancel()
            retry?.cancel()
        }
        refresh()
    }

    func edited(wasEnabled: Bool) {
        guard let prefs = preferences else { return }
        if wasEnabled && !prefs.value.alarms.contains(where: { $0.enabled }) {
            prefs.defaults.set(true, forKey: clearKey)
            tracked.requireClear()
        }
        if prefs.value.alarms.contains(where: { $0.enabled }) {
            prefs.defaults.removeObject(forKey: clearKey)
        }
        consumed = nil
        prefs.defaults.removeObject(forKey: fireKey)
        confirmed = nil
        tracked.resetConnection()
        candidate = nil
        probe?.cancel()
        refresh()
    }

    func refresh() {
        guard let preferences, session != nil else { return }
        let now = Date()
        let occurrence = AlarmOccurrence.next(preferences.value.alarms, after: now, consumed: consumed)
        if occurrence != next {
            next = occurrence
            confirmed = nil
            candidate = nil
            probe?.cancel()
            deadline?.cancel()
            if let date = occurrence?.date {
                deadline = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow + 2))) } catch { return }
                    self?.refresh()
                }
            }
        }
        let ready = connected && wrist?.verified == true
        let command = tracked.plan(occurrence?.date, connected: ready, now: now)
        guard ready else {
            evidence = tracked.awaitingClear ? "Reconnect to clear the wrist alarm" :
                (occurrence == nil ? "No active alarms" : "Waiting for WHOOP")
            return
        }
        switch command {
        case .arm(let date):
            evidence = "Checking the wrist alarm…"
            wrist?.radio?.setAlarm(date)
        case .clear:
            evidence = "Clearing the wrist alarm…"
            wrist?.radio?.setAlarm(nil)
        case .none:
            if tracked.cleared { evidence = "Wrist alarm cleared" }
            else if tracked.attempts >= 3 && confirmed == nil { evidence = "Not verified on your wrist" }
            else if occurrence == nil && !tracked.awaitingClear { evidence = "No active alarms" }
            return
        }
        retry?.cancel()
        retry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(16)) } catch { return }
            self?.refresh()
        }
    }

    func received(_ event: StrapAlarm) {
        switch event {
        case .pending: break
        case .unverified:
            confirmed = nil
            evidence = "Not verified on your wrist"
        case .confirmed(let date):
            if tracked.receive(date) {
                retry?.cancel()
                confirmed = tracked.confirmed
                evidence = date == nil ? "Wrist alarm cleared" : "Verified on your wrist"
                preferences?.defaults.removeObject(forKey: clearKey)
            }
        case .fired(let time):
            guard abs(time.timeIntervalSinceNow) <= 120 else { return }
            lastRing = time
            guard let next, abs(next.date.timeIntervalSince(time)) <= 120 else { return }
            consumed = next.date
            preferences?.defaults.set(next.date, forKey: fireKey)
            confirmed = nil
            tracked.resetConnection()
            refresh()
        }
    }

    func tapped(_ time: Date) {
        guard abs(time.timeIntervalSinceNow) < 15 else { return }
        alerts?.interacted(at: time)
    }

    func observe(worn: Bool?, at time: Date) {
        let now = Date()
        guard let session, let current = next, current.mode != .exactTime, current.date == confirmed,
              let preferences, !isTraining(), connected, worn != false, candidate != current.date,
              (10...1800).contains(current.date.timeIntervalSince(now)), abs(now.timeIntervalSince(time)) < 15,
              now.timeIntervalSince(lastProbe) >= 120 else { return }
        lastProbe = now
        let options = preferences.options(day: now, clock: .init(), source: session.id, resting: nil)
        probe?.cancel()
        probe = Task { [weak self] in
            guard let evidence = try? await session.wakeEvidence(now: now, options: options), !Task.isCancelled,
                  let self, self.session?.token == session.token, self.next == current, self.connected,
                  self.confirmed == current.date, self.wrist?.heart.worn != false,
                  self.wrist?.heart.bpm(at: Date()) != nil, !self.isTraining(), !evidence.awake,
                  current.canWakeEarlier(at: Date(), observed: evidence.observed, minutesAsleep: evidence.minutesAsleep,
                                        need: evidence.sleepNeedMinutes, lowerRecoveryBound: evidence.lowerRecoveryBound)
            else { return }
            // A brief cue is advisory. Never erase the confirmed exact-time fallback on a forecast.
            guard let device = session.source.peripheralID,
                  let radio = self.wrist?.radio, radio.activeID == device, self.wrist?.verified == true else { return }
            self.candidate = current.date
            guard EarlyWakeReceipts(preferences, device: device).reserve(current.date, now: Date()) else { return }
            radio.buzz()
            self.evidence = "Early cue requested · exact alarm still set"
        }
    }
}
