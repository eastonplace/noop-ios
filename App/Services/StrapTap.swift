import Foundation
import NOOPBluetooth
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import UIKit

enum StrapTapAction: String, Codable, CaseIterable {
    case off, sync, breathe, moment, buzz

    func available(in features: FeatureChoices) -> Bool {
        (self != .breathe || features.breathe) && (self != .moment || features.journal)
    }
}

/// Firmware event 14 is already a double tap. Keep just the choice and its
/// replay fence, never a pending command or list of personal events.
@MainActor
struct StrapTapSetting {
    struct Choice: Codable, Equatable {
        let action: StrapTapAction
        let after: Date
    }

    private let defaults: UserDefaults
    private let key: String

    init(_ preferences: Preferences, device: UUID) {
        defaults = preferences.defaults
        key = preferences.scoped("noop3.doubleTap." + Data(device.uuidString.utf8).contentID)
    }

    var choice: Choice? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? PropertyListDecoder().decode(Choice.self, from: data)
    }

    func select(_ action: StrapTapAction, now: Date = .now) {
        guard action != .off else { defaults.removeObject(forKey: key); return }
        // Switching shortcuts must not reopen the previous gesture's cooldown.
        save(Choice(action: action, after: max(now, choice?.after ?? now)))
    }

    private func save(_ value: Choice) {
        defaults.set(try? PropertyListEncoder().encode(value), forKey: key)
    }

    // Reserve before the first suspension. A connection may replay the same
    // event after reconnect, including a tap that was blocked by an editor.
    func take(_ event: Date, now: Date) -> Choice? {
        guard let old = choice, old.action != .off, event > old.after,
              Self.fresh(event, now: now) else { return nil }
        let next = Choice(action: old.action, after: now.addingTimeInterval(3))
        save(next)
        return choice == next ? next : nil
    }

    static func fresh(_ event: Date, now: Date) -> Bool {
        (0...4).contains(now.timeIntervalSince(event))
    }

    static func available(event: Date, now: Date, activeSince: Date?, pulse: Date?, worn: Bool?,
                          alarms: [WakeSchedule], awaitingClear: Bool, confirmed: Date?,
                          lastRing: Date?, clock: DayClock) -> Bool {
        // Buffered events can arrive just after unlocking or putting a strap on.
        // Require evidence at the gesture, not merely at delivery.
        guard fresh(event, now: now), let activeSince, event > activeSince,
              worn == true, let pulse, pulse <= event, (0...10).contains(now.timeIntervalSince(pulse)),
              !awaitingClear else { return false }
        // Cover the whole interval through execution. The alarm tracker can
        // already have advanced to tomorrow when a delayed tap arrives.
        let blocked = event.addingTimeInterval(-300)...now.addingTimeInterval(300)
        if let lastRing, blocked.contains(lastRing) { return false }
        if let confirmed, blocked.contains(confirmed) { return false }
        let lower = blocked.lowerBound.addingTimeInterval(-1)
        for alarm in alarms where alarm.enabled && alarm.valid {
            let limit: TimeInterval = alarm.mode == .exactTime ? 300 : 1_800
            if let date = clock.next(alarm.minutes, weekdays: alarm.weekdays, after: lower),
               date.timeIntervalSince(now) <= limit { return false }
        }
        return true
    }
}

extension Hub {
    func handleStrapTap(from device: UUID, at event: Date) {
        guard !launch.quiet, UIApplication.shared.isProtectedDataAvailable,
              let session = source, session.source.peripheralID == device else { return }
        let setting = StrapTapSetting(preferences, device: device)
        let dayClock = clock
        guard let claim = setting.take(event, now: .now), claim.action.available(in: preferences.value.features),
              let radio = wrist.radio,
              acceptsTap(device, at: event) else { return }
        Task {
            do {
                // Read before final validation. A concurrent edit can only win
                // or reject the subsequent compare-and-swap, never be erased.
                let original = claim.action == .moment
                    ? try await ShortcutText.rawEntry(for: event, session: session, clock: dayClock) : nil
                guard try await !session.store.requiresReconnect() else { return }
                try await session.check()
                guard source?.token == session.token, source?.store === session.store,
                      dayClock.calendar.timeZone == clock.calendar.timeZone,
                      wrist.radio === radio, setting.choice == claim, claim.action.available(in: preferences.value.features),
                      acceptsTap(device, at: event) else { return }
                switch claim.action {
                case .off: return
                case .breathe: open(.breathe)
                case .sync: syncNow()
                case .buzz: radio.buzz()
                case .moment:
                    guard let original else { return }
                    let marked = ShortcutText.marking(original, at: event, clock: dayClock)
                    guard marked != original else { return }
                    try await session.update(marked, replacing: original)
                    guard source?.token == session.token, source?.store === session.store else { return }
                    if foreground { UINotificationFeedbackGenerator().notificationOccurred(.success) }
                    await reload()
                    if source?.token == session.token { await schedule() }
                }
            } catch {
                guard !Task.isCancelled, source?.token == session.token, source?.store === session.store,
                      wrist.radio === radio, setting.choice == claim,
                      acceptsTap(device, at: event) else { return }
                notice = "Couldn’t complete the double tap. Check your WHOOP and try again."
            }
        }
    }

    private func acceptsTap(_ device: UUID, at event: Date) -> Bool {
        let now = Date()
        guard ready, foreground, UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable, preferences.value.onboardingComplete,
              tab == .today, dashboard.current, !dashboard.loading, panel == nil, notice == nil,
              !changingSource, !needsConnection, training.isReady, !training.isActive, !training.isPresented,
              case .ready(let connected) = wrist.status, connected.id == device, wrist.verified,
              let radio = wrist.radio, radio.status == wrist.status, !radio.syncPending,
              let latest = wrist.heart.last, latest.at <= now,
              clock.calendar.isDate(now, inSameDayAs: event) else { return false }
        let pulse = wrist.heart.recent.last { $0.at <= event }
        return StrapTapSetting.available(event: event, now: now, activeSince: activeSince,
                                         pulse: pulse?.at, worn: wrist.heart.worn,
                                         alarms: preferences.value.alarms, awaitingClear: wake.awaitingClear,
                                         confirmed: wake.confirmed, lastRing: wake.lastRing, clock: clock)
    }
}
