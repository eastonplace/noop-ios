import Foundation

/// A snapshot's write time is independent of the last reading from the strap.
public enum BandBattery {
    public static let lifetime: TimeInterval = 2 * 3_600

    public static func reading(_ percent: Int?, measured: Date?, at now: Date) -> Int? {
        guard let percent, (0...100).contains(percent), let measured,
              (0..<lifetime).contains(now.timeIntervalSince(measured)) else { return nil }
        return percent
    }
}

/// One latch for the current discharge or full-charge notification. Persist the
/// latch with the library and strap, independent of calendar days or reconnects.
public struct BatteryCycle: Codable, Sendable, Equatable {
    public enum Band: String, Codable, Sendable {
        case low, critical, full
        public var notice: Notice { self == .full ? .batteryFull : .lowBattery }
    }

    public struct Issue: Codable, Sendable, Equatable {
        public let band: Band
        public let id: UUID
        public var key: String { "battery." + id.uuidString }
    }

    public private(set) var issued: Issue?
    public init() {}

    /// Advance recovery even during quiet hours. A suppressed reading leaves
    /// the next qualifying observation eligible. Unknown charge is not proof.
    public mutating func observe(_ level: Int, charging: Bool?, enabled: Set<Notice>) -> Issue? {
        guard (0...100).contains(level) else { return nil }
        if let previous = issued, previous.band == .full ? level < 100 : level >= 25 {
            issued = nil
        }
        let next: Band
        if level == 100, issued == nil { next = .full }
        else if charging != true, level <= 5, issued?.band != .critical { next = .critical }
        else if charging != true, level <= 15, issued == nil { next = .low }
        else { return nil }
        guard enabled.contains(next.notice) else { return nil }
        let issue = Issue(band: next, id: UUID())
        issued = issue
        return issue
    }

    /// A failed request must not reopen a newer crossing.
    public mutating func retry(_ issue: Issue) {
        if issued == issue { issued = nil }
    }
}
