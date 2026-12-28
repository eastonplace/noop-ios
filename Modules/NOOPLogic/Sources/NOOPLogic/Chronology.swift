import Foundation

/// Local Gregorian day labels survive clock changes. Sensor instants are always absolute.
public struct DayClock: Sendable {
    public let calendar: Calendar

    public init(_ timeZone: TimeZone = .current) {
        var value = Calendar(identifier: .gregorian)
        value.timeZone = timeZone
        calendar = value
    }

    public func key(_ instant: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: instant)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    public func start(_ key: String) -> Date? {
        let fields = key.split(separator: "-", omittingEmptySubsequences: false)
        guard fields.count == 3, key.utf8.count == 10,
              let y = Int(fields[0]), let m = Int(fields[1]), let d = Int(fields[2]),
              let date = calendar.date(from: DateComponents(year: y, month: m, day: d)),
              self.key(date) == key else { return nil }
        return calendar.startOfDay(for: date)
    }

    public func start(of date: Date) -> Date { calendar.startOfDay(for: date) }

    public func shifted(_ date: Date, by days: Int) -> Date {
        calendar.date(byAdding: .day, value: days, to: date) ?? date
    }

    public func minute(_ instant: Date) -> Int {
        let time = calendar.dateComponents([.hour, .minute], from: instant)
        return 60 * (time.hour ?? 0) + (time.minute ?? 0)
    }

    public func occurrence(_ minute: Int, on date: Date) -> Date? {
        guard (0..<1440).contains(minute) else { return nil }
        return calendar.date(bySettingHour: minute / 60, minute: minute % 60, second: 0,
                             of: date, matchingPolicy: .nextTime, repeatedTimePolicy: .first)
    }

    public func next(_ minute: Int, weekdays: Set<Int>, after now: Date) -> Date? {
        let today = start(of: now)
        for offset in 0...7 {
            let day = shifted(today, by: offset)
            if !weekdays.isEmpty && !weekdays.contains(calendar.component(.weekday, from: day)) { continue }
            if let instant = occurrence(minute, on: day), instant > now, calendar.isDate(instant, inSameDayAs: day) {
                return instant
            }
        }
        return nil
    }
}

public struct QuietHours: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var start: Int
    public var end: Int

    public init(enabled: Bool = true, start: Int = 1260, end: Int = 480) {
        self.enabled = enabled
        self.start = start
        self.end = end
    }

    public func contains(_ minute: Int) -> Bool {
        guard enabled, start != end else { return false }
        return start < end ? (start..<end).contains(minute) : (minute >= start || minute < end)
    }
}

public enum Measure: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case recovery, strain, sleep, heartRate, hrv, restingHR, respiratoryRate, oxygen, temperature
    case stress, steps, energy, sleepMinutes, efficiency, deep, rem, sleepDebt, sleepNeed, trainingLoad
    case weight, hydration, caffeine, mood
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .recovery: "Recovery"
        case .strain: "Strain"
        case .sleep: "Sleep"
        case .heartRate: "Heart rate"
        case .hrv: "HRV"
        case .restingHR: "Resting HR"
        case .respiratoryRate: "Respiratory rate"
        case .oxygen: "Blood oxygen"
        case .temperature: "Skin temperature"
        case .stress: "Stress"
        case .steps: "Steps"
        case .energy: "Calories"
        case .sleepMinutes: "Time asleep"
        case .efficiency: "Sleep efficiency"
        case .deep: "Deep sleep"
        case .rem: "REM sleep"
        case .sleepDebt: "Sleep debt"
        case .sleepNeed: "Sleep need"
        case .trainingLoad: "Training load"
        case .weight: "Weight"
        case .hydration: "Hydration"
        case .caffeine: "Caffeine"
        case .mood: "Mood"
        }
    }

    public var symbol: String {
        switch self {
        case .recovery: "arrow.trianglehead.clockwise.heart"
        case .strain: "flame.fill"
        case .sleep: "moon.fill"
        case .heartRate: "heart.fill"
        case .hrv: "waveform.path.ecg"
        case .restingHR: "heart.circle.fill"
        case .respiratoryRate: "lungs.fill"
        case .oxygen: "drop.degreesign.fill"
        case .temperature: "thermometer.medium"
        case .stress: "waveform.path"
        case .steps: "figure.walk"
        case .energy: "bolt.fill"
        case .sleepMinutes: "bed.double.fill"
        case .efficiency: "moon.zzz.fill"
        case .deep: "moon.stars.fill"
        case .rem: "eye.fill"
        case .sleepDebt: "clock.badge.exclamationmark"
        case .sleepNeed: "alarm.fill"
        case .trainingLoad: "figure.run"
        case .weight: "scalemass.fill"
        case .hydration: "drop.fill"
        case .caffeine: "cup.and.saucer.fill"
        case .mood: "face.smiling"
        }
    }

    public var isDuration: Bool { [.sleepMinutes, .sleepDebt, .sleepNeed, .deep, .rem].contains(self) }

    public var unit: String {
        switch self {
        case .recovery, .sleep, .oxygen, .efficiency: "%"
        case .strain, .stress, .trainingLoad, .mood: ""
        case .heartRate, .restingHR: "bpm"
        case .hrv: "ms"
        case .respiratoryRate: "rpm"
        case .temperature: "°C"
        case .steps: "steps"
        case .energy: "kcal"
        case .sleepMinutes, .deep, .rem, .sleepDebt, .sleepNeed: "min"
        case .weight: "kg"
        case .hydration: "mL"
        case .caffeine: "mg"
        }
    }

    public var precision: Int {
        switch self {
        case .stress, .strain, .respiratoryRate, .temperature, .trainingLoad, .weight: 1
        default: 0
        }
    }
}

public enum Language {
    public static func duration(minutes: Double?) -> String {
        guard let value = minutes, value.isFinite, value >= 0, value <= 100_000 else { return "—" }
        let minutes = Int(value.rounded())
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h \(minutes % 60)m"
    }
}
