import Foundation
import NOOPLogic
import NOOPMetrics

/// A reading from the treadmill console. Keep blank distinct from a measured zero.
struct TreadmillDistance: Sendable {
    let meters: Double

    init?(_ input: String, metric: Bool, locale: Locale) {
        guard input.utf8.count <= 48 else { return nil }
        let separator = locale.decimalSeparator ?? "."
        var digits = ""
        for character in input.trimmingCharacters(in: .whitespacesAndNewlines) {
            if String(character) == separator {
                digits.append(".")
            } else if character.unicodeScalars.allSatisfy(CharacterSet.decimalDigits.contains),
                      let digit = character.wholeNumberValue {
                digits += String(digit)
            } else { return nil }
        }
        guard let value = Double(digits), !digits.hasSuffix(".") else { return nil }
        let meters = value * Units(metric: metric).unitMeters
        guard (1...1_000_000).contains(meters) else { return nil }
        self.meters = meters
    }
}

public enum Sports {
    static let treadmillRun = "Treadmill run"
    static let outdoor = [
        "Running", "Walking", "Cycling", "Hiking", "Rowing", "Open-water swim", "Skiing", "Snowboarding",
    ]
    static let indoor = [
        "Strength", "Bodybuilding", "Weightlifting", "HIIT", treadmillRun, "Treadmill walk", "Indoor cycle",
        "Pool swim", "Row machine", "Elliptical", "Yoga", "Pilates", "Boxing", "Basketball", "Soccer", "Baseball",
        "Badminton", "Tennis", "Squash", "Racquetball", "Table tennis", "Volleyball", "Martial arts", "Dancing", "Golf",
        "Climbing", "Stretching", "Padel", "Pickleball", "Bowling", "Other",
    ]
    static var all: [String] { outdoor + indoor }

    public static func symbol(_ sport: String) -> String {
        switch sport {
        case "Running", treadmillRun: "figure.run"
        case "Walking", "Treadmill walk": "figure.walk"
        case "Cycling", "Indoor cycle": "figure.outdoor.cycle"
        case "Hiking": "figure.hiking"
        case "Rowing", "Row machine": "figure.rower"
        case "Pool swim", "Open-water swim": "figure.pool.swim"
        case "Skiing": "figure.skiing.downhill"
        case "Snowboarding": "figure.snowboarding"
        case "Strength", "Bodybuilding", "Weightlifting", "Lift": "dumbbell.fill"
        case "Yoga": "figure.yoga"
        case "HIIT", "Intervals": "timer"
        case "Basketball", "Baseball", "Soccer", "Tennis", "Golf": "figure." + sport.lowercased()
        default: "figure.mixed.cardio"
        }
    }
}

/// Pauses end a segment. A gap, restart or lost fix starts another one.
/// Distance is added only after both speed and acceleration checks pass.
struct TrainingTrack: Codable, Sendable {
    var meters = 0.0
    var segment = 0
    var last: TrainingPoint?
    var velocity: Double?
    var previousAccuracy: Double?
    var previousSeconds: Double?
    // Only the tail lives in the frequently replaced checkpoint. Sealed blocks are immutable.
    static let blockSize = 256
    var blocks = 0
    var tail: [TrainingPoint] = []

    mutating func cut() {
        if last != nil { segment += 1 }
        last = nil
        velocity = nil
        previousAccuracy = nil
        previousSeconds = nil
    }

    static func distance(_ from: TrainingPoint, _ to: TrainingPoint) -> Double {
        let toRad = Double.pi / 180
        let a = sin((to.latitude - from.latitude) * toRad / 2)
        let b = sin((to.longitude - from.longitude) * toRad / 2)
        let h = a * a + cos(from.latitude * toRad) * cos(to.latitude * toRad) * b * b
        return 12_742_000 * asin(sqrt(min(1, max(0, h))))
    }

    mutating func accept(_ fix: TrainingPoint, sport: String) -> Bool {
        guard (-90...90).contains(fix.latitude), (-180...180).contains(fix.longitude),
            (0...50).contains(fix.accuracy), fix.date.timeIntervalSinceReferenceDate.isFinite
        else { return false }
        if let previous = last {
            let duration = fix.date.timeIntervalSince(previous.date)
            guard duration >= 1 else { return false }
            if duration > 120 {
                cut()
            } else {
                let distance = Self.distance(previous, fix)
                guard distance >= 1 else { return false }
                let speed = distance / duration
                let error = (previous.accuracy + fix.accuracy) / duration
                let bounds: (Double, Double) =
                    switch sport {
                    case "Cycling": (30, 8)
                    case "Skiing", "Snowboarding": (40, 12)
                    default: (12, 6)
                    }
                guard speed <= bounds.0 else { return false }
                if let velocity, let previousAccuracy, let previousSeconds {
                    let acceleration =
                        max(0, abs(velocity - speed) - error - previousAccuracy) * 2 / (duration + previousSeconds)
                    guard acceleration <= bounds.1 else { return false }
                }
                velocity = speed
                previousAccuracy = error
                previousSeconds = duration
                meters += distance
            }
        }
        let vertical = fix.verticalAccuracy.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let altitude = fix.altitude.flatMap { $0.isFinite && vertical != nil ? $0 : nil }
        let point = TrainingPoint(
            date: fix.date, latitude: fix.latitude, longitude: fix.longitude,
            altitude: altitude, segment: segment, accuracy: fix.accuracy, verticalAccuracy: vertical)
        last = point
        tail.append(point)
        return true
    }
}

struct TrainingHeart: Codable, Sendable {
    var meter: ActivityMeter?
    var previous: TrainingPulse?
    var zoneTimes = Array(repeating: 0.0, count: 6)
    var graph: [TrainingPulse] = []
    var total = 0, count = 0, peak = 0, segment = 0
    var average: Int? { count == 0 ? nil : Int((Double(total) / Double(count)).rounded()) }

    static func zone(_ bpm: Int, maxHR: Int) -> Int {
        min(5, max(0, bpm * 10 / max(1, maxHR) - 4))
    }

    mutating func cut() {
        meter?.pause()
        if previous != nil { segment += 1 }
        previous = nil
    }

    mutating func add(bpm: Int, at date: Date, maxHR: Int, restingHR: Double? = nil) -> Bool {
        guard (20...250).contains(bpm), date.timeIntervalSinceReferenceDate.isFinite else { return false }
        if let previous {
            let delta = date.timeIntervalSince(previous.date)
            guard delta > 0 else { return false }
            if delta <= 8 {
                zoneTimes[Self.zone(previous.bpm, maxHR: maxHR)] += delta
            } else {
                cut()
            }
        }
        if meter == nil {
            meter = ActivityMeter(
                maximumHR: Double(maxHR), restingHR: AthleteProfile(restingHR: restingHR).effectiveRestingHR)
        }
        meter?.append(at: date, bpm: Double(bpm), workout: true)
        let sample = TrainingPulse(date: date, bpm: bpm, segment: segment)
        if previous == nil || date.timeIntervalSince(graph.last?.date ?? .distantPast) >= 10 {
            graph.append(sample)
        }
        previous = sample
        total += bpm
        count += 1
        peak = max(peak, bpm)
        return true
    }

    func fresh(at date: Date) -> TrainingPulse? {
        guard let previous, (0...LiveStatus.workoutPulseLifetime).contains(date.timeIntervalSince(previous.date)) else {
            return nil
        }
        return previous
    }
}

struct TrainingSession: Codable, Identifiable, Sendable {
    var id = UUID()
    var title: String
    var sport: String
    var start: Date
    var currentStart: Date?
    var periods: [DateInterval] = []
    var activeSeconds = 0.0
    var maxHR: Int
    var gps = false
    var interval: TrainingInterval?
    var track = TrainingTrack()
    var heart = TrainingHeart()
    var laps: [Double] = []
    var routine: Routine? { didSet { refreshLiftDetail() } }
    var planID: UUID?
    var sets: [TrainingSet] = [] { didSet { refreshLiftDetail() } }
    var completedMoves: Set<UUID> = []
    var selected: UUID? { didSet { refreshLiftDetail() } }
    // Rebuild on discrete edits and restoration, never per pulse or timer tick.
    // Optional so checkpoints from earlier versions still decode.
    private var liftDetail: String?
    var restUntil: Date?
    var frozenRest: Double?
    var restDuration = 0
    var ending = false
    var effort: Int?
    var note = ""
    var isManual = false
    var legacyReviewID: UUID?
    var savedAt: Date?
    var interruptedReview: Bool?
    // Restoration cuts both live streams. A later checkpoint still needs the
    // last observed instant if the app closes again before either reconnects.
    private var recoveryEvidence: Date?

    /// A draft left untouched for a full day opens for review, without counting
    /// unattended time or starting the radio. An intentional pause stays frozen.
    mutating func recoverAfterInterruption(now: Date) {
        // Older checkpoints could have opted into GPS for an indoor run.
        if sport == Sports.treadmillRun { gps = false }
        refreshLiftDetail()
        expireRest(at: now)
        guard !ending, !isManual, interruptedReview != true else { return }
        let anchor = currentStart ?? stoppedAt
        let lastSet = sets.lazy.map(\.completedAt).filter { $0 <= now }.max()
        // Splits are cumulative active time. Only a lap in the open period
        // extends the evidence, even if GPS and heart rate were both off.
        let lastLap = currentStart.flatMap { start -> Date? in
            guard let lap = laps.last, lap.isFinite, lap > activeSeconds else { return nil }
            return start.addingTimeInterval(lap - activeSeconds)
        }
        let evidence =
            [anchor, recoveryEvidence, lastLap, lastSet, heart.previous?.date, track.last?.date,
             heart.graph.last?.date, track.tail.last?.date]
            .compactMap { $0 }.filter { $0 <= now }.max() ?? anchor
        if !paused { recoveryEvidence = evidence }
        guard now.timeIntervalSince(max(evidence, savedAt ?? .distantPast)) > 86_400 else { return }
        if !paused {
            guard apply(.pause, at: evidence) else { return }
            frozenRest = nil
        }
        interruptedReview = true
    }
    // Optional for earlier checkpoints. Each accepted action or new set invalidates old controls.
    private var controlID: UUID? = UUID()

    func controlToken(at now: Date) -> String {
        let phase = paused ? "paused" : (restUntil ?? .distantPast) > now ? "rest" : "active"
        return phase + "." + (controlID ?? id).uuidString
    }

    var paused: Bool { currentStart == nil }
    var acceptsTreadmillDistance: Bool {
        sport == Sports.treadmillRun && paused && !ending && !isManual && !isLift && legacyReviewID == nil
    }
    var isLift: Bool { routine != nil }
    var currentItem: Prescription? { routine?.items.first { $0.id == selected } }
    var stoppedAt: Date { periods.last?.end ?? start }
    var completedSets: Int { sets.lazy.filter { !$0.isWarmup }.count }

    init(
        id: UUID = UUID(), sport: String, now: Date, maximum: Int, gps: Bool = false,
        interval: TrainingInterval? = nil, routine: Routine? = nil, planID: UUID? = nil
    ) {
        self.id = id
        self.sport = sport
        title = routine?.name ?? sport
        start = now
        currentStart = now
        maxHR = maximum
        self.gps = gps && sport != Sports.treadmillRun
        self.interval = interval
        self.routine = routine
        selected = routine?.items.first?.id
        self.planID = planID
        refreshLiftDetail()
    }

    private mutating func refreshLiftDetail() {
        guard let item = currentItem else {
            liftDetail = nil
            return
        }
        let count = sets.lazy.filter { !$0.isWarmup && $0.exerciseID == item.id }.count
        let planned = max(1, item.sets)
        let progress = count < planned
            ? "Set \(count + 1) of \(planned)"
            : "\(count) \(count == 1 ? "set" : "sets") done"
        liftDetail = "\(item.move.name) · \(progress)"
    }

    mutating func expireRest(at date: Date) {
        guard let restUntil, restUntil <= date else { return }
        self.restUntil = nil
        restDuration = 0
    }

    func elapsed(at now: Date) -> Double {
        activeSeconds + (currentStart.map { max(0, now.timeIntervalSince($0)) } ?? 0)
    }

    @discardableResult
    mutating func apply(_ command: TrainingCommand, at date: Date) -> Bool {
        guard !ending, date.timeIntervalSinceReferenceDate.isFinite,
            date >= (currentStart ?? stoppedAt)
        else { return false }
        switch command {
        case .pause:
            guard let currentStart, date >= currentStart else { return false }
            activeSeconds += date.timeIntervalSince(currentStart)
            periods.append(DateInterval(start: currentStart, end: date))
            self.currentStart = nil
            if let until = restUntil, until > date { frozenRest = until.timeIntervalSince(date) }
            restUntil = nil
            track.cut()
            heart.cut()
        case .resume:
            guard paused, date >= stoppedAt else { return false }
            currentStart = date
            interruptedReview = nil
            if let frozenRest { restUntil = date.addingTimeInterval(frozenRest) }
            frozenRest = nil
        case .addRest:
            guard isLift, !paused, let restUntil, restUntil > date, restUntil.timeIntervalSince(date) <= 3585 else {
                return false
            }
            self.restUntil = restUntil.addingTimeInterval(15)
            restDuration += 15
        case .skipRest:
            guard isLift, !paused, let restUntil, restUntil > date else { return false }
            self.restUntil = nil
        }
        controlID = UUID()
        return true
    }

    @discardableResult
    mutating func add(_ set: TrainingSet, at now: Date) -> Bool {
        guard !paused, !ending, set.valid, let item = currentItem, item.id == set.exerciseID,
            !sets.contains(where: { $0.id == set.id })
        else { return false }
        controlID = UUID()
        sets.append(set)
        if !set.isWarmup {
            let counts = workingCounts
            if counts[item.id, default: 0] >= item.sets { completedMoves.insert(item.id) }
            let next = nextMovement(after: item, counts: counts)
            if let target = next.item, next.inGroup || completedMoves.contains(item.id) {
                selected = target.id
            }
            if next.continuesRound {
                restUntil = nil
                restDuration = 0
                return true
            }
        }
        restDuration = set.isWarmup ? min(item.restSeconds, 60) : item.restSeconds
        restUntil = restDuration > 0 ? now.addingTimeInterval(Double(restDuration)) : nil
        return true
    }

    private var workingCounts: [UUID: Int] {
        sets.reduce(into: [:]) { counts, entry in
            if !entry.isWarmup { counts[entry.exerciseID, default: 0] += 1 }
        }
    }

    /// Prefer a lagging superset member over unrelated earlier exercises. The
    /// switch shortcut and automatic focus share this order, including circuits.
    private func nextMovement(after item: Prescription, counts: [UUID: Int])
        -> (item: Prescription?, inGroup: Bool, continuesRound: Bool)
    {
        let others = (routine?.items ?? []).filter { !completedMoves.contains($0.id) && $0.id != item.id }
        if let group = item.superset {
            let peers = others.filter { $0.superset == group }
            let count = counts[item.id, default: 0]
            if let due = peers.first(where: { counts[$0.id, default: 0] < count }) {
                return (due, true, true)
            }
            if let next = peers.first { return (next, true, false) }
        }
        return (others.first, false, false)
    }

    func switchTarget(after item: Prescription) -> Prescription? {
        // Preview the move after the pending working set, including a
        // third exercise still due in this round.
        guard item.superset != nil else { return nextMovement(after: item, counts: [:]).item }
        var projected = workingCounts
        projected[item.id, default: 0] += 1
        return nextMovement(after: item, counts: projected).item
    }

    mutating func edit(_ id: UUID, replacing replacement: TrainingSet?, focus: Bool = true) {
        guard !ending, let index = sets.firstIndex(where: { $0.id == id }) else { return }
        let previous = sets[index]
        if let replacement {
            guard replacement.valid, replacement.id == id, replacement.exerciseID == previous.exerciseID else { return }
            sets[index] = replacement
        } else {
            if sets.last?.id == id {
                controlID = UUID()
                restUntil = nil
                frozenRest = nil
            }
            sets.remove(at: index)
        }
        let count = sets.lazy.filter { !$0.isWarmup && $0.exerciseID == previous.exerciseID }.count
        if let item = routine?.items.first(where: { $0.id == previous.exerciseID }) {
            if count < item.sets { completedMoves.remove(item.id) } else { completedMoves.insert(item.id) }
            if focus { selected = item.id }
        }
    }

    func live(at now: Date) -> TrainingLive {
        let sample = heart.fresh(at: now)
        let elapsed = elapsed(at: now)
        let detail: String
        if let liftDetail {
            detail = liftDetail
        } else if let interval {
            if let phase = interval.phase(at: elapsed) {
                detail = "\(phase.title) · \(phase.round)/\(interval.rounds)"
            } else {
                detail = "Intervals complete"
            }
        } else {
            detail = paused ? "Paused" : sport
        }
        return TrainingLive(
            id: id, title: title, isLift: isLift, startedAt: start, elapsed: elapsed, paused: paused,
            bpm: sample?.bpm, restUntil: paused ? nil : restUntil.flatMap { $0 > now ? $0 : nil },
            detail: detail, meters: track.meters, asOf: now, heartRateAt: sample?.date,
            controlToken: controlToken(at: now))
    }

    func record(route: [TrainingPoint]) throws -> TrainingRecord {
        guard paused, stoppedAt > start, activeSeconds > 0, !isLift || !sets.isEmpty else {
            throw TrainingProblem.invalid
        }
        var result = TrainingRecord(
            id: id, title: title, sport: sport, start: start, end: stoppedAt,
            seconds: activeSeconds, meters: track.meters, averageBPM: heart.average,
            maxBPM: heart.count > 0 ? heart.peak : nil, note: note, isLift: isLift)
        if legacyReviewID != nil { result.reviewedLegacyWorkout = true }
        if !isManual, legacyReviewID == nil, !isLift {
            result.recordedByNOOP = true
            if (80...245).contains(maxHR) { result.zoneMaximumBPM = maxHR }
        }
        result.sets = sets
        result.route = route
        result.zoneTimes = heart.zoneTimes
        result.heartRate = heart.graph
        result.workingPeriods = periods
        result.routineID = routine?.id
        result.interval = interval
        result.laps = laps
        result.effort = effort
        return result
    }
}
