import Foundation

public enum StorageError: Error, Sendable, Equatable {
    case sqlite(Int32), closed, invalid(String), invalidDatabase, legacyMismatch, archivedSource,
         staleSource, conflictingReceipt, protectedRecord, concurrentChange, backupFailed
}

public struct Source: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var model: String
    public var nickname: String?
    public var peripheralID: UUID?
    public let brand: String
    public let kind: String
    public let archived: Bool
    public var displayName: String { nickname ?? (model.isEmpty ? brand : model) }
    public init(id: String, model: String, nickname: String? = nil, peripheralID: UUID? = nil,
                brand: String = "WHOOP", kind: String = "liveBLE", archived: Bool = false) {
        self.id = id
        self.model = model
        self.nickname = nickname
        self.peripheralID = peripheralID
        self.brand = brand
        self.kind = kind
        self.archived = archived
    }
}

/// Capture before starting an asynchronous read/compute/write chain. A → B → A invalidates the first token.
public struct SourceToken: Sendable, Equatable {
    public let id: String
    public let generation: Int64
    let storeID: String
}

public enum SampleKind: Int, Sendable, Codable, CaseIterable {
    case heartRate = 1, rr, battery, stepCounter, gravity, skinTemperature, respiration,
         optical, sleepState, spo2, motion, steps, weightKg, energyKcal, hrv, oxygenRaw, ppg, ecg, skinTemperatureRaw, respirationRaw, worn, activityClass
}

/// timestamp is wall time. RR values are milliseconds. Raw streams retain device-native units.
public struct SensorSample: Sendable, Equatable, Codable {
    public let kind: SampleKind
    public let timestamp: Date
    public let value: Double
    public let secondary: Double?
    public let tertiary: Double?
    public let ordinal: Int
    public let transport: String
    public let suspect: Bool?
    public let payload: Data?
    public init(_ kind: SampleKind, at timestamp: Date, value: Double, secondary: Double? = nil,
                tertiary: Double? = nil, ordinal: Int = 0, transport: String, suspect: Bool? = nil,
                payload: Data? = nil) {
        self.kind = kind
        self.timestamp = timestamp
        self.value = value
        self.secondary = secondary
        self.tertiary = tertiary
        self.ordinal = ordinal
        self.transport = transport
        self.suspect = suspect
        self.payload = payload
    }
}

public struct SensorEvent: Sendable, Equatable, Codable {
    public let timestamp: Date
    public let kind: String
    public let payload: Data
    public init(at timestamp: Date, kind: String, payload: Data) {
        self.timestamp = timestamp
        self.kind = kind
        self.payload = payload
    }
}

public struct SensorBatch: Sendable {
    public let id: String
    public let samples: [SensorSample]
    public let events: [SensorEvent]
    public let raw: Data?
    public let cursor: Data?
    public init(id: String, samples: [SensorSample], events: [SensorEvent] = [], raw: Data? = nil, cursor: Data? = nil) {
        self.id = id
        self.samples = samples
        self.events = events
        self.raw = raw
        self.cursor = cursor
    }
}

public struct CommitReceipt: Sendable, Equatable {
    public let id: String
    public let source: String
    public let sequence: Int64
    public let timeBounds: ClosedRange<Date>?
    public let replayed: Bool
    public let cursor: Data?
}

/// day is local Gregorian yyyy-MM-dd, never synthesized from UTC midnight.
/// strain is the stored 0...100 value. Check strainVersion before interpreting legacy records.
public struct DaySummary: Codable, Equatable, Sendable {
    public let day: String
    public let model: String
    public let timeZoneID: String?
    public internal(set) var sourceID: String?
    public var recovery, strain, sleepScore: Double?
    public var strainVersion: Int?
    public var totalSleepMin, efficiency, deepMin, remMin, lightMin: Double?
    public var restingHR, steps, disturbances, exerciseCount: Int?
    public var hrv, spo2, skinTemperatureDeviation, respiration, calories: Double?
    public var metrics: [String: Double]
    public var payload: Data?
    public init(day: String, model: String, timeZoneID: String? = nil, recovery: Double? = nil,
                strain: Double? = nil, sleepScore: Double? = nil, strainVersion: Int? = nil,
                metrics: [String: Double] = [:]) {
        self.day = day
        self.model = model
        self.timeZoneID = timeZoneID
        self.recovery = recovery
        self.strain = strain
        self.sleepScore = sleepScore
        self.strainVersion = strainVersion
        self.metrics = metrics
    }
}

public struct StoredSleep: Codable, Equatable, Sendable {
    public let start: Date
    public var end: Date
    public var adjustedStart: Date?
    public var efficiency: Double?
    public var restingHR: Int?
    public var hrv: Double?
    public var stagesJSON, motionJSON, stateJSON: String?
    public var userEdited: Bool
    public var origin: String
    public init(start: Date, end: Date, stagesJSON: String? = nil, userEdited: Bool = false, origin: String = "noop") {
        self.start = start
        self.end = end
        self.stagesJSON = stagesJSON
        self.userEdited = userEdited
        self.origin = origin
    }
}

public struct StoredWorkout: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let start: Date
    public var end: Date
    public var sport, origin: String
    public var duration, energyKcal: Double?
    public var averageHR, maxHR: Int?
    public var strain: Double?
    public var strainVersion: Int?
    public var distanceM: Double?
    public var notes, zonesJSON: String?
    public var payload: Data?
    public init(id: UUID, start: Date, end: Date, sport: String, origin: String, duration: Double? = nil,
                energyKcal: Double? = nil, averageHR: Int? = nil, maxHR: Int? = nil, strain: Double? = nil,
                strainVersion: Int? = nil, distanceM: Double? = nil, notes: String? = nil, zonesJSON: String? = nil,
                payload: Data? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.sport = sport
        self.origin = origin
        self.duration = duration
        self.energyKcal = energyKcal
        self.averageHR = averageHR
        self.maxHR = maxHR
        self.strain = strain
        self.strainVersion = strainVersion
        self.distanceM = distanceM
        self.notes = notes
        self.zonesJSON = zonesJSON
        self.payload = payload
    }

    public enum ZoneSplit: Equatable, Sendable {
        case seconds([Double])            // Below Z1, Z1...Z5
        case whoopPercentages([Double?]) // Z1...Z5, nil for omitted zones
    }

    /// v62 WHOOP CSV rows preserve percentages, not elapsed seconds. Never
    /// infer the unreported share, normalize the total or modify the raw JSON.
    public var zoneSplit: ZoneSplit? {
        guard let zonesJSON else { return nil }
        let data = Data(zonesJSON.utf8)
        let decoder = JSONDecoder()
        if let times = try? decoder.decode([Double].self, from: data),
           times.count == 6, times.allSatisfy({ (0...604800).contains($0) }) {
            return .seconds(times)
        }
        guard origin == "whoop",
              let fields = try? decoder.decode([String: Double].self, from: data) else { return nil }
        var shares: [Double?] = []
        for i in 1...5 {
            let short = fields["z\(i)"], long = fields["zone\(i)"]
            if let short, let long, short != long { return nil }
            let value = short ?? long
            if let value, !(0...100).contains(value) { return nil }
            shares.append(value)
        }
        return shares.contains(where: { $0 != nil }) ? .whoopPercentages(shares) : nil
    }
}

public struct JournalAnswer: Codable, Sendable, Equatable {
    public var yes: Bool
    public var value: Double?
    public var note: String?
    public init(yes: Bool, value: Double? = nil, note: String? = nil) {
        self.yes = yes
        self.value = value
        self.note = note
    }
}

public struct JournalEntry: Codable, Sendable, Equatable {
    public let day: String
    public var note: String?
    public var answers: [String: JournalAnswer]
    public init(day: String, note: String? = nil, answers: [String: JournalAnswer] = [:]) {
        self.day = day
        self.note = note
        self.answers = answers
    }
}

public struct BlobChange: Sendable {
    public let namespace: String
    public let id: String
    public let data: Data?
    public init(namespace: String, id: String, data: Data?) {
        self.namespace = namespace
        self.id = id
        self.data = data
    }
}
