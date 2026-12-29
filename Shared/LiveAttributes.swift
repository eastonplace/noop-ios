import ActivityKit
import AppIntents
import Foundation
import NOOPLogic

struct SessionAttributes: ActivityAttributes, Sendable {
    typealias ContentState = LiveStatus
    var sessionID: UUID
    var kind: SessionKind
    var started: Date
    var sourceKey: String
}

struct SessionAction: LiveActivityIntent {
    static var title: LocalizedStringResource { "Control NOOP workout" }
    static var description: IntentDescription { "Pause, resume or adjust rest in the current session." }
    static var isDiscoverable: Bool { false }
    static var openAppWhenRun: Bool { false }
    @Parameter(title: "Session") var session: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "State") var expected: String

    init() {}
    init(_ id: UUID, _ name: String, matching state: LiveStatus) {
        session = id.uuidString
        action = name
        expected = state.controlKey
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !NOOP_WIDGET
        try await ApplicationServices.shared.control(id: session, command: action, expected: expected)
        #endif
        return .result()
    }
}

struct WidgetAdvice: Codable, Equatable, Sendable {
    let title, text, evidence: String
    let generatedAt, expiresAt: Date
}

struct Glance: Codable, Equatable, Sendable {
    let day: String
    let updated: Date
    let recovery, strain, sleep, target, stress: Double?
    let bpm: Int?
    let measured: Date?
    let battery: Int?
    let highScale: Bool
    var hrv: Double?
    var resting: Double?
    var trace: [SignalPoint]?
    var history: [SignalPoint]?
    var sync: Date?
    var coach: WidgetAdvice?
    var clockDisplay: ClockDisplay?
    var batteryAt: Date?
    var sleepMinutes: Double?
    var sessions: [Session]?

    struct Session: Identifiable, Codable, Equatable, Sendable {
        let id: UUID
        let title: String
        let strength: Bool
        let minutes: Int
    }

    func bandLevel(at time: Date) -> Int? {
        BandBattery.reading(battery, measured: batteryAt, at: time)
    }

    func advice(at date: Date) -> WidgetAdvice? {
        guard let coach, coach.generatedAt <= date, date < coach.expiresAt,
              day == DayClock().key(date) else { return nil }
        return coach
    }

    func recentTrace(at date: Date) -> [SignalPoint] {
        guard pulse(at: date) != nil else { return [] }
        return (trace ?? []).filter {
            (-2...3_600).contains(date.timeIntervalSince($0.at)) && (30...240).contains($0.value)
        }
    }

    /// The widget is a time-stamped snapshot. Only ActivityKit can show a live pulse.
    func pulse(at date: Date) -> SignalPoint? {
        if let bpm, let measured, (30...240).contains(bpm),
           (-2...900).contains(date.timeIntervalSince(measured)) {
            return SignalPoint(measured, Double(bpm))
        }
        return trace?.last.flatMap {
            (-2...900).contains(date.timeIntervalSince($0.at)) && (30...240).contains($0.value) ? $0 : nil
        }
    }

    var brief: String? {
        let units = DisplayUnits(strain100: highScale)
        if let target, let strain, target > 0 {
            if strain >= target { return "You’ve reached today’s strain target." }
            return "\(units.value(strain, .strain)) of \(units.value(target, .strain)) strain today."
        }
        if let recovery, let sleep {
            return "\(units.value(recovery, .recovery, units: true)) recovery after a \(units.value(sleep, .sleep, units: true)) sleep score."
        }
        return nil
    }

    static var destination: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupIdentifier") as? String,
              group.hasPrefix("group."), let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { return nil }
        return directory.appendingPathComponent("glance-v3.plist")
    }

    static func read(at now: Date = Date()) -> Glance? {
        destination.flatMap { WidgetCache(url: $0).read(at: now) }
    }
}
