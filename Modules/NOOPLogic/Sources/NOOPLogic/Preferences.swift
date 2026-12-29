import Foundation

/// Display units are independent from the canonical units of measurements and stored scores.
public struct DisplayUnits: Codable, Equatable, Sendable {
    public var metric: Bool
    public var fahrenheit: Bool
    public var strain100: Bool
    public init(metric: Bool = false, fahrenheit: Bool = true, strain100: Bool = false) {
        self.metric = metric
        self.fahrenheit = fahrenheit
        self.strain100 = strain100
    }

    public func unit(_ key: Measure) -> String {
        switch key {
        case .temperature: fahrenheit ? "°F" : "°C"
        case .weight: metric ? "kg" : "lb"
        case .hydration: metric ? "mL" : "fl oz"
        case .strain, .trainingLoad: strain100 ? "/100" : ""
        default: key.isDuration ? "" : key.unit
        }
    }

    public func converted(_ value: Double, _ key: Measure) -> Double {
        switch key {
        case .temperature where fahrenheit: value * 1.8 // temperature is a deviation
        case .weight where !metric: value * 2.20462262185
        case .hydration where !metric: value / 29.5735295625
        case .strain, .trainingLoad: strain100 ? value * 100 / 21 : value
        default: value
        }
    }

    public func precision(for key: Measure) -> Int {
        (key == .strain || key == .trainingLoad) && strain100 ? 0 : key.precision
    }

    public func value(_ value: Double?, _ key: Measure, signed: Bool = false, units: Bool = false) -> String {
        guard let value, value.isFinite else { return "—" }
        // Signed trend deltas are differences, not absolute scores.
        if key == .recovery, !signed {
            guard let percent = RecoveryBand.percent(value) else { return "—" }
            return percent.formatted() + (units ? "%" : "")
        }
        let number = converted(value, key)
        guard number.isFinite else { return "—" }
        let magnitude: String
        if key.isDuration {
            magnitude = Language.duration(minutes: abs(number))
        } else {
            let precision = precision(for: key)
            magnitude = abs(number).formatted(.number.precision(.fractionLength(precision)))
        }
        guard magnitude != "—" else { return magnitude }
        let sign = number < 0 ? "−" : (signed || key == .temperature) && value > 0 ? "+" : ""
        let label = unit(key)
        guard units, !label.isEmpty else { return sign + magnitude }
        let gap = label == "%" || label.hasPrefix("/") ? "" : " "
        return sign + magnitude + gap + label
    }
}

public struct LiveChoices: Codable, Sendable, Equatable {
    public var heart, workout, lift, wristCues, details, widgets, sync: Bool
    // Optional for existing 3.0 preview installations. A missing key never opts in.
    private var shareVitals: Bool?
    public var widgetVitals: Bool {
        get { shareVitals == true }
        set { shareVitals = newValue ? true : nil }
    }
    public var sharesWidgetVitals: Bool { widgets && widgetVitals && details }
    public var hasActivity: Bool { heart || workout || lift || sync }
    public init(heart: Bool = false, workout: Bool = false, lift: Bool = false,
                wristCues: Bool = false, details: Bool = true, widgets: Bool = false, sync: Bool = false) {
        self.heart = heart
        self.workout = workout
        self.lift = lift
        self.wristCues = wristCues
        self.details = details
        self.widgets = widgets
        self.sync = sync
    }
}

public struct Personalization: Codable, Equatable, Sendable {
    public static let defaultTiles: [Measure] = [.hrv, .stress, .restingHR, .steps, .respiratoryRate, .energy]
    public var title: String = ""
    public var birthday: Date?
    public var age: Int?
    public var sex = "unspecified"
    public var height: Double?
    public var weight: Double?
    public var waist: Double?
    public var hrMax: Int?
    public var ticksPerStep = 1.0
    public var stepGoal = 10_000
    public var sleepGoal = 480
    public var baselineReset: Date?
    public var personalStress = false
    public var tiles = defaultTiles
    public var units = DisplayUnits()
    public var live = LiveChoices()
    public var alerts = AlertPreferences()
    public var alarms: [WakeSchedule] = []
    public var phoneBackup = false
    public var windDownByWeekday: [Int: Int] = [:]
    public var autoConnect = true
    public var onboardingComplete = false
    public var useBars = false
    public var showCoach = true

    // Optional on disk so 3.0–3.2 records retain their original settings.
    // A pre-existing Journal reminder is an explicit choice.
    private var featureChoices: FeatureChoices?
    public var features: FeatureChoices {
        get { featureChoices ?? FeatureChoices(journal: alerts.enabled.contains(.journal)) }
        set { featureChoices = newValue }
    }

    public mutating func adoptLegacyFeatures(in defaults: UserDefaults) {
        guard featureChoices == nil, defaults.object(forKey: "noop.hydrationTracking") as? Bool == true else { return }
        features.setTracking(.hydration, enabled: true)
    }

    public init() {}

    public func years(on date: Date, clock: DayClock) -> Int? {
        let years = birthday.flatMap { clock.calendar.dateComponents([.year], from: $0, to: date).year } ?? age
        return years.flatMap { (1...120).contains($0) ? $0 : nil }
    }

    /// Read the prior app's explicit choices. Do not infer notification or sensor consent from having a profile.
    public static func previous(in defaults: UserDefaults) -> Self {
        var value = Self()
        value.adoptLegacyFeatures(in: defaults)
        func number(_ key: String) -> Double? { (defaults.object(forKey: key) as? NSNumber)?.doubleValue }
        func int(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            guard let n = defaults.object(forKey: key) as? Int, range.contains(n) else { return fallback }
            return n
        }
        value.birthday = defaults.object(forKey: "profile.dateOfBirth") as? Date
        value.age = defaults.object(forKey: "profile.age") as? Int
        value.sex = defaults.string(forKey: "profile.sex") ?? "unspecified"
        value.height = number("profile.heightCm").flatMap { $0 > 0 ? $0 : nil }
        value.weight = number("profile.weightKg").flatMap { $0 > 0 ? $0 : nil }
        value.waist = number("profile.waistCm").flatMap { $0 > 0 ? $0 : nil }
        value.hrMax = (defaults.object(forKey: "profile.hrMaxOverride") as? Int).flatMap { (80...240).contains($0) ? $0 : nil }
        value.ticksPerStep = number("profile.stepTicksPerStep").flatMap { (0.5...30).contains($0) ? $0 : nil } ?? 1
        value.onboardingComplete = defaults.string(forKey: "noop.lastSeenChangelogVersion") != nil
        if let unit = defaults.string(forKey: "units.system") { value.units.metric = unit == "metric" }
        else if value.onboardingComplete { value.units.metric = true }
        value.units.fahrenheit = defaults.string(forKey: "units.temperature").map { $0 == "fahrenheit" } ?? !value.units.metric
        value.units.strain100 = defaults.string(forKey: "effort.scale") == "hundred"
        value.useBars = defaults.string(forKey: "trend.chart.style") == "bar"
        if let data = defaults.data(forKey: "behavior.wakeAlarms.v1"),
           let list = try? JSONDecoder().decode([WakeSchedule].self, from: data) {
            var unique = Set<UUID>()
            value.alarms = list.filter { $0.valid && unique.insert($0.id).inserted }
        } else if defaults.data(forKey: "behavior.wakeAlarms.v1") == nil,
                  defaults.object(forKey: "behavior.smartAlarmEnabled") != nil,
                  let legacyID = UUID(uuidString: "00000000-0000-0000-0000-000000000001") {
            let days = defaults.array(forKey: "behavior.smartAlarmWeekdays") as? [Int] ?? []
            let mode = WakeSchedule.Mode(rawValue: defaults.string(forKey: "behavior.smartAlarmMode") ?? "") ?? .exactTime
            value.alarms = [WakeSchedule(id: legacyID, enabled: defaults.bool(forKey: "behavior.smartAlarmEnabled"),
                            minutes: int("behavior.smartAlarmMinutes", 420, 0...1439),
                            weekdays: Set(days.filter { (1...7).contains($0) }), mode: mode)]
        }
        value.phoneBackup = value.alarms.contains { $0.enabled }
        if let old = defaults.object(forKey: "liveActivity.enabled") as? Bool {
            // 2.0.4 described this control as live heart rate only.
            value.live.heart = old
        }
        let prefix = "notifications.v1."
        let groups: [Notice: String] = [
            .morning: "morningSummary", .target: "strainTarget", .workout: "workoutSummary",
            .plan: "workoutPlan", .weekly: "weeklyReview", .journal: "journalCheckIn"
        ]
        var enabled = Set(groups.compactMap { defaults.string(forKey: prefix + "mode." + $1) == "notify" ? $0 : nil })
        if defaults.bool(forKey: "behavior.batteryAlerts") { enabled.formUnion([.lowBattery, .batteryFull]) }
        if defaults.bool(forKey: "behavior.batteryPredictiveAlerts") { enabled.insert(.lowBattery) }
        if defaults.bool(forKey: "windDown.enabled") { enabled.insert(.windDown) }
        let quiet = QuietHours(enabled: defaults.object(forKey: prefix + "quietHoursEnabled") as? Bool ?? true,
                               start: int(prefix + "quietStartMinutes", 1260, 0...1439),
                               end: int(prefix + "quietEndMinutes", 480, 0...1439))
        let days = defaults.array(forKey: prefix + "journalWeekdays") as? [Int] ?? []
        value.alerts = AlertPreferences(enabled: enabled, quiet: quiet,
            showDetails: defaults.bool(forKey: prefix + "showHealthDetails"),
            windDownLead: int("windDown.leadMinutes", 30, 0...120), wake: int("windDown.wakeMinutes", 420, 0...1439),
            journalTime: int(prefix + "journalMinutes", 1200, 0...1439),
            journalDays: Set(days.filter { (1...7).contains($0) }),
            weeklyTime: int(prefix + "weeklyReviewMinutes", 1080, 0...1439), weeklyDay: int(prefix + "weeklyReviewWeekday", 1, 1...7),
            planLead: int(prefix + "workoutReminderLeadMinutes", 30, 0...120),
            paused: defaults.object(forKey: prefix + "proactiveEnabled") as? Bool == false || defaults.bool(forKey: prefix + "dryRunEnabled"))
        if let bytes = defaults.data(forKey: "windDown.perDayWakeMinutes"),
           let previous = try? JSONDecoder().decode([String: Int].self, from: bytes) {
            for (key, minute) in previous {
                if let day = Int(key), (1...7).contains(day), (0...1439).contains(minute) {
                    value.windDownByWeekday[day] = minute
                }
            }
        }
        return value
    }
}
