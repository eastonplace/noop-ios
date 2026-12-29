/// Library-local presentation preferences. No change here deletes saved data
/// or authorizes Health access, notifications or a strap action.
public struct FeatureChoices: Codable, Equatable, Sendable {
    public var trainingPlans = true
    public var breathe = false
    public var journal: Bool
    // Optional for compatibility with preferences written before 3.4.
    private var streetMaps: Bool?
    public var runMaps: Bool {
        get { streetMaps ?? true }
        set { streetMaps = newValue }
    }
    private var water = false
    private var coffee = false
    private var checkIn = false

    public init(journal: Bool = false) { self.journal = journal }

    public var hydration: Bool { journal && water }
    public var caffeine: Bool { journal && coffee }
    public var mood: Bool { journal && checkIn }

    /// Turning off Journal pauses all three trackers. Turning it back on
    /// restores just the ones the user chose.
    public mutating func setTracking(_ measure: Measure, enabled: Bool) {
        switch measure {
        case .hydration: water = enabled
        case .caffeine: coffee = enabled
        case .mood: checkIn = enabled
        default: return
        }
        if enabled { journal = true }
    }

    public func includes(_ measure: Measure) -> Bool {
        switch measure {
        case .hydration: hydration
        case .caffeine: caffeine
        case .mood: mood
        default: true
        }
    }
}

public extension Personalization {
    func allows(_ route: ExternalRoute) -> Bool {
        switch route {
        case .journal: features.journal
        case .breathe: features.breathe
        case .plan: features.trainingPlans
        case .coach: showCoach
        case .trends(let metric): metric.map(features.includes) ?? true
        default: true
        }
    }
}
