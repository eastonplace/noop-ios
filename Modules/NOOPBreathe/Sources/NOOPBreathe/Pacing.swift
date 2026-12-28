import Foundation
import NOOPLogic

enum Mode: String, CaseIterable, Sendable { case breathe = "Paced", sweep = "Resonance", calm = "Calm me" }

struct Phase: Equatable, Sendable {
    enum Action: String { case inhale = "Inhale", exhale = "Exhale", hold = "Hold", rest = "Breathe freely" }
    let action: Action
    let seconds: Double
    let title: String

    init(_ action: Action, _ seconds: Double, _ name: String? = nil) {
        self.action = action
        self.seconds = seconds
        self.title = name ?? action.rawValue
    }
}

struct Rhythm: Equatable, Sendable, Identifiable {
    let id: String
    let phases: [Phase]
    let minutes: Int
    let period: Double
    private let exhalations: Int

    init(_ id: String, _ phases: [Phase], _ minutes: Int = 5) {
        self.id = id
        self.phases = phases
        self.minutes = minutes
        period = phases.reduce(0) { $0 + $1.seconds }
        exhalations = phases.filter { $0.action == .exhale }.count
    }

    static func pair(_ title: String, _ a: Double, _ b: Double, _ minutes: Int = 5) -> Self {
        .init(title, [.init(.inhale, a), .init(.exhale, b)], minutes)
    }

    static let coherence = pair("Coherence", 5.5, 5.5, 10)
    static let catalog: [Self] = [
        coherence, .pair("Relax", 4, 6),
        .init("Box", [.init(.inhale, 4), .init(.hold, 4), .init(.exhale, 4), .init(.hold, 4)]),
        .init("Deep breathing", [.init(.inhale, 4), .init(.hold, 2), .init(.exhale, 6)]),
        .init("Diaphragmatic", [.init(.inhale, 4, "Belly in"), .init(.hold, 2), .init(.exhale, 6, "Belly out")]),
        .init("Alternate nostril", [.init(.inhale, 4, "Inhale left"), .init(.hold, 4), .init(.exhale, 4, "Exhale right"),
                                   .init(.inhale, 4, "Inhale right"), .init(.hold, 4), .init(.exhale, 4, "Exhale left")]),
        .init("4-7-8", [.init(.inhale, 4), .init(.hold, 7), .init(.exhale, 8)]),
        .init("Buteyko", [.init(.inhale, 2.5), .init(.exhale, 3.5), .init(.hold, 3.5)]),
        .init("Tummo", [.init(.exhale, 1), .init(.hold, 10), .init(.inhale, 7), .init(.hold, 15), .init(.exhale, 7)]),
        .pair("Ujjayi", 4.5, 4.5, 10), .pair("Bhastrika", 1, 1),
        .init("Qi Gong", [.init(.inhale, 4.5), .init(.hold, 1.5), .init(.exhale, 4.5), .init(.hold, 1.5)], 15),
        .pair("Soma", 2, 2, 10),
        .init("Buteyko reduced", [.init(.inhale, 2), .init(.exhale, 3), .init(.hold, 4)], 15),
        .pair("Coherent 6-6", 6, 6, 10),
        .pair("Presence regular", 3.8, 3.8, 15), .pair("Presence mid", 2.4, 2.4, 15),
        .pair("Presence punching", 1.9, 1.9, 15),
        .init("Kapalabhati", [], 5), .init("Holotropic", [], 15), .init("Wim Hof", [], 15),
        .init("Shamanic", [], 10)
    ]

    static func personal(_ pace: Double) -> Self {
        let seconds = 30 / pace
        return pair("Personal pace", seconds, seconds, 10)
    }

    var cadence: String {
        phases.isEmpty ? "Timer only" : phases.map { $0.seconds.formatted(.number.precision(.fractionLength(0...1))) }
            .joined(separator: " · ") + " s"
    }

    func position(at elapsed: Double) -> Position {
        guard !phases.isEmpty, elapsed.isFinite, elapsed >= 0 else {
            return Position(phase: .init(.rest, 60), remaining: 60, fill: 0.5, breaths: 0)
        }
        let laps = floor(elapsed / period + 1e-10)
        let t = max(0, elapsed - period * laps)
        var cursor = 0.0, full = false
        var breaths = Int(laps) * exhalations
        for (index, phase) in phases.enumerated() {
            let end = cursor + phase.seconds
            if t < end - 1e-10 || index == phases.count - 1 {
                let p = min(1, max(0, (t - cursor) / phase.seconds))
                let eased = 0.5 - 0.5 * cos(.pi * p)
                let fill: Double = switch phase.action {
                case .inhale: eased
                case .exhale: 1 - eased
                default: full ? 1 : 0
                }
                return Position(phase: phase, remaining: max(0, end - t), fill: fill, breaths: breaths)
            }
            if phase.action == .inhale { full = true }
            if phase.action == .exhale { full = false; breaths += 1 }
            cursor = end
        }
        preconditionFailure("A nonempty rhythm always has a last phase")
    }
}

struct Position: Equatable, Sendable {
    let phase: Phase
    var remaining: Double
    var fill: Double
    var breaths: Int
    var pace: Double?
    var step: Int?
}

struct Plan: Sendable {
    let mode: Mode
    let rhythm: Rhythm
    let paces: [Double]
    private let segments: [Rhythm]
    let limit: Double?
    var title: String { mode == .breathe ? rhythm.id : mode.rawValue }
    init(mode: Mode = .breathe, rhythm: Rhythm = .coherence, minutes: Int = 10, full: Bool = false) {
        self.mode = mode
        self.rhythm = rhythm
        paces = mode == .sweep ? (full ? [4.5, 5, 5.5, 6, 6.5, 7] : [4.5, 5.5, 6.5]) : []
        segments = paces.map(Rhythm.personal)
        limit = switch mode {
        case .breathe: minutes > 0 ? Double(min(minutes, 60) * 60) : nil
        case .sweep: Double(paces.count * 120)
        case .calm: 180
        }
    }

    func position(_ time: Double) -> Position {
        let seconds = time.isFinite ? max(0, min(time, limit ?? 31536000)) : 0
        if mode == .sweep {
            let index = min(paces.count - 1, Int(seconds / 120))
            let t = seconds - Double(index * 120)
            var value = segments[index].position(at: t)
            value.pace = paces[index]
            value.step = index + 1
            value.remaining = min(120 - t, value.remaining)
            value.breaths += Int(paces.prefix(index).reduce(0, +) * 2)
            return value
        }
        return rhythm.position(at: seconds)
    }

    static func fresh(_ sample: SignalPoint?, now: Date, calm: Bool = false) -> Int? {
        guard let sample, (30...240).contains(sample.value),
              (-2.0...(calm ? 8.0 : 20.0)).contains(now.timeIntervalSince(sample.at)) else { return nil }
        return Int(sample.value.rounded())
    }

    static func target(pulse: Int?, elapsed: Double) -> Double? {
        guard let pulse, (61...120).contains(pulse), elapsed >= 0, elapsed < 180 else { return nil }
        return max(50, Double(pulse) - 3 - 5 * min(1, elapsed / 120))
    }
}

struct ActiveTime {
    var base = 0.0
    var origin = ContinuousClock.now
    var paused = false

    func seconds(_ now: ContinuousClock.Instant = .now) -> Double {
        guard !paused else { return base }
        let span = origin.duration(to: now).components
        return base + max(0, Double(span.seconds) + Double(span.attoseconds) * 1e-18)
    }
}
