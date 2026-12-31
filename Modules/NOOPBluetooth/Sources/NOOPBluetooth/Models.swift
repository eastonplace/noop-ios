import Foundation

public enum StrapFamily: String, Codable, Sendable, CaseIterable {
    case whoop4, whoop5
    public var title: String { self == .whoop4 ? "WHOOP 4.0" : "WHOOP 5.0 / MG" }
}

public struct StrapDevice: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let name: String
    public let family: StrapFamily
    public let rssi: Int?
}

public enum StrapStatus: Sendable, Equatable {
    case idle, scanning, connecting(UUID), verifying(StrapDevice)
    case ready(StrapDevice), syncing(StrapDevice), reconnecting(UUID)
    case unavailable(String)
}

public enum StrapAlarm: Sendable, Equatable {
    case pending(Date?), confirmed(Date?), fired(Date), unverified
}

/// Totals for distinct committed END tokens in one attempt. A later attempt
/// can replay overlapping readings. No exact total is available on the wire.
public struct StrapSyncProgress: Sendable, Equatable {
    public let deviceID: UUID
    public let transferID: UUID
    public let blocks: Int
    public let samples: Int
    public let latestSample: Date?
}

/// Only emitted for an actual history attempt. A dropped link while idle,
/// a failed alarm or a battery warning is not evidence of a failed sync.
public enum StrapSyncFailure: Sendable, Equatable {
    case interrupted, stalled, saveFailed, incomplete(String)

    public var message: String {
        switch self {
        case .interrupted: "Sync interrupted. Keep your WHOOP nearby and try again."
        case .stalled: "Sync paused. Keep your WHOOP nearby and try again."
        case .saveFailed: "Couldn’t save WHOOP history. Check iPhone storage and try again."
        case .incomplete(let reason): reason
        }
    }
}

/// The level, charging status and observation time travel together
/// through asynchronous delivery. Link identity stays in memory only.
public struct StrapBattery: Sendable, Equatable {
    public let deviceID: UUID
    public let level: Int
    public let charging: Bool?
    public let observedAt: Date
    let link: UUID?

    /// A detached observation for previews and tests cannot represent a live connection.
    public init(deviceID: UUID, level: Int, charging: Bool?, observedAt: Date) {
        self.deviceID = deviceID
        self.level = level
        self.charging = charging
        self.observedAt = observedAt
        link = nil
    }

    @MainActor init(_ connection: Connection, level: Int, observedAt: Date) {
        deviceID = connection.id
        self.level = level
        charging = connection.charging
        self.observedAt = observedAt
        link = connection.link
    }
}

public enum StrapEvent: Sendable, Equatable {
    case status(StrapStatus)
    case discovered(StrapDevice)
    case sample(StrapSample)
    case battery(StrapBattery)
    /// Read the current link's power snapshot. Never persist an accessory
    /// event as a new strap percentage or carry a queued value across links.
    case powerChanged
    case alarm(UUID, StrapAlarm)
    case tap(UUID, Date)
    case issue(String)
    case syncFailed(UUID, StrapSyncFailure)
    case synced(UUID, Date)
}

/// Sensor provenance is part of the sample. Never coalesce across devices or transports.
public struct StrapSample: Sendable, Equatable, Codable {
    public enum Transport: String, Sendable, Codable {
        case standard, realtime, historical, raw, event
    }
    public let deviceID: UUID
    public let family: StrapFamily
    public let transport: Transport
    public let date: Date
    public internal(set) var bpm: Int?
    public internal(set) var rr: [Int] = []   // milliseconds in wire order
    public internal(set) var skinTemperature: Double? // °C, only when calibrated
    public internal(set) var skinTemperatureRaw: Int?
    public internal(set) var respiratoryRate: Double?
    public internal(set) var respirationRaw: Int?
    public internal(set) var spo2: Double?
    public internal(set) var red: Int?
    public internal(set) var infrared: Int?
    public internal(set) var motion: Double? // gravity-removed acceleration (g)
    public internal(set) var gravity: SIMD3<Double>?
    public internal(set) var stepCounter: Int? // cumulative unsigned 16-bit
    public internal(set) var activityClass: Int?
    public internal(set) var sleepState: Int?
    public internal(set) var worn: Bool?
    public internal(set) var recordIndex: UInt32?
    public internal(set) var layout: UInt8?

    /// WHOOP 5 can send 500 ms placeholders even when the pulse is below 100.
    public func suspectBeat(_ milliseconds: Int) -> Bool {
        family == .whoop5 && milliseconds == 500 &&
            (transport == .historical || transport == .standard) &&
            bpm.map { (1..<100).contains($0) } == true
    }

    public init(deviceID: UUID, family: StrapFamily, transport: Transport, date: Date) {
        self.deviceID = deviceID
        self.family = family
        self.transport = transport
        self.date = date
    }
}

/// A history batch MUST be committed in one durable, idempotent write before the
/// commit callback returns. Throw to withhold acknowledgement. Frames include
/// unmapped layouts and metadata. The cursor alone is not globally unique.
public struct StrapBatch: Sendable, Equatable {
    public let deviceID: UUID
    public let family: StrapFamily
    public let samples: [StrapSample]
    public let frames: [Data]
    public let historical: Bool
    public let endToken: Data?
    public let endTimestamp: UInt32?
    public var cursor: UInt32? {
        endToken?.prefix(4).enumerated().reduce(0) { $0 | UInt32($1.element) << ($1.offset * 8) }
    }
}

public typealias StrapCommit = @Sendable (StrapBatch) async throws -> Void
