import AppIntents
import Foundation
import NOOPTraining
import UniformTypeIdentifiers

private extension AppIntent {
    /// Confirm immediately before performing a write or returning a precise route.
    /// iOS 17 presents the action title. Newer versions support a custom prompt.
    func confirm(_ text: IntentDialog) async throws {
        if #available(iOS 18, *) { try await requestConfirmation(dialog: text) }
        else { try await requestConfirmation() }
        try Task.checkCancellation()
    }
}

struct MarkMomentIntent: AppIntent {
    static let title: LocalizedStringResource = "Mark a Journal Moment"
    static let description = IntentDescription("Append a moment to today’s journal for the selected strap. Keep all existing notes and answers.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let instant = Date()
        let context = try await ShortcutSession.capture()
        try await confirm("Add the time you invoked this shortcut to your selected strap’s journal?")
        try await context.verify()
        try await context.moment(at: instant)
        return .result(dialog: "Moment saved to your journal.")
    }
}

struct BuzzStrapIntent: AppIntent {
    static let title: LocalizedStringResource = "Buzz WHOOP"
    static let description = IntentDescription("Request a single haptic on your verified WHOOP while NOOP is open.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = try await ShortcutSession.capture()
        try await confirm("Send a vibration request to your connected WHOOP?")
        try await context.verify()
        try context.buzz()
        return .result(dialog: "Vibration requested. Check your strap.")
    }
}

struct SyncStrapIntent: AppIntent {
    static let title: LocalizedStringResource = "Sync WHOOP History"
    static let description = IntentDescription("Request history from your selected WHOOP. Wait briefly if it’s reconnecting.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @MainActor func perform() async throws -> some IntentResult & ProvidesDialog {
        let requested = Date()
        let context = try await ShortcutSession.capture()
        try await confirm("Request a history sync from your selected WHOOP into this local history?")
        try await context.verify()
        switch try await context.requestSync(since: requested) {
        case .started: return .result(dialog: "Syncing WHOOP. Check progress in NOOP.")
        case .alreadyRunning: return .result(dialog: "Your WHOOP is already syncing.")
        case .completed: return .result(dialog: "Your WHOOP just finished syncing.")
        }
    }
}

enum RouteExportFormatChoice: String, AppEnum {
    case gpx, fit
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Route format")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [.gpx: "GPX", .fit: "FIT"]
}

struct ExportWorkoutRouteIntent: AppIntent {
    static let title: LocalizedStringResource = "Export GPS Route and Heart Rate"
    static let description = IntentDescription("Return a file containing the latest saved route, including precise location, times and available heart rate. Shortcuts may share this file with later actions.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Format", default: .gpx) var format: RouteExportFormatChoice
    static var parameterSummary: some ParameterSummary { Summary("Export the latest recorded route as \(\.$format)") }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let context = try await ShortcutSession.capture()
        let record = try await context.latestRoute()
        let key = context.clock.key(record.start)
        try await confirm("Return the route for \(key) to Shortcuts? It can include exact locations, times, altitude and heart rate.")
        try await context.verify()
        let again = try await context.latestRoute()
        guard again == record else { throw ShortcutProblem.changed }
        let bytes = try await Self.encode(record, format: format)
        try await context.verify()
        let file = IntentFile(data: bytes, filename: "NOOP-\(key).\(format.rawValue)", type: .data)
        return .result(value: file, dialog: "Route returned to Shortcuts.")
    }

    private static func encode(_ record: TrainingRecord, format: RouteExportFormatChoice) async throws -> Data {
        try Task.checkCancellation()
        return try TrainingRouteExport.data(for: record, format: format == .fit ? .fit : .gpx)
    }
}
