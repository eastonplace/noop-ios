import Foundation

public struct AthleteProfile: Codable, Sendable, Equatable {
    public enum Sex: String, Codable, Sendable { case female, male, unspecified }
    public var age: Double?
    public var maximumHR: Double?
    public var restingHR: Double?
    public var weightKg: Double?
    public var heightCm: Double?
    public var sex: Sex
    public var sleepGoalMinutes: Double?
    public var waistCm: Double?
    public init(age: Double? = nil, maximumHR: Double? = nil, restingHR: Double? = nil,
                weightKg: Double? = nil, heightCm: Double? = nil, sex: Sex = .unspecified,
                sleepGoalMinutes: Double? = nil, waistCm: Double? = nil) {
        self.age = age
        self.maximumHR = maximumHR
        self.restingHR = restingHR
        self.weightKg = weightKg
        self.heightCm = heightCm
        self.sex = sex
        self.sleepGoalMinutes = sleepGoalMinutes
        self.waistCm = waistCm
    }
}

/// A sample may carry any subset of the streams. Motion is normalized to 0...1,
/// oxygen to percent, temperature to °C, RR to milliseconds. Provide one active source.
public struct MetricSample: Sendable, Equatable {
    public let at: Date
    public let heartRate, rrMilliseconds, motion, respiratoryRate, skinTemperature, oxygen: Double?
    public let beatOrdinal: Int?
    public init(at: Date, heartRate: Double? = nil, rrMilliseconds: Double? = nil,
                motion: Double? = nil, respiratoryRate: Double? = nil,
                skinTemperature: Double? = nil, oxygen: Double? = nil, beatOrdinal: Int? = nil) {
        self.at = at
        self.heartRate = heartRate
        self.rrMilliseconds = rrMilliseconds
        self.motion = motion
        self.respiratoryRate = respiratoryRate
        self.skinTemperature = skinTemperature
        self.oxygen = oxygen
        self.beatOrdinal = beatOrdinal
    }
}

public struct StageInterval: Codable, Sendable, Equatable {
    public enum Stage: String, Codable, Sendable { case awake, light, deep, rem, asleep, unknown }
    public let start, end: Date
    public let stage: Stage
    public init(start: Date, end: Date, stage: Stage) {
        self.start = start
        self.end = end
        self.stage = stage
    }
}

public struct SleepWindow: Codable, Sendable, Equatable {
    public let start, end: Date
    public let isNap, corrected: Bool
    public let stages: [StageInterval]
    public let asleepMinutes: Double?
    public init(start: Date, end: Date, isNap: Bool = false, corrected: Bool = false,
                stages: [StageInterval] = [], asleepMinutes: Double? = nil) {
        self.start = start
        self.end = end
        self.isNap = isNap
        self.corrected = corrected
        self.stages = stages
        self.asleepMinutes = asleepMinutes
    }
}

/// Intervals and load already associated with this source. Exclude paused segments.
public struct TrainingInterval: Sendable, Equatable {
    public let start, end: Date
    public let muscularLoad: Double
    /// Original start of a finished workout, even when a pause spans midnight.
    public let completedWorkoutStart: Date?
    public init(start: Date, end: Date, muscularLoad: Double = 0, completedWorkoutStart: Date? = nil) {
        self.start = start
        self.end = end
        self.muscularLoad = muscularLoad
        self.completedWorkoutStart = completedWorkoutStart
    }
}

/// Strain values in this module are always displayed points (0...21).
public struct DayHistory: Codable, Sendable, Equatable {
    public let day: Date
    public let hrv, restingHR, respiratoryRate, skinTemperature, strain: Double?
    public let sleepMinutes, napMinutes, sleepDebtMinutes, efficiency: Double?
    public let bedtime, wake: Date?
    public let imported: Bool
    public let daytimeHR, recovery: Double?
    public init(day: Date, hrv: Double? = nil, restingHR: Double? = nil,
                respiratoryRate: Double? = nil, skinTemperature: Double? = nil,
                strain: Double? = nil, sleepMinutes: Double? = nil, napMinutes: Double? = nil,
                sleepDebtMinutes: Double? = nil, efficiency: Double? = nil,
                bedtime: Date? = nil, wake: Date? = nil, imported: Bool = false,
                daytimeHR: Double? = nil, recovery: Double? = nil) {
        self.day = day
        self.hrv = hrv
        self.restingHR = restingHR
        self.respiratoryRate = respiratoryRate
        self.skinTemperature = skinTemperature
        self.strain = strain
        self.sleepMinutes = sleepMinutes
        self.napMinutes = napMinutes
        self.sleepDebtMinutes = sleepDebtMinutes
        self.efficiency = efficiency
        self.bedtime = bedtime
        self.wake = wake
        self.imported = imported
        self.daytimeHR = daytimeHR
        self.recovery = recovery
    }
}

public struct DayInput: Sendable {
    public var day, asOf: Date
    public var timeZone: TimeZone
    public var profile: AthleteProfile
    public var samples: [MetricSample]
    public var history: [DayHistory]
    public var sleep: [SleepWindow]
    public var workouts: [TrainingInterval]
    /// Prior-day sessions can contradict overnight sleep without belonging to today's load.
    public var sleepOnlyWorkouts: [TrainingInterval] = []
    public var sleepExclusions: [TrainingInterval] {
        sleepOnlyWorkouts.isEmpty ? workouts : workouts + sleepOnlyWorkouts
    }
    public var steps: Int?
    public var activeEnergyKcal, basalEnergyKcal: Double?
    /// Nights already owned by neighboring saved dates after a time-zone change.
    public var reservedNights: [Range<Date>] = []
    public var detectSleep: Bool
    public var baselineReset: Date?
    public var personalStress: Bool
    public init(day: Date, timeZone: TimeZone, asOf: Date, profile: AthleteProfile,
                samples: [MetricSample], history: [DayHistory] = [],
                sleep: [SleepWindow] = [], workouts: [TrainingInterval] = [], steps: Int? = nil,
                activeEnergyKcal: Double? = nil, basalEnergyKcal: Double? = nil,
                detectSleep: Bool = true, baselineReset: Date? = nil, personalStress: Bool = false) {
        self.day = day
        self.timeZone = timeZone
        self.asOf = asOf
        self.profile = profile
        self.samples = samples
        self.history = history
        self.sleep = sleep
        self.workouts = workouts
        self.steps = steps
        self.activeEnergyKcal = activeEnergyKcal
        self.basalEnergyKcal = basalEnergyKcal
        self.detectSleep = detectSleep
        self.baselineReset = baselineReset
        self.personalStress = personalStress
    }
}

public struct StressPoint: Codable, Sendable, Equatable {
    public let at: Date
    public let score: Double
}

public struct ActivityCandidate: Codable, Sendable, Equatable {
    public let start, end: Date
    public let peakHR, averageHR: Double
}

public struct DayReport: Codable, Sendable, Equatable {
    public let modelID: String
    public let day: Date
    public let recovery, strain, sleepScore, hrv, restingHR: Double?
    public let respiratoryRate, skinTemperature, oxygen: Double?
    public let calories, stress, strainTarget: Double?
    public let sleep: SleepWindow?
    public let sleepNeedMinutes, sleepDebtMinutes, napMinutes: Double
    public let baselineNights: Int
    public let coverageSeconds: Double
    /// Index 0 is below zone one. The remaining indices correspond to zones 1 to 5.
    public let zoneSeconds: [Double]
    public let stressHistory: [StressPoint]
    /// P10 across qualifying waking hours. Persist this with its source, independently of display mode.
    public let daytimeHR: Double?
    public let usesPersonalStress: Bool
    public let activities: [ActivityCandidate]
    public let trainingLoad: TrainingLoad?
    public let fitness: FitnessEstimate?
    public let hrvTrend: HRVTrend?
    public let recoveryDrivers: [RecoveryDriver]
}

public struct TrainingLoad: Codable, Sendable, Equatable {
    public let acute, chronic: Double
    public let measuredDays: Int
}

public struct RecoveryDriver: Codable, Sendable, Equatable {
    public enum Metric: String, Codable, Sendable { case hrv, restingHR, respiratoryRate, sleep, skinTemperature }
    public let metric: Metric
    public let deviation: Double
    public let weight: Double
}

/// Suggested display range from the fork's daily training policy.
public struct TrainingGoal: Sendable, Equatable {
    public enum Progress: Sendable { case unknown, below, within, above }
    public let lower, upper: Double
    public let progress: Progress

    init(target: Double, strain: Double?) {
        lower = min(21, 0.85 * target)
        upper = min(21, 1.10 * target)
        if let strain {
            progress = strain < lower ? .below : strain > upper ? .above : .within
        } else {
            progress = .unknown
        }
    }
}

extension DayReport {
    public var trainingGoal: TrainingGoal? {
        strainTarget.map { TrainingGoal(target: $0, strain: strain) }
    }
}
