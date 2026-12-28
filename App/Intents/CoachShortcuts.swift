import AppIntents
import Foundation

@MainActor
private func reviewInCoach(_ text: String) async throws {
    let session = try await ShortcutSession.capture()
    try session.draft(text)
}

struct AskLocalCoachIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Coach"
    static let description = IntentDescription("Open a draft in NOOP. Review your question and tap Send to use Coach.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Question", requestValueDialog: "What would you like to ask Coach?") var question: String
    static var parameterSummary: some ParameterSummary { Summary("Ask Coach \(\.$question)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        try await reviewInCoach(question)
        return .result(dialog: "Review your question in NOOP before sending.")
    }
}

enum LocalCoachPlanAction: String, AppEnum {
    case build, review
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Lift plan")
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .build: "Build a routine", .review: "Review routines"
    ]
}

struct LocalCoachPlanIntent: AppIntent {
    static let title: LocalizedStringResource = "Plan a Lift with Coach"
    static let description = IntentDescription("Draft a question about Lift routines. Review it before sending in NOOP.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    @Parameter(title: "Plan action", default: .build) var action: LocalCoachPlanAction
    static var parameterSummary: some ParameterSummary { Summary("\(\.$action) with Coach") }

    func perform() async throws -> some IntentResult {
        try await reviewInCoach(action == .build ? "Build a full body strength routine" : "What routines have I saved?")
        return .result()
    }
}

// Preserve the identifiers used by previously saved 2.0.4 shortcuts. Each
// entry point hands off an unsent draft through the same source-bound path.

struct LocalCoachMorningIntent: AppIntent {
    static let title: LocalizedStringResource = "Morning Outlook"
    static let description = IntentDescription("Review an unsent question in NOOP Coach.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    func perform() async throws -> some IntentResult {
        try await reviewInCoach("Give me my morning brief")
        return .result()
    }
}

struct LocalCoachEveningIntent: AppIntent {
    static let title: LocalizedStringResource = "Evening Review"
    static let description = IntentDescription("Review an unsent question in NOOP Coach.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    func perform() async throws -> some IntentResult {
        try await reviewInCoach("Give me an evening summary")
        return .result()
    }
}

struct LocalCoachWeeklyIntent: AppIntent {
    static let title: LocalizedStringResource = "Weekly Review"
    static let description = IntentDescription("Review an unsent question in NOOP Coach.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    func perform() async throws -> some IntentResult {
        try await reviewInCoach("Give me a weekly review")
        return .result()
    }
}

struct LocalCoachActivityIntent: AppIntent {
    static let title: LocalizedStringResource = "Activity Review"
    static let description = IntentDescription("Review an unsent question in NOOP Coach.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    func perform() async throws -> some IntentResult {
        try await reviewInCoach("Review my last workout")
        return .result()
    }
}

struct LocalCoachSleepIntent: AppIntent {
    static let title: LocalizedStringResource = "Sleep Review"
    static let description = IntentDescription("Review an unsent question in NOOP Coach.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    static let openAppWhenRun = true
    @available(iOS 26.0, *) static var supportedModes: IntentModes { .foreground(.immediate) }

    func perform() async throws -> some IntentResult {
        try await reviewInCoach("How did I sleep last night?")
        return .result()
    }
}
