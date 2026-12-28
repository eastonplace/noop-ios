import Foundation

/// Fixed-size, indexable working storage. Database values are finite, so an internal NaN
/// marks missing data without allocating five separate optional Double discriminators.
@_spi(Scoring) public struct SignalFrame: Sendable {
    var bpm = Double.nan, g = Double.nan, skin = Double.nan, breath = Double.nan, saturation = Double.nan
    var count: Int32 = -2
    var activity: Int16 = -1
    var priority: Int8 = -1
    public internal(set) var offWrist = false

    public var pulse: Double? { bpm.isNaN ? nil : bpm }
    public var motion: Double? { g.isNaN ? nil : g }
    public var temperature: Double? { skin.isNaN ? nil : skin }
    public var respiration: Double? { breath.isNaN ? nil : breath }
    public var oxygen: Double? { saturation.isNaN ? nil : saturation }
    public var counter: Int? { count == -2 ? nil : Int(count) }
    public var activityClass: Int? { activity < 0 ? nil : Int(activity) }
    public var hasVitals: Bool { !skin.isNaN || !breath.isNaN || !saturation.isNaN }
}

@_spi(Scoring) public struct SignalBeat: Sendable {
    public let at: Date
    public let milliseconds: Double
    public let ordinal: Int
}

@_spi(Scoring) public struct SignalBlock: Sendable {
    public let start: Int
    public internal(set) var frames: [SignalFrame]
    public internal(set) var beats: [SignalBeat] = []
    public internal(set) var beatRank = Int.max
    /// Includes valid lower-priority candidates, even when a WHOOP pulse wins
    /// the same second. These flags never change normal scoring precedence.
    public internal(set) var unverifiedPulse = false
    public internal(set) var legacyPulse = false
    // Only a complete daily read may satisfy a different consumer. A stress
    // read lacks motion and vitals, and a workout read lacks beat intervals.
    enum Coverage { case daily, workout, stress }
    let coverage: Coverage
    var firstVector: SIMD3<Double>?
    var lastVector: SIMD3<Double>?
    var counts = [Int](repeating: 0, count: 10)

    /// Recompute the derivative at a cache boundary, including after a late write in the previous hour.
    public func initialMotion(previous: Self?) -> Double? {
        guard let prior = previous, prior.start + prior.frames.count == start,
              let firstVector, let last = prior.lastVector else { return nil }
        return Self.delta(firstVector, last)
    }

    static func delta(_ current: SIMD3<Double>, _ previous: SIMD3<Double>) -> Double? {
        let vector = current - previous
        let value = (vector * vector).sum().squareRoot()
        return value.isFinite ? min(value, 1) : nil
    }
}

struct ProjectionCache {
    let source: String
    let five: Bool
    let version: String?
    var hours = [Int: SignalBlock]()
    var bytes = 0

    mutating func discard(_ hour: Int) {
        guard let old = hours.removeValue(forKey: hour) else { return }
        bytes -= old.cost
    }

    mutating func invalidate(_ bounds: ClosedRange<Date>, for id: String) {
        guard source == id else { return }
        let touched = Int(bounds.lowerBound.unix / 3600)...Int(bounds.upperBound.unix / 3600)
        if touched.lowerBound == touched.upperBound { discard(touched.lowerBound) }
        else {
            for key in hours.keys.filter(touched.contains) { discard(key) }
        }
    }

    mutating func remember(_ block: SignalBlock, at hour: Int) {
        discard(hour)
        let limit = 24 << 20
        guard block.cost <= limit else { return }
        while bytes + block.cost > limit || hours.count >= 68 {
            guard let farthest = hours.keys.max(by: { abs($0-hour) < abs($1-hour) }) else { break }
            discard(farthest)
        }
        bytes += block.cost
        hours[hour] = block
    }
}

private extension SignalBlock {
    var cost: Int {
        frames.capacity * MemoryLayout<SignalFrame>.stride + beats.capacity * MemoryLayout<SignalBeat>.stride
    }
}

extension HealthStore {
    /// Read all aligned streams over exact half-open bounds. Complete UTC hours are reusable
    /// between overlapping calendar days. Partial boundary reads retain subsecond filtering.
    @_spi(Scoring) public func signalBlocks(from: Date, to: Date, for token: SourceToken, isFive: Bool,
                                            daily: Bool, stressOnly: Bool = false) throws -> [SignalBlock] {
        guard !stressOnly || daily else { throw StorageError.invalid("stress needs beat intervals") }
        try window(from, to)
        guard from.unix >= 0, to.unix < 253_402_300_800, to.timeIntervalSince(from) <= 48 * 3600 else {
            throw StorageError.invalid("signal dates")
        }
        guard try currentToken() == token else { throw StorageError.staleSource }
        let version = try db.scalar("PRAGMA main.data_version")
        if projection?.source != token.id || projection?.five != isFive || projection?.version != version {
            projection = ProjectionCache(source: token.id, five: isFive, version: version)
        }
        let coverage: SignalBlock.Coverage = stressOnly ? .stress : daily ? .daily : .workout
        var blocks: [SignalBlock] = []
        var counts = [Int](repeating: 0, count: 10)
        var lower = from.unix
        while lower < to.unix {
            try Task.checkCancellation()
            let hour = Int(lower / 3600)
            let boundary = Double((hour + 1) * 3600)
            let upper = min(to.unix, boundary)
            let cacheable = lower == boundary - 3600 && upper == boundary
            let block: SignalBlock
            if cacheable, let ready = projection?.hours[hour], ready.coverage == .daily || ready.coverage == coverage {
                block = ready
            } else {
                block = try project(lower, upper, token.id, coverage: coverage, five: isFive)
                if cacheable { projection?.remember(block, at: hour) }
            }
            for n in counts.indices where daily || n < 4 {
                counts[n] += block.counts[n]
                let limit = n == 9 ? 750_000 : (daily ? 500_000 : 250_000)
                guard counts[n] < limit else { throw StorageError.invalid("signal density") }
            }
            blocks.append(block)
            lower = upper
        }
        return blocks
    }
}

private extension HealthStore {
    static let dailyKinds: [SampleKind] = [
        .heartRate,.worn,.gravity,.motion,.skinTemperature,.respiration,.spo2,.stepCounter,.activityClass,.rr
    ]

    func signalRows(_ kind: SampleKind, _ from: Double, _ to: Double, _ source: String) throws -> Rows {
        var sql = """
            SELECT ts,value,second,third,ordinal,transport,suspect,1 AS nativeRow
            FROM sample WHERE source=?1 AND kind=?2 AND ts>=?3 AND ts<?4
            """
        if kind == .worn { sql += " AND value=0" }
        if legacy != nil, let (table, columns) = kind.v62 {
            sql += " UNION ALL SELECT ts,\(columns) FROM legacy.\(table) WHERE deviceId=?1 AND ts>=?3 AND ts<?4"
        }
        return try db.rows(sql + " ORDER BY 1,5,6",
                           [.text(source),.integer(Int64(kind.rawValue)),.number(from),.number(to)])
    }

    func project(_ from: Double, _ to: Double, _ source: String, coverage: SignalBlock.Coverage,
                 five: Bool) throws -> SignalBlock {
        let first = Int(from)
        let count = Int(ceil(to)) - first
        var block = SignalBlock(start: first, frames: Array(repeating: SignalFrame(), count: count), coverage: coverage)
        for i in 0..<(coverage == .workout ? 4 : 10) {
            let kind = Self.dailyKinds[i]
            if coverage == .stress && kind != .heartRate && kind != .worn && kind != .rr { continue }
            if kind == .rr {
                let lower = five ? from : floor(from / 3600) * 3600
                let upper = five ? to : ceil(to / 3600) * 3600
                let rows = try signalRows(kind, lower, upper, source)
                try block.readBeats(rows, lower: from, upper: to, five: five)
                continue
            }
            let rows = try signalRows(kind, from, to, source)
            var previous = -2
            var last = SIMD3<Double>(repeating: 0)
            var read = 0
            while try rows.next() {
                read += 1
                if read.isMultiple(of: 2048) { try Task.checkCancellation() }
                guard read < 500_000 else { throw StorageError.invalid("sample window") }
                let ts = rows.requiredNumber(0)
                let value = rows.requiredNumber(1)
                guard rows.int(6) != 1, ts >= from, ts < to, value.isFinite else { continue }
                let offset = Int(ts) - first
                switch kind {
                case .heartRate:
                    guard (30...240).contains(value), let transport = rows.string(5) else { continue }
                    let priority: Int8
                    switch transport {
                    case "historical": priority = 3
                    case "realtime": priority = 2
                    case "standard", "raw": priority = 1
                    case "whoop4_historical", "whoop5_historical":
                        priority = 3
                        if five != (transport == "whoop5_historical") { block.unverifiedPulse = true }
                    case "whoop4_realtime", "whoop4_standard_2a37":
                        priority = transport == "whoop4_realtime" ? 2 : 1
                        if five { block.unverifiedPulse = true }
                    case "whoop5_realtime", "whoop5_standard_2a37":
                        priority = 1
                        if !five { block.unverifiedPulse = true }
                    case "legacy":
                        priority = 1
                        // The v62 hrSample projection reserves column 7 as NULL.
                        // A native row cannot prove its origin with a label alone.
                        if rows.empty(7) { block.legacyPulse = true }
                        else { block.unverifiedPulse = true }
                    default:
                        priority = transport == "healthKit" ? 0 : 1
                        block.unverifiedPulse = true
                    }
                    if priority >= block.frames[offset].priority {
                        block.frames[offset].priority = priority
                        block.frames[offset].bpm = value
                    }
                case .worn:
                    if value == 0 { block.frames[offset].offWrist = true }
                case .gravity:
                    guard let y = rows.number(2), let z = rows.number(3) else { continue }
                    let vector = SIMD3(value, y, z)
                    if offset == 0 && previous < 0 { block.firstVector = vector }
                    if offset == count - 1 { block.lastVector = vector }
                    if previous == offset - 1, let motion = SignalBlock.delta(vector, last) {
                        block.frames[offset].g = motion
                    }
                    previous = offset
                    last = vector
                case .motion: block.frames[offset].g = min(1, max(0, value))
                case .skinTemperature: block.frames[offset].skin = value
                case .respiration: block.frames[offset].breath = value
                case .spo2: block.frames[offset].saturation = value
                case .stepCounter:
                    if (0...65_535).contains(value) {
                        let old = block.frames[offset].count
                        block.frames[offset].count = old == -2 || old == Int32(value) ? Int32(value) : -1
                    }
                case .activityClass:
                    if (0...255).contains(value) { block.frames[offset].activity = Int16(value) }
                default: break
                }
            }
            block.counts[i] = read
        }
        if block.counts.allSatisfy({ $0 == 0 }) { block.frames = [] }
        return block
    }
}

private extension SignalBlock {
    /// Keep the best transport observed in this scope. Only duplicates with identical time,
    /// ordinal AND value collapse. Distinct beats in one second always remain in wire order.
    mutating func readBeats(_ rows: Rows, lower: Double, upper: Double, five: Bool) throws {
        var read = 0
        var repeated = Set<Double>()
        while try rows.next() {
            read += 1
            if read.isMultiple(of: 2048) { try Task.checkCancellation() }
            guard read < 750_000 else { throw StorageError.invalid("RR window too wide") }
            guard rows.int(6) != 1, let transport = rows.string(5),
                  let rank = rrRank(transport, five: five), rank <= beatRank else { continue }
            if rank < beatRank {
                beatRank = rank
                beats.removeAll(keepingCapacity: true)
                repeated.removeAll(keepingCapacity: true)
            }
            let stamp = rows.requiredNumber(0)
            let value = rows.requiredNumber(1)
            guard stamp >= lower, stamp < upper, value.isFinite else { continue }
            let date = Date(timeIntervalSince1970: stamp)
            let ordinal = Int(rows.int(4))
            if let last = beats.last, last.at == date, last.ordinal == ordinal {
                if last.milliseconds == value { continue }
                if repeated.isEmpty { repeated.insert(last.milliseconds) }
                if !repeated.insert(value).inserted { continue }
            } else if !repeated.isEmpty {
                repeated.removeAll(keepingCapacity: true)
            }
            beats.append(.init(at: date, milliseconds: value, ordinal: ordinal))
        }
        counts[9] = read
    }
}
