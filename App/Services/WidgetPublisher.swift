import Foundation
import NOOPCoach
import NOOPLogic
import NOOPPipeline
import Observation
import WidgetKit

/// WidgetKit shows time-stamped history. It never subscribes to the strap.
@MainActor @Observable
final class WidgetPublisher {
    private enum Binding: Equatable {
        case first, retry, ready(WidgetCache.Scope?)
    }

    private(set) var issue: String?
    @ObservationIgnored private var binding = Binding.first
    @ObservationIgnored private var last: Glance?
    @ObservationIgnored private var pending: (value: Glance, task: Task<Void, Never>)?
    private static let retryKey = "noop3.widgets.retryRemoval"
    private let retryStore: UserDefaults?
    private let destination: () -> URL?
    private let reload: (Set<GlanceKind>) -> Void

    private var scope: WidgetCache.Scope? {
        guard case .ready(let grant) = binding else { return nil }
        return grant
    }

    convenience init() {
        self.init(destination: { Glance.destination }, retryStore: .standard)
    }

    init(destination: @escaping () -> URL?, retryStore: UserDefaults? = nil,
         reload: @escaping (Set<GlanceKind>) -> Void = { kinds in
             if kinds.count == GlanceKind.allCases.count { WidgetCenter.shared.reloadAllTimelines() }
             else { for kind in kinds { WidgetCenter.shared.reloadTimelines(ofKind: kind.rawValue) } }
         }) {
        self.destination = destination
        self.reload = reload
        self.retryStore = retryStore
        if retryStore?.bool(forKey: Self.retryKey) == true { binding = .retry }
    }

    private func cancelWrite() {
        pending?.task.cancel()
        pending = nil
    }

    private func failed(_ message: String = "Widget sharing is unavailable on this iPhone.") {
        let firstFailure = binding != .retry
        binding = .retry
        issue = message
        if firstFailure {
            // The app group itself may be inaccessible. Remember only that a
            // cleanup is outstanding, never the source, consent or readings.
            retryStore?.set(true, forKey: Self.retryKey)
            reload(Set(GlanceKind.allCases))
        }
    }

    /// A failed revocation must survive a second disable or a regrant of the
    /// same scope. Clear any older payload before restoring authorization.
    func configure(_ grant: WidgetCache.Scope?, force: Bool = false) {
        guard force || binding != .ready(grant) || issue != nil else { return }
        cancelWrite()
        let reset = force || binding == .retry || scope != nil
        last = nil
        guard let url = destination() else {
            if grant != nil || reset { failed() }
            return
        }
        do {
            let removed = try WidgetCache(url: url).prepare(grant, reset: reset)
            if binding == .retry { retryStore?.removeObject(forKey: Self.retryKey) }
            binding = .ready(grant)
            issue = nil
            if removed || reset { reload(Set(GlanceKind.allCases)) }
        } catch {
            failed("Unlock your iPhone and reopen NOOP to update widget sharing.")
        }
    }

    func revoke() { configure(nil, force: true) }

    func publish(data: DailyOverview, session: SourceSession, settings: Personalization,
                 wrist: Wrist, clock: DayClock, display: ClockDisplay = .system, now: Date = Date()) {
        guard settings.live.widgets else { configure(nil); return }
        guard let scope, scope.generation == session.token.generation, data.page.key == clock.key(now) else { return }
        let summary = data.page.summary
        let visible = scope.vitals && settings.live.sharesWidgetVitals
        let trace = visible ? Self.trace(data.pulse.series, wrist: wrist.heart.last, now: now) : []
        let direct = visible && trace.last == wrist.heart.last ? trace.last : nil
        let level = wrist.bandLevel(at: now)
        let sessions = data.page.sessions.filter { $0.end <= now && $0.end > $0.start }
            .sorted { $0.end > $1.end }.prefix(2)
        let current = Glance(day: data.page.key, updated: now, recovery: summary?.recovery,
                             strain: summary?.read(.strain), sleep: summary?.sleepScore,
                             target: summary?.metrics["target"], stress: summary?.read(.stress),
                             bpm: visible ? direct.map { Int($0.value) } : nil,
                             measured: direct?.at,
                             battery: level, highScale: settings.units.strain100,
                             hrv: visible ? summary?.read(.hrv) : nil, resting: visible ? summary?.read(.restingHR) : nil,
                             trace: visible ? trace : nil,
                             history: visible ? data.series[.stress]?.points.suffix(14).map { $0 } : nil,
                             sync: wrist.syncAt, clockDisplay: display == .system ? nil : display,
                             batteryAt: level == nil ? nil : wrist.batteryAt,
                             sleepMinutes: visible ? summary?.read(.sleepMinutes) : nil,
                             sessions: visible ? sessions.map { record in
                                 let elapsed = record.end.timeIntervalSince(record.start)
                                 let seconds = record.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? elapsed
                                 return Glance.Session(id: record.id, title: String(record.sport.prefix(48)),
                                                       strength: record.origin == "lifting",
                                                       minutes: max(1, Int((min(seconds, 604800) / 60).rounded())))
                             } : nil)
        // A → B → A while B awaits the store must leave A on screen.
        if let last, current.canCoalesce(with: last, clock: clock) { cancelWrite(); return }
        if let pending, current.canCoalesce(with: pending.value, clock: clock) { return }
        cancelWrite()
        guard let url = destination() else { failed(); return }
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            var snapshot = current
            if scope.coach && settings.live.details && settings.showCoach {
                if let brief = try? await CoachBrief.current(in: session, now: now, clock: clock, units: settings.units),
                   brief.day == current.day, !Task.isCancelled {
                    snapshot.coach = WidgetAdvice(title: brief.title, text: brief.text, evidence: brief.evidence,
                                                  generatedAt: brief.generatedAt, expiresAt: brief.expiresAt)
                }
            }
            do {
                try await session.check()
                guard let self, !Task.isCancelled, self.scope == scope else { return }
                let kinds = snapshot.changedKinds(since: self.last)
                try WidgetCache(url: url).save(snapshot, for: scope)
                self.last = snapshot
                self.pending = nil
                self.issue = nil
                if !kinds.isEmpty { self.reload(kinds) }
            } catch {
                guard let self, !Task.isCancelled, self.scope == scope else { return }
                self.revoke()
                if self.issue == nil { self.issue = "Couldn’t refresh widgets. Reopen NOOP to try again." }
            }
        }
        pending = (current, task)
    }

    func drain() async {
        while let pending { await pending.task.value }
    }

    /// Keep the chart endpoint, low/high labels and headline on one timeline.
    /// A fresh direct reading wins a tie with its minute bucket.
    static func trace(_ series: SignalSeries, wrist: SignalPoint?, now: Date) -> [SignalPoint] {
        var points = series.points.suffix(60).filter {
            (-2...3_600).contains(now.timeIntervalSince($0.at)) && (30...240).contains($0.value)
        }
        if let wrist, (-2...900).contains(now.timeIntervalSince(wrist.at)), (30...240).contains(wrist.value),
           wrist.at >= (points.last?.at ?? .distantPast) {
            if points.last?.at == wrist.at { points.removeLast() }
            points.append(wrist)
        }
        return points
    }
}

extension Glance {
    /// A new publication time alone doesn't change measurements or advice.
    func changedKinds(since old: Self?) -> Set<GlanceKind> {
        guard let old, old.day == day else { return Set(GlanceKind.allCases) }
        var changes = Set<GlanceKind>()
        if clockDisplay != old.clockDisplay { changes.formUnion([.today, .pulse, .stress, .coach]) }
        let scale = highScale != old.highScale
        if strain != old.strain || scale { changes.insert(.strain) }
        if stress != old.stress || history != old.history { changes.insert(.stress) }
        let point = pulse(at: updated)
        if point != old.pulse(at: old.updated) || (point != nil && trace != old.trace) ||
            (trace == nil) != (old.trace == nil) { changes.insert(.pulse) }
        if !changes.isEmpty || recovery != old.recovery || sleep != old.sleep || target != old.target ||
            sessions != old.sessions || sleepMinutes != old.sleepMinutes ||
            hrv != old.hrv || resting != old.resting || battery != old.battery ||
            batteryAt != old.batteryAt || sync != old.sync { changes.insert(.today) }
        // A precomputed entry can switch to the fallback when morning advice expires.
        let fallbackChanged = (scale || strain != old.strain || target != old.target ||
            recovery != old.recovery || sleep != old.sleep) && brief != old.brief
        if coach?.title != old.coach?.title || coach?.text != old.coach?.text ||
            coach?.evidence != old.coach?.evidence || coach?.expiresAt != old.coach?.expiresAt ||
            fallbackChanged { changes.insert(.coach) }
        return changes
    }

    /// Adjacent pulse readings alone must never spend the refresh budget.
    fileprivate func canCoalesce(with old: Self, clock: DayClock) -> Bool {
        (0..<300).contains(updated.timeIntervalSince(old.updated)) && day == old.day
            && sessions == old.sessions && sleepMinutes == old.sleepMinutes
            && recovery == old.recovery && sleep == old.sleep && strain == old.strain
            && target == old.target && stress == old.stress && highScale == old.highScale
            && clockDisplay == old.clockDisplay && battery == old.battery && sync == old.sync && history == old.history
            && (trace == nil) == (old.trace == nil) && hrv == old.hrv && resting == old.resting
            && bandLevel(at: updated) == old.bandLevel(at: updated)
            && (pulse(at: updated) == nil) == (old.pulse(at: updated) == nil)
            && (clock.minute(updated) >= 1_020) == (clock.minute(old.updated) >= 1_020)
            && (old.coach == nil || old.advice(at: updated) != nil)
    }
}
