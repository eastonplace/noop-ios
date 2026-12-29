import AppIntents
import Foundation
import NOOPBluetooth
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import UIKit

enum ShortcutProblem: Error, CustomLocalizedStringResourceConvertible {
    case locked, unavailable, changed, busy, strap, isolated, autoConnect, connecting, question, missing, noRoute, duplicateStarts, journal

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .locked: "Unlock this iPhone to use NOOP."
        case .unavailable: "Open NOOP to finish setup and select your WHOOP."
        case .changed: "Your selected history changed. Run the shortcut again."
        case .busy: "Finish the open activity or editor in NOOP first."
        case .isolated: "History sync is off in this separate library. NOOP can still record new live readings."
        case .strap: "Connect your selected WHOOP in NOOP and wait for sync to finish."
        case .autoConnect: "Reconnect your selected WHOOP in NOOP before using Sync."
        case .connecting: "WHOOP is still connecting. Try again once it’s ready."
        case .question: "Ask a question in 1 to 1,200 characters."
        case .missing: "That reading isn’t available for this day."
        case .noRoute: "No exportable GPS track was found in the selected history."
        case .duplicateStarts: "Too many workouts have the same start time. Choose the route in Train."
        case .journal: "Your journal changed. Review the entry in NOOP."
        }
    }
}

/// One capability per invocation, including across confirmation dialogs.
/// No persistent command queue or other-source fallback.
@MainActor
struct ShortcutSession {
    let source: SourceSession
    let clock: DayClock
    private let hub: Hub
    var units: DisplayUnits { hub.preferences.value.units }

    static func capture() async throws -> Self {
        guard UIApplication.shared.isProtectedDataAvailable else { throw ShortcutProblem.locked }
        let services = ApplicationServices.shared
        await services.prepare()
        let hub = services.hub
        guard let source = hub.source, !hub.launch.demo, hub.startupFailure == nil,
              hub.preferences.value.onboardingComplete else { throw ShortcutProblem.unavailable }
        if hub.training.restoring { await hub.training.restore() }
        let context = Self(source: source, clock: hub.clock, hub: hub)
        try await context.verify()
        return context
    }

    func verify() async throws {
        try Task.checkCancellation()
        guard try await !source.store.requiresReconnect() else { throw ShortcutProblem.changed }
        try await source.check()
        guard UIApplication.shared.isProtectedDataAvailable else { throw ShortcutProblem.locked }
        guard hub.ready, !hub.needsConnection, !hub.changingSource, hub.source?.token == source.token,
              hub.source?.store === source.store, hub.source?.source == source.source,
              hub.clock.calendar.timeZone == clock.calendar.timeZone else { throw ShortcutProblem.changed }
    }

    private func requireFreeScreen() throws {
        guard !hub.training.isPresented, !hub.training.hasPendingEditor, !hub.sleepEditorPresented,
              hub.panel == nil || hub.panel == .history else { throw ShortcutProblem.busy }
    }

    func open(_ choice: ShortcutDestination) throws {
        try requireFreeScreen()
        switch choice {
        case .workout, .lift:
            guard !hub.training.isActive, hub.training.isReady else { throw ShortcutProblem.busy }
            hub.openExternal(.train)
            guard hub.training.openSetup(lift: choice == .lift) else { throw ShortcutProblem.busy }
        case .journal:
            guard hub.preferences.value.features.journal else { throw ShortcutProblem.unavailable }
            hub.openExternal(.journal(clock.key(Date())))
        case .alarm: hub.openExternal(.alarms)
        case .device: hub.openExternal(.device)
        case .alerts: hub.openExternal(.alerts)
        case .coach:
            guard hub.preferences.value.showCoach else { throw ShortcutProblem.unavailable }
            hub.select(Date())
            hub.openExternal(.coach)
        case .session:
            guard hub.training.isActive else { throw ShortcutProblem.unavailable }
            hub.openExternal(.active)
        }
    }

    func draft(_ question: String) throws {
        try requireFreeScreen()
        guard hub.preferences.value.showCoach else { throw ShortcutProblem.unavailable }
        let clean = try ShortcutText.validated(question)
        CoachShortcutDraft.stage(clean, in: source)
        hub.select(Date())
        hub.openExternal(.coach)
    }

    func buzz() throws {
        guard !hub.needsConnection, !hub.training.isActive, hub.wrist.verified,
              case let .ready(device) = hub.wrist.status, device.id == source.source.peripheralID,
              let client = hub.wrist.radio else { throw ShortcutProblem.strap }
        client.buzz()
    }

    func requestSync(since request: Date) async throws -> ShortcutSync.Outcome {
        guard let device = source.source.peripheralID, let client = hub.wrist.radio else { throw ShortcutProblem.strap }
        return try await ShortcutSync.run(device: device, inspect: {
            guard hub.wrist.radio === client, hub.source?.token == source.token, hub.source?.store === source.store,
                  !hub.needsConnection, !hub.changingSource, hub.ready, hub.preferences.value.onboardingComplete
            else { throw ShortcutProblem.changed }
            guard !source.store.isIsolated, hub.historyEnabled, client.allowsHistory else { throw ShortcutProblem.isolated }
            guard hub.preferences.value.autoConnect else { throw ShortcutProblem.autoConnect }
            guard hub.training.isReady, !hub.training.isActive else { throw ShortcutProblem.busy }
            switch client.status {
            case .connecting(let id), .reconnecting(let id): return .waiting(id)
            case .verifying(let strap): return .waiting(strap.id)
            case .syncing(let strap): return .syncing(strap.id)
            case .ready(let strap):
                guard hub.wrist.verified, case .ready = hub.wrist.status else { return .waiting(strap.id) }
                if let completed = hub.wrist.syncAt, completed >= request { return .completed(strap.id) }
                return .ready(strap.id)
            default: throw ShortcutProblem.strap
            }
        }, verify: verify, start: hub.syncNow)
    }

    func moment(at date: Date) async throws {
        guard hub.preferences.value.features.journal else { throw ShortcutProblem.unavailable }
        try requireFreeScreen()
        let original = try await ShortcutText.rawEntry(for: date, session: source, clock: clock)
        let updated = ShortcutText.marking(original, at: date, clock: clock)
        try await verify()
        try requireFreeScreen()
        guard hub.preferences.value.features.journal else { throw ShortcutProblem.unavailable }
        guard original != updated else { return }
        do { try await source.update(updated, replacing: original) }
        catch StorageError.concurrentChange { throw ShortcutProblem.journal }
        guard source.token == hub.source?.token else { return }
        await hub.reload()
        if source.token == hub.source?.token { await hub.schedule() }
    }

    func latestRoute() async throws -> TrainingRecord {
        try await verify()
        let record = try await ShortcutRoute.latest(in: source) { id in
            try await verify()
            return try? await hub.training.record(id)
        }
        try await verify()
        return record
    }
}

enum ShortcutText {
    static func validated(_ question: String) throws -> String {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1200).contains(trimmed.count), trimmed.utf8.count <= 5000,
              !trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" })
        else { throw ShortcutProblem.question }
        return trimmed
    }

    /// Journal indexes a behavior by the next local wake day. Its presentation
    /// merges legacy intake values, so compare and swap only the raw stored row.
    static func rawEntry(for date: Date, session: SourceSession, clock: DayClock) async throws -> JournalEntry {
        try await session.journal(on: clock.key(clock.shifted(date, by: 1)))
    }

    static func marking(_ entry: JournalEntry, at date: Date, clock: DayClock) -> JournalEntry {
        var entry = entry
        let parts = clock.calendar.dateComponents([.hour, .minute, .second], from: date)
        let stamp = String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
        let offset = clock.calendar.timeZone.secondsFromGMT(for: date)
        let label = String(format: "Moment · %@ UTC%@%02d:%02d", stamp, offset < 0 ? "-" : "+",
                           abs(offset) / 3600, (abs(offset) / 60) % 60)
        let original = entry.note ?? ""
        if original.split(separator: "\n").contains(Substring(label)) { return entry }
        entry.note = original.isEmpty ? label : original + (original.hasSuffix("\n") ? "" : "\n") + label
        return entry
    }
}
