import AppIntents
import Foundation
import UniformTypeIdentifiers

extension ShortcutColumns: AppEnum {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "WHOOP readings")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .heartRate: "Heart rate", .variability: "HRV (RMSSD)", .steps: "Steps",
        .all: "Heart rate, HRV and steps"
    ]
}

extension ShortcutExportError: CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .invalidRange: "Choose completed 15-minute windows within the past seven days."
        case .noSamples: "No eligible WHOOP readings in this interval. Try again after syncing."
        case .ambiguousTime: "The file can’t distinguish repeated local times. Choose a range outside the repeated hour."
        case .tooDense: "This interval has too many overlapping readings. Shorten the time range."
        case .unavailable: "Open NOOP and reconnect the selected WHOOP before exporting."
        }
    }
}

/// The action appears in Shortcuts under NOOP without registering a voice
/// phrase or scheduling any automation. It only hands off an in-memory file.
struct ExportWHOOPFileIntent: AppIntent {
    static let title: LocalizedStringResource = "Export WHOOP Readings as Text"
    static let description = IntentDescription("Return noop_sync.txt with completed 15-minute windows of heart rate, HRV (RMSSD) or steps. Defaults to the last complete window. Choose start and end dates within the last seven days to retry a range. Repeating a range can duplicate data in later actions.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Readings", default: .heartRate) var columns: ShortcutColumns
    @Parameter(title: "Start") var start: Date?
    @Parameter(title: "End") var end: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Export \(\.$columns) as a text file") {
            \.$start
            \.$end
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> & ProvidesDialog {
        let context = try await ShortcutSession.capture()
        let request = try ShortcutSyncFile(start: start, end: end, now: Date(), clock: context.clock, fields: columns)
        let data = try await request.export(from: context.source, confirm: {
            if #available(iOS 18, *) {
                try await requestConfirmation(dialog: "Share \(request.fields.label) from the selected WHOOP for \(request.span) once? Later Shortcut actions can save or share this file.")
            } else {
                try await requestConfirmation()
            }
        }, verify: { try await context.verify() })
        try await context.verify()
        let file = IntentFile(data: data, filename: ShortcutSyncFile.filename, type: .plainText)
        return .result(value: file, dialog: "Returned noop_sync.txt to Shortcuts. Repeating this range can duplicate entries.")
    }
}
