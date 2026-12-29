#if targetEnvironment(simulator)
import Foundation

/// Synthetic Central Park drive loop. The clock drives both the fixes and the
/// pulse stream, so pausing freezes the runner's position as well as the timer.
public enum ExampleRun {
    public static let duration = 2_472
    public static let inProgress = 1_524
    private static let splits: [(second: Double, meters: Double, bpm: Double, altitude: Double)] = [
        (0, 0, 86, 23), (80, 179, 115, 22), (240, 583, 134, 19), (465, 1190, 141, 25),
        (650, 1720, 151, 31), (805, 2185, 161, 37), (970, 2630, 148, 32),
        (1190, 3240, 158, 36), (1350, 3720, 167, 33), (1470, 4045, 150, 27),
        (1720, 4760, 159, 34), (1920, 5350, 165, 38), (2080, 5780, 153, 33),
        (2230, 6240, 173, 39), (2330, 6560, 178, 36), (2472, 6888, 137, 29)
    ]

    // Round the bends before measuring arc length. The same haversine
    // calculation as the recorder keeps the rendered speed and pace in sync.
    private static let course: [(meters: Double, point: TrainingPoint)] = {
        typealias Fix = (Double, Double)
        var bends: [Fix] = [
            (40.76920,-73.97945), (40.76823,-73.97852), (40.76756,-73.97684),
            (40.76752,-73.97543), (40.76828,-73.97334), (40.76942,-73.97258),
            (40.76994,-73.97165), (40.77092,-73.97100), (40.77163,-73.97119),
            (40.77222,-73.97092), (40.77348,-73.96905), (40.77422,-73.96885),
            (40.77533,-73.96699), (40.77647,-73.96639), (40.77730,-73.96524),
            (40.77843,-73.96503), (40.77957,-73.96422), (40.78025,-73.96429),
            (40.78161,-73.96301), (40.78237,-73.96182), (40.78388,-73.96068),
            (40.78436,-73.95987), (40.78568,-73.95925), (40.78680,-73.95892),
            (40.78828,-73.95746), (40.78957,-73.95697), (40.79048,-73.95550),
            (40.79178,-73.95471), (40.79319,-73.95349), (40.79363,-73.95427),
            (40.79413,-73.95651), (40.79499,-73.95800), (40.79428,-73.95937),
            (40.79285,-73.96060), (40.79211,-73.96177), (40.79085,-73.96269),
            (40.79004,-73.96389), (40.78868,-73.96457), (40.78756,-73.96617),
            (40.78639,-73.96692), (40.78491,-73.96725), (40.78336,-73.96892),
            (40.78180,-73.96935), (40.78032,-73.97073), (40.77898,-73.97129),
            (40.77761,-73.97314), (40.77687,-73.97314), (40.77567,-73.97400),
            (40.77492,-73.97563), (40.77340,-73.97610), (40.77240,-73.97747),
            (40.77099,-73.97786), (40.76991,-73.97948)
        ]
        for _ in 0..<3 {
            bends = zip(bends, bends.dropFirst() + bends.prefix(1)).flatMap { a, b -> [Fix] in
                [0.25, 0.75].map { (a.0 + (b.0 - a.0) * $0, a.1 + (b.1 - a.1) * $0) }
            }
        }
        var path: [(Double, TrainingPoint)] = []
        var meters = 0.0
        for (lat, lon) in bends + bends.prefix(1) {
            let point = TrainingPoint(date: .distantPast, latitude: lat, longitude: lon, accuracy: 4)
            if let previous = path.last { meters += TrainingTrack.distance(previous.1, point) }
            path.append((meters, point))
        }
        return path
    }()

    private static func reading(_ t: Double) -> (meters: Double, bpm: Int, altitude: Double) {
        let i = splits.firstIndex { $0.second > t } ?? (splits.count - 1)
        let a = splits[max(0, i - 1)], b = splits[i]
        let u = (t - a.second) / (b.second - a.second)
        let meters = a.meters + (b.meters - a.meters) * u + 1.4 * sin(t / 26) + 0.6 * sin(t / 7)
        let bpm = a.bpm + (b.bpm - a.bpm) * min(1, u) + 3 * sin(t / 29) + 2 * cos(t / 11) + sin(t / 3)
        let altitude = a.altitude + (b.altitude - a.altitude) * min(1, u) + 1.2 * sin(t / 57)
        return (meters, Int(bpm.rounded()), altitude)
    }

    private static func fix(at date: Date, elapsed: Double) -> TrainingPoint {
        let sample = reading(elapsed)
        let meters = sample.meters.truncatingRemainder(dividingBy: course.last?.meters ?? 1)
        let i = course.firstIndex { $0.meters > meters } ?? (course.count - 1)
        let a = course[i - 1], b = course[i]
        let u = (meters - a.meters) / (b.meters - a.meters)
        return TrainingPoint(
            date: date, latitude: a.point.latitude + (b.point.latitude - a.point.latitude) * u,
            longitude: a.point.longitude + (b.point.longitude - a.point.longitude) * u,
            altitude: sample.altitude, accuracy: 5 + sin(elapsed / 24), verticalAccuracy: 4)
    }

    public static func pulses(start: Date, seconds: Int) -> [TrainingPulse] {
        stride(from: 0, through: seconds, by: 2).map {
            TrainingPulse(date: start.addingTimeInterval(Double($0)), bpm: reading(Double($0)).bpm, segment: 0)
        }
    }

    static func populate(_ session: inout TrainingSession, pulses: [TrainingPulse]) {
        session.title = "Morning run"
        for pulse in pulses {
            let elapsed = pulse.date.timeIntervalSince(session.start)
            _ = session.track.accept(fix(at: pulse.date, elapsed: elapsed), sport: session.sport)
            _ = session.heart.add(bpm: pulse.bpm, at: pulse.date, maxHR: session.maxHR, restingHR: 52)
        }
    }

    /// Use the same sample course for shorter and longer simulator runs.
    public static func section(start: Date, offset: Int, seconds: Int) throws -> TrainingRecord {
        precondition(offset >= 0 && seconds > 0 && offset + seconds <= duration)
        var run = TrainingSession(sport: "Running", now: start, maximum: 191, gps: true)
        run.title = "Park run"
        for t in stride(from: 0, through: seconds, by: 2) {
            let date = start.addingTimeInterval(Double(t))
            let elapsed = Double(offset + t)
            _ = run.track.accept(fix(at: date, elapsed: elapsed), sport: run.sport)
            _ = run.heart.add(bpm: reading(elapsed).bpm, at: date, maxHR: run.maxHR, restingHR: 52)
        }
        run.apply(.pause, at: start.addingTimeInterval(Double(seconds)))
        return try run.record(route: run.track.tail)
    }

    public static func completed(start: Date, pulses: [TrainingPulse]) throws -> TrainingRecord {
        var run = TrainingSession(sport: "Running", now: start, maximum: 191, gps: true)
        populate(&run, pulses: pulses)
        run.apply(.pause, at: start.addingTimeInterval(Double(duration)))
        return try run.record(route: run.track.tail)
    }

    @MainActor public static func start(on model: TrainingModel, at date: Date, pulses: [TrainingPulse]) async throws -> UUID {
        guard model.simulateOutdoorRun, model.canRefreshHistory else { throw TrainingProblem.collision }
        await model.start(TrainingLaunch(), at: date)
        guard let current = model.session, current.start == date else { throw TrainingProblem.stale }
        model.changeSession { populate(&$0, pulses: pulses) }
        await model.flush()
        guard model.session?.id == current.id, model.checkpointMessage == nil else { throw TrainingProblem.stale }
        return current.id
    }

    @MainActor
    public static func play(on model: TrainingModel, id: UUID,
                            save: @escaping @Sendable (TrainingPulse) async throws -> Void) {
        guard model.simulateOutdoorRun else { return }
        let source = model.configurationID
        Task { [weak model] in
            while model?.configurationID == source, model?.session?.id == id, model?.session?.ending == false {
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                guard let model, model.configurationID == source, let run = model.session,
                      run.id == id, !run.ending else { return }
                guard !run.paused, !model.busy else { continue }
                let date = Date()
                let elapsed = run.elapsed(at: date)
                let bpm = reading(elapsed).bpm
                model.ingest(point: fix(at: date, elapsed: elapsed), now: date)
                model.ingest(bpm: bpm, at: date)
                do { try await save(TrainingPulse(date: date, bpm: bpm, segment: run.heart.segment)) }
                catch {
                    if model.configurationID == source { model.report(error) }
                    return
                }
            }
        }
    }
}
#endif
