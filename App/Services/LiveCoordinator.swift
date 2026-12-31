import ActivityKit
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import Observation
import UIKit

@MainActor @Observable
final class LiveCoordinator {
    typealias Tile = Activity<SessionAttributes>
    private(set) var issue: String?
    private(set) var showing: SessionKind?
    private(set) var lastUpdate: Date?
    private(set) var systemEnabled = false
    @ObservationIgnored private weak var preferences: Preferences?
    @ObservationIgnored var automaticHeartRate: @MainActor () -> Bool = { true }

    /// Preserve the saved opt-in for Always Live. Use this same policy when
    /// selecting, enqueueing and publishing so a late pulse cannot restart it.
    var activityPolicy: LiveChoices? {
        guard var choices = preferences?.value.live else { return nil }
        if automaticHeartRate() { choices.heart = false }
        return choices
    }

    @ObservationIgnored private var sourceKey = ""
    @ObservationIgnored private var testing = false
    @ObservationIgnored private var current: Tile?
    @ObservationIgnored private var heartID = UUID()
    @ObservationIgnored private var heartStart = Date()
    @ObservationIgnored private var lastState: LiveStatus?
    @ObservationIgnored private var listener: Task<Void, Never>?
    @ObservationIgnored private var publisher: Task<Void, Never>?
    @ObservationIgnored private var pulseExpiry: Task<Void, Never>?
    private var publishing: Bool { publisher != nil }
    @ObservationIgnored private var retrySession: UUID?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var dismissed: UUID?
    @ObservationIgnored private var dismissedSync: UUID?
    @ObservationIgnored private var retryAfter = Date.distantPast
    @ObservationIgnored private var queued: Pending?
    let widgetPublisher = WidgetPublisher()
    @ObservationIgnored private var lastCommand: (id: UUID, token: String, instant: ContinuousClock.Instant)?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var reconciled = false
    private var heartResumeAt = Date.distantPast
    @ObservationIgnored private var permissionUpdates: Task<Void, Never>?
    private var dismissedSessionKind: SessionKind?
    var dismissedKind: SessionKind? {
        dismissedSessionKind ?? (heartResumeAt > Date() ? .heart : nil)
    }

    private func canRetry(_ id: UUID, at now: Date) -> Bool {
        retrySession != id || now >= retryAfter
    }

    /// Join any outstanding ActivityKit update before returning from an
    /// intent or ending the background lease. A pulse never waits on this.
    func drain() async { await publisher?.value }

    /// Keep ActivityKit and the main-actor publisher cold when a pulse has no visible destination.
    var needsPulse: Bool {
        guard !testing else { return false }
        // Progress callbacks already rate limit a sync. A pulse must not
        // republish unthrottled block counts from the latest transfer.
        // Train owns its own pulse updates. A paused training tile is frozen.
        if let kind = queued?.attributes?.kind ?? current?.attributes.kind {
            return kind == .heart && activityPolicy?.heart == true
        }
        if publishing || !reconciled { return true }
        guard let policy = activityPolicy, policy.heart, policy.details, systemEnabled,
              active, Date() >= heartResumeAt, canRetry(heartID, at: Date()) else { return false }
        return true
    }

    struct Pending {
        let attributes: SessionAttributes?
        let state: LiveStatus?
        let foreground: Bool
        let policy: LiveChoices
        var expiryTarget: String?
    }

    func bind(_ session: SourceSession, preferences: Preferences, testing: Bool) {
        generation &+= 1
        cancelPulseExpiry()
        listener?.cancel()
        listener = nil
        permissionUpdates?.cancel()
        permissionUpdates = nil
        queued = nil
        reconciled = false
        dismissedSessionKind = nil
        heartResumeAt = .distantPast
        retrySession = nil
        lastCommand = nil
        issue = nil
        lastUpdate = nil
        lastState = nil
        current = nil
        showing = nil
        dismissed = nil
        dismissedSync = nil
        retryAfter = .distantPast
        self.preferences = preferences
        self.testing = testing
        sourceKey = Data(preferences.scoped(session.id).utf8).contentID
        heartID = UUID()
        heartStart = Date()
        restoreDismissals(preferences.defaults)
        guard !testing else { return }
        let authorization = ActivityAuthorizationInfo()
        systemEnabled = authorization.areActivitiesEnabled
        permissionUpdates = Task { [weak self] in
            for await allowed in authorization.activityEnablementUpdates {
                guard !Task.isCancelled, let self else { return }
                if !allowed { self.cancelPulseExpiry() }
                self.systemEnabled = allowed
                self.reconciled = false
            }
        }
        configureWidgets(session)
        if let tile = Tile.activities.first(where: { $0.attributes.kind == .heart && $0.attributes.sourceKey == sourceKey }) {
            heartID = tile.attributes.sessionID
            heartStart = tile.attributes.started
            current = tile
        }
    }

    private func restoreDismissals(_ defaults: UserDefaults) {
        if defaults.string(forKey: dismissalKey + ".heart") == DayClock().key(Date()) {
            heartResumeAt = nextDay()
        }
        if let token = defaults.string(forKey: dismissalKey),
           let value = UUID(uuidString: token),
           let key = defaults.string(forKey: dismissalKey + ".kind"),
           let kind = SessionKind(rawValue: key), kind == .workout || kind == .lift {
            dismissed = value
            dismissedSessionKind = kind
        }
    }

    private var dismissalKey: String { "noop3.dismissed.\(sourceKey)" }

    private func nextDay() -> Date {
        let clock = DayClock()
        return clock.shifted(clock.start(of: Date()), by: 1)
    }

    func rememberDismissal(_ kind: SessionKind, id: UUID) {
        // Sync only lasts for the current transfer. It has no resume switch.
        if kind == .sync { dismissedSync = id; return }
        if kind == .heart {
            heartResumeAt = nextDay()
            preferences?.defaults.set(DayClock().key(Date()), forKey: dismissalKey + ".heart")
            return
        }
        dismissedSessionKind = kind
        dismissed = id
        preferences?.defaults.set(kind.rawValue, forKey: dismissalKey + ".kind")
        preferences?.defaults.set(id.uuidString, forKey: dismissalKey)
    }

    func reconcileDismissals(training: UUID?) {
        guard let dismissed, dismissed != training else { return }
        restart(heart: false, session: true)
    }

    func restart(enabling new: LiveChoices, from old: LiveChoices) {
        restart(heart: new.heart && !old.heart,
                session: (dismissedSessionKind == .lift && new.lift && !old.lift) ||
                         (dismissedSessionKind == .workout && new.workout && !old.workout))
    }

    func restart() {
        restart(heart: dismissedKind == .heart, session: dismissedSessionKind != nil)
    }

    private func restart(heart: Bool, session: Bool) {
        reconciled = false
        if heart {
            heartResumeAt = .distantPast
            preferences?.defaults.removeObject(forKey: dismissalKey + ".heart")
        }
        if session {
            dismissedSessionKind = nil
            dismissed = nil
            preferences?.defaults.removeObject(forKey: dismissalKey)
            preferences?.defaults.removeObject(forKey: dismissalKey + ".kind")
        }
        retrySession = nil
        issue = nil
    }

    func update(training: TrainingLive?, heart sample: SignalPoint?, foreground: Bool, sync: ManualSync? = nil,
                trace: [SignalPoint] = []) {
        reconcileDismissals(training: training?.id)
        guard !testing, let settings = preferences?.value, let policy = activityPolicy else { return }
        if active != foreground {
            active = foreground
            systemEnabled = ActivityAuthorizationInfo().areActivitiesEnabled
        }
        let now = Date()
        let heart = LiveStatus.freshPulse(sample, at: now)
        let transfer = policy.sync && training == nil ? sync : nil
        if reconciled, !publishing, current == nil {
            guard systemEnabled, foreground else { return }
            let enabled = training.map { $0.isLift ? policy.lift : policy.workout } ?? false
            if !enabled && transfer == nil && !(policy.heart && policy.details && heart != nil && now >= heartResumeAt) { return }
        }
        if heartResumeAt != .distantPast, now >= heartResumeAt {
            heartResumeAt = .distantPast
            heartID = UUID()
            heartStart = now
        }
        let show = policy.details
        let candidate: Pending
        if let run = training, (run.isLift ? policy.lift : policy.workout) {
            let attrs = SessionAttributes(sessionID: run.id, kind: run.isLift ? .lift : .workout,
                                          started: run.startedAt, sourceKey: sourceKey)
            // Rest and pause replace BPM on every presentation. Avoid invisible
            // updates and let iOS use the end of rest as its one stale deadline.
            let showsBPM = show && !run.paused && run.restUntil == nil && heart != nil
            let state = LiveStatus(title: show ? run.title : (run.isLift ? "Lift" : "Workout"),
                    detail: show ? run.detail : "", paused: run.paused, elapsed: run.elapsed, asOf: run.asOf,
                    restUntil: run.restUntil, bpm: showsBPM ? run.bpm : nil,
                    measuredAt: showsBPM ? run.heartRateAt : nil,
                    metric: settings.units.metric, distance: show ? run.meters : nil, controlToken: run.controlToken,
                    clockDisplay: preferences?.clockDisplay)
            candidate = Pending(attributes: attrs, state: state, foreground: foreground, policy: policy)
        } else if let transfer, let state = transfer.status(at: now),
                  current?.attributes.kind == .sync || !policy.heart || !show || heart == nil || now < heartResumeAt {
            let attrs = SessionAttributes(sessionID: transfer.id, kind: .sync, started: transfer.started, sourceKey: sourceKey)
            candidate = Pending(attributes: attrs, state: state, foreground: foreground, policy: policy)
        } else if policy.heart && show && now >= heartResumeAt && (heart != nil || current?.attributes.kind == .heart) {
            let attrs = SessionAttributes(sessionID: heartID, kind: .heart, started: heartStart, sourceKey: sourceKey)
            let detail = transfer?.status(at: now) == nil ? "" : "Syncing WHOOP"
            let state = LiveStatus(title: "Heart rate", detail: detail, asOf: now,
                                   bpm: heart.map { Int($0.value) }, measuredAt: heart?.at, trace: trace, clockDisplay: preferences?.clockDisplay)
            candidate = Pending(attributes: attrs, state: state, foreground: foreground, policy: policy)
        } else {
            candidate = Pending(attributes: nil, state: nil, foreground: foreground, policy: policy)
        }
        if current == nil, !publishing, reconciled {
            guard let attrs = candidate.attributes, let state = candidate.state, attrs.sessionID != dismissed, attrs.sessionID != dismissedSync, canRetry(attrs.sessionID, at: now),
                  attrs.kind != .heart || state.bpm != nil else { return }
        }
        if let current, let lastState, let state = candidate.state, let attrs = candidate.attributes,
           current.attributes.sessionID == attrs.sessionID, current.activityState == .active,
           !state.shouldReplace(lastState, kind: attrs.kind), !publishing, systemEnabled { return }
        enqueue(candidate)
    }

    private func enqueue(_ candidate: Pending) {
        queued = candidate
        guard !publishing else { return }
        publisher = Task {
            defer { publisher = nil }
            while let next = queued {
                queued = nil
                await publish(next, revision: generation)
            }
        }
    }

    private func cancelPulseExpiry() {
        pulseExpiry?.cancel()
        pulseExpiry = nil
    }

    /// One wake per *published* reading at most. If iOS suspends the process,
    /// staleDate remains the system fallback. No polling or background lease.
    private func armPulseExpiry(_ state: LiveStatus, revision: Int) {
        cancelPulseExpiry()
        guard systemEnabled, let kind = current?.attributes.kind,
              let deadline = state.pulseDeadline(for: kind), let tileID = current?.id else { return }
        pulseExpiry = Task { [weak self] in
            let delay = max(0, deadline.timeIntervalSinceNow)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            // A newer pulse or action may already be on its way to ActivityKit.
            while let sender = self?.publisher {
                await sender.value
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled, revision == self.generation, self.systemEnabled,
                  let tile = self.current, tile.id == tileID, tile.attributes.sourceKey == self.sourceKey,
                  let previous = self.lastState, previous.pulseDeadline(for: kind) == deadline,
                  let policy = self.activityPolicy, policy.details else { return }
            switch tile.attributes.kind {
            case .heart: guard policy.heart else { return }
            case .workout: guard policy.workout else { return }
            case .lift: guard policy.lift else { return }
            case .sync: return
            }
            let clean = previous.checkingPulse(at: Date(), for: kind)
            guard clean.bpm == nil else { return }
            self.enqueue(Pending(attributes: tile.attributes, state: clean, foreground: false,
                                 policy: policy, expiryTarget: tileID))
        }
    }

    // An Activity is a non-Sendable handle. Pass only values across executors and resolve the
    // current system handle in the executor which performs the asynchronous operation.
    nonisolated private static func stopTile(_ id: String) async {
        guard let tile = Tile.activities.first(where: { $0.id == id }) else { return }
        await tile.end(nil, dismissalPolicy: .immediate)
    }

    nonisolated private static func refreshTile(_ id: String, _ content: ActivityContent<LiveStatus>) async {
        guard let tile = Tile.activities.first(where: { $0.id == id }) else { return }
        await tile.update(content)
    }

    private func publish(_ pending: Pending, revision: Int) async {
        guard !testing, pending.policy == activityPolicy else { return }
        let match = pending.attributes?.sessionID
        let all = Tile.activities
        let existing = all.first { $0.attributes.sourceKey == sourceKey && $0.attributes.sessionID == match &&
            ($0.activityState == .active || $0.activityState == .stale) }
        if let target = pending.expiryTarget, existing?.id != target { return }
        if current?.id != existing?.id || !systemEnabled {
            cancelPulseExpiry()
            listener?.cancel()
            listener = nil
            lastState = nil
        }
        for tile in all where tile.id != existing?.id || !systemEnabled {
            await Self.stopTile(tile.id)
            // MainActor can receive a new command or privacy change while suspended.
            guard revision == generation, queued == nil, pending.policy == activityPolicy else { return }
        }
        guard revision == generation else { return }
        reconciled = true
        current = existing
        showing = existing?.attributes.kind
        guard systemEnabled, let attributes = pending.attributes, let candidate = pending.state else {
            cancelPulseExpiry()
            current = nil
            showing = nil
            lastState = nil
            return
        }
        let state = candidate.checkingPulse(at: Date(), for: attributes.kind)
        let content = ActivityContent(state: state, staleDate: state.expires(for: attributes.kind))
        if let existing {
            if let lastState, !state.shouldReplace(lastState, kind: attributes.kind), existing.activityState == .active { return }
            await Self.refreshTile(existing.id, content)
            guard revision == generation else { return }
        } else {
            guard pending.foreground, active, UIApplication.shared.applicationState == .active,
                  dismissed != match, dismissedSync != match, canRetry(attributes.sessionID, at: Date()),
                  attributes.kind != .heart || Date() >= heartResumeAt,
                  attributes.kind != .heart || state.bpm != nil else { return }
            do { current = try Tile.request(attributes: attributes, content: content, pushType: nil) }
            catch {
                issue = "iOS couldn’t start the Live Activity. Check Live Activities in iPhone Settings."
                retrySession = attributes.sessionID
                retryAfter = Date().addingTimeInterval(120)
                return
            }
        }
        retrySession = nil
        issue = nil
        lastUpdate = Date()
        lastState = state
        armPulseExpiry(state, revision: revision)
        showing = attributes.kind
        if listener == nil, let tile = current {
            listener = Task { [weak self] in
                for await status in tile.activityStateUpdates {
                    guard !Task.isCancelled, let self, self.current?.id == tile.id else { return }
                    if status == .ended || status == .dismissed {
                        if status == .dismissed { self.rememberDismissal(tile.attributes.kind, id: tile.attributes.sessionID) }
                        self.cancelPulseExpiry()
                        self.showing = nil
                        self.current = nil
                        self.lastState = nil
                        self.listener = nil
                        break
                    }
                }
            }
        }
    }

    func accept(id: UUID, action: TrainingCommand, expected: String, active: TrainingLive?) -> Bool {
        guard !testing, systemEnabled, let policy = preferences?.value.live,
              let active, (active.isLift ? policy.lift : policy.workout),
              id == active.id, id != dismissed,
              expected == active.controlToken,
              let tile = Tile.activities.first(where: { $0.attributes.sessionID == id && $0.attributes.sourceKey == sourceKey }),
              tile.attributes.kind == (active.isLift ? .lift : .workout),
              tile.activityState == .active || tile.activityState == .stale else { return false }
        switch action {
        case .pause: guard !active.paused else { return false }
        case .resume: guard active.paused else { return false }
        case .addRest, .skipRest:
            guard active.isLift, !active.paused, let end = active.restUntil, end > Date() else { return false }
        }
        return registerCommand(id: id, token: expected)
    }

    /// A successful action rotates the control token. Only repeat taps on
    /// that exact version need a cooldown. Binding a source clears the stamp.
    func registerCommand(id: UUID, token: String, at instant: ContinuousClock.Instant = .now) -> Bool {
        if let lastCommand, lastCommand.id == id, lastCommand.token == token,
           lastCommand.instant.duration(to: instant) <= .milliseconds(500) { return false }
        lastCommand = (id, token, instant)
        return true
    }

    func end() async {
        generation &+= 1
        cancelPulseExpiry()
        queued = nil
        listener?.cancel()
        listener = nil
        permissionUpdates?.cancel()
        permissionUpdates = nil
        reconciled = false
        if !testing { widgetPublisher.configure(nil) }
        await drain()
        if !testing {
            for tile in Tile.activities { await Self.stopTile(tile.id) }
        }
        lastState = nil
        current = nil
        showing = nil
    }

    private func configureWidgets(_ session: SourceSession) {
        guard !testing, let settings = preferences?.value else { return }
        let grant = settings.live.widgets ? WidgetCache.Scope(
            owner: sourceKey, generation: session.token.generation, vitals: settings.live.sharesWidgetVitals,
            coach: settings.showCoach && settings.live.details
        ) : nil
        widgetPublisher.configure(grant)
    }

    func invalidateCoach() {
        if !testing { widgetPublisher.revoke() }
    }

    func widgets(data: DailyOverview?, wrist: Wrist, session: SourceSession, clock: DayClock) {
        configureWidgets(session)
        guard !testing, let settings = preferences?.value, let data, settings.live.widgets else { return }
        widgetPublisher.publish(data: data, session: session, settings: settings, wrist: wrist,
                                clock: clock, display: preferences?.clockDisplay ?? .system)
    }
}
