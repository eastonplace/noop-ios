import AppIntents
import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

enum ShortcutMetric: String, AppEnum, CaseIterable {
    case summary, recovery, sleep, sleepTime, strain, hrv, restingHR, steps, calories
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Daily reading")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .summary: "Daily summary", .recovery: "Recovery", .sleep: "Sleep performance",
        .sleepTime: "Time asleep", .strain: "Strain", .hrv: "HRV",
        .restingHR: "Resting heart rate", .steps: "Steps", .calories: "Calories burned"
    ]

    var measures: [Measure] {
        switch self {
        case .summary: [.recovery, .strain, .sleep, .sleepMinutes]
        case .recovery: [.recovery]
        case .sleep: [.sleep]
        case .sleepTime: [.sleepMinutes]
        case .strain: [.strain]
        case .hrv: [.hrv]
        case .restingHR: [.restingHR]
        case .steps: [.steps]
        case .calories: [.energy]
        }
    }

    func text(_ row: DaySummary?, key: String, units: DisplayUnits = .init()) throws -> String {
        guard let row, row.day == key else { throw ShortcutProblem.missing }
        let lines = measures.compactMap { item -> String? in
            guard let n = row.read(item), n.isFinite, n >= 0 else { return nil }
            switch item {
            case .recovery, .sleep: guard n <= 100 else { return nil }
            case .sleepMinutes: guard n > 0, n <= 1080 else { return nil }
            case .strain: guard n <= 21 else { return nil }
            case .hrv: guard (1...500).contains(n) else { return nil }
            case .restingHR: guard (30...120).contains(n) else { return nil }
            case .steps: guard n <= 200_000 else { return nil }
            case .energy: guard n <= 40_000 else { return nil }
            default: return nil
            }
            let label = item.isDuration ? "Time asleep" : item.label
            return "\(label) \(units.value(n, item, units: item != .steps))"
        }
        guard !lines.isEmpty else { throw ShortcutProblem.missing }
        return ([key] + lines).joined(separator: "\n")
    }
}

struct ReadNOOPDayIntent: AppIntent {
    static let title: LocalizedStringResource = "Get Daily Reading"
    static let description = IntentDescription("Read saved values for a single day from your selected WHOOP history. Omit the day for today.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Reading", default: .summary) var reading: ShortcutMetric
    @Parameter(title: "Day") var day: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Get \(\.$reading)") { \.$day }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let context = try await ShortcutSession.capture()
        let now = Date(), requested = day ?? now
        guard requested.timeIntervalSince1970.isFinite, requested >= Date(timeIntervalSince1970: 0),
              context.clock.start(of: requested) <= context.clock.start(of: now) else { throw ShortcutProblem.missing }
        let key = context.clock.key(requested)
        let rows = try await context.source.store.days(from: key, through: key, source: context.source.id)
        let result = try reading.text(rows.first, key: key, units: context.units)
        try await context.verify()
        return .result(value: result, dialog: IntentDialog(stringLiteral: result))
    }
}

enum ShortcutDestination: String, AppEnum, CaseIterable {
    case workout, lift, session, journal, coach, alarm, device, alerts
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "NOOP action")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .workout: "Workout setup", .lift: "Lift setup", .session: "Current workout",
        .journal: "Journal", .coach: "Coach", .alarm: "Wake alarms",
        .device: "Strap settings", .alerts: "Notification settings"
    ]
}

struct OpenNOOPIntent: AppIntent {
    static let title: LocalizedStringResource = "Open in NOOP"
    static let description = IntentDescription("Review a workout, Lift, Coach, journal, alarm or device settings. No recording starts automatically.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Open") var destination: ShortcutDestination

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$destination)") }

    @MainActor func perform() async throws -> some IntentResult {
        let context = try await ShortcutSession.capture()
        try context.open(destination)
        return .result()
    }
}
