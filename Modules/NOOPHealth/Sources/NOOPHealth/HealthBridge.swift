import Foundation
import Observation
import NOOPLogic
import NOOPPipeline
import NOOPStorage
import NOOPTraining

@Observable @MainActor
public final class HealthBridge {
    let session: SourceSession
    private let scope: HealthScope
    let port: any HealthPort
    let now: () -> Date
    let clock: DayClock
    let changed: @MainActor (HealthTotals) -> Void
    let hadRequest: Bool
    private(set) var options = HealthOptions()
    private(set) var running = false
    private(set) var configuring = false
    private(set) var refreshing = false
    private(set) var exporting = false
    private(set) var pending = 0
    private(set) var denied: Set<HealthFeed> = []
    private(set) var lastRead: Date?
    private(set) var problem: String?
    private(set) var readProblem: String?
    private(set) var writeProblem: String?
    public private(set) var totals: HealthTotals?
    private(set) var current = HealthReadings()
    private(set) var review = ReviewWindow()
    private(set) var fileProtected = false
    private(set) var reviewProblem: String?
    private(set) var held = [String: Set<HealthFeed>]()
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var reread = false
    @ObservationIgnored private var rerun = false
    @ObservationIgnored private var removingToday = false

    #if os(iOS)
    public convenience init(session: SourceSession, onUpdate: @escaping @MainActor (HealthTotals) -> Void = { _ in }) {
        self.init(session: session, port: AppleHealth(), clock: DayClock(), now: Date.init,
                  priorRequest: UserDefaults.standard.bool(forKey: HealthOptions.legacyRequest), onUpdate: onUpdate)
    }
    #endif

    init(session: SourceSession, port: any HealthPort, clock: DayClock, now: @escaping () -> Date,
         priorRequest: Bool = false, onUpdate: @escaping @MainActor (HealthTotals) -> Void = { _ in }) {
        self.session = session
        scope = HealthScope(session)
        self.port = port
        self.clock = clock
        self.now = now
        hadRequest = priorRequest
        changed = onUpdate
    }

    public static func exportEnabled(for session: SourceSession, at date: Date) async -> Bool {
        (try? await HealthOptions.load(session).permits(.workout, at: date)) == true
    }

    public func start() async {
        guard !running else { return }
        running = true
        configuring = true
        problem = nil
        let id = generation
        defer { if generation == id { configuring = false } }
        do {
            let stored = try await HealthOptions.load(session)
            guard id == generation else { return }
            options = stored
            guard !stored.enabled.isEmpty else { return }
            try await resume(id)
            try Task.checkCancellation()
        } catch {
            guard id == generation else { return }
            stop()
            if !(error is CancellationError) {
                problem = "Apple Health could not resume. Review your settings."
            }
        }
    }

    public func stop() {
        running = false
        generation = UUID()
        port.stop()
        refreshing = false
        configuring = false
        exporting = false
        reread = false
        rerun = false
        removingToday = false
        held = [:]
        current = HealthReadings()
        review = ReviewWindow()
        totals = nil
        lastRead = nil
    }

    func apply(_ fields: Set<HealthFeed>, history: Bool = false) async {
        guard running, !configuring else { return }
        configuring = true
        generation = UUID()
        let id = generation
        port.stop()
        refreshing = false
        exporting = false
        reread = false
        rerun = false
        problem = nil
        writeProblem = nil
        held = [:]
        reviewProblem = nil
        fileProtected = false
        readProblem = nil
        defer { if generation == id { configuring = false } }
        do {
            try await validate(id)
            var updated = options
            // Apply revocations before asking for newly selected types. A cancelled
            // system sheet cannot keep a previously deselected export turned on.
            updated.apply(options.enabled.intersection(fields), at: now())
            updated.history = history && options.reviewsHistory && !updated.reads.isEmpty
            let removed = options.imports.subtracting(updated.imports)
            try await save(updated, id)
            removingToday = removingToday || (!removed.isDisjoint(with: HealthFeed.legacy) &&
                updated.imports.isDisjoint(with: HealthFeed.legacy))
            current = HealthReadings()
            review = ReviewWindow()
            totals = nil
            lastRead = nil
            if !updated.reviewsHistory || !removed.isEmpty {
                try await session.set(nil, in: ReviewWindow.group, for: ReviewWindow.key)
                try await validate(id)
            }
            if !removed.isEmpty {
                await port.unsubscribe(removed)
                try await validate(id)
            }
            if session.store.restoredLibraryID != nil, fields.contains(.workout), !updated.enabled.contains(.workout) {
                // A job from before the restored owner was established cannot be
                // retried under a new sync ID, even if its clock was ahead. The
                // disabled grant above makes this resumable before authorization.
                try await retireUnownedJobs(id)
            }
            if !fields.isEmpty {
                guard port.available else { throw HealthFailure.unavailable }
                try await port.request(fields)
                try await validate(id)
                updated.apply(fields, at: now())
                updated.history = history && !updated.reads.isEmpty
                try await save(updated, id)
            }
            try await resume(id)
        } catch {
            guard id == generation else { return }
            problem = "Could not finish Apple Health setup. Check access in Health and try again."
            try? await resume(id)
        }
    }

    private func retireUnownedJobs(_ id: UUID) async throws {
        while true {
            let jobs = try await session.store.blobIDs(namespace: "health.export", source: session.id, limit: 128)
            try await validate(id)
            guard !jobs.isEmpty else { break }
            let changes = jobs.map { BlobChange(namespace: "health.export", id: $0, data: nil) }
            try await session.store.putBlobs(changes, for: session.token)
        }
    }

    private func save(_ value: HealthOptions, _ id: UUID) async throws {
        try await validate(id)
        try await session.save(value, in: "settings", for: HealthOptions.key(for: session))
        guard id == generation else { throw HealthFailure.session }
        options = value
    }

    public func checkAccess() {
        guard running else { return }
        denied = options.writes.filter { !port.allows($0) }
    }

    private func resume(_ id: UUID) async throws {
        try await validate(id)
        guard port.available || options.enabled.isEmpty else { throw HealthFailure.unavailable }
        denied = options.writes.filter { !port.allows($0) }
        if !options.imports.isEmpty {
            do {
                try await port.observe(options.imports) { [weak self] in
                    guard let self, id == self.generation else { return }
                    await self.refresh()
                }
            } catch {
                guard id == generation else { return }
                problem = "Background updates are unavailable. Use Sync now to refresh."
            }
        }
        guard id == generation else { return }
        await refresh()
        if id == generation { await exportPending() }
    }

    func validate(_ id: UUID) async throws {
        try await session.check()
        guard running, generation == id else { throw HealthFailure.session }
    }

    @discardableResult
    public func refresh(rebuildReview: Bool = false) async -> HealthTotals? {
        guard running, !options.imports.isEmpty || removingToday else { return nil }
        if refreshing { reread = true; return totals }
        let id = generation
        refreshing = true
        defer { if generation == id { refreshing = false } }
        repeat {
            reread = false
            do {
                try await validate(id)
                let until = now(), key = clock.key(until)
                let readings: HealthReadings
                if options.imports.isEmpty {
                    readings = HealthReadings()
                } else {
                    readings = try await port.readings(options.imports, from: clock.start(of: until), to: until, current: true)
                }
                try await validate(id)
                let value = readings.totals
                let empty = HealthTotals(active: nil, basal: nil, weight: nil, steps: nil)
                var outcome = LiveTotals.Update.unchanged
                if removingToday || !options.imports.isDisjoint(with: HealthFeed.legacy) {
                    outcome = try await LiveTotals.publish(value, key: key, session: session) {
                        try await self.validate(id)
                    }
                }
                try await validate(id)
                fileProtected = outcome == .protected
                removingToday = false
                if outcome == .changed { changed(value) }
                current = readings
                totals = value == empty ? nil : value
                lastRead = options.imports.isEmpty ? nil : until
                readProblem = nil
                await updateReview(id, until: until, rebuild: rebuildReview)
            } catch {
                if id == generation {
                    readProblem = "Couldn’t refresh all readings. Check Health access and unlock your iPhone. Earlier readings may be out of date."
                }
                return nil
            }
        } while reread && id == generation
        return totals
    }

    private func updateReview(_ id: UUID, until: Date, rebuild: Bool) async {
        reviewProblem = nil
        guard options.reviewsHistory, !options.imports.isEmpty else { return }
        do {
            let old = rebuild ? nil : try await session.load(ReviewWindow.self, in: ReviewWindow.group, for: ReviewWindow.key)
            try await validate(id)
            var next = old ?? ReviewWindow()
            try await next.refresh(port: port, fields: options.imports, clock: clock, now: until) {
                try await self.validate(id)
            }
            if next != old {
                try await session.save(next, in: ReviewWindow.group, for: ReviewWindow.key)
                try await validate(id)
            }
            if review != next { review = next }
        } catch {
            guard generation == id else { return }
            review = ReviewWindow()
            reviewProblem = "History is unavailable. Use Sync now to retry."
        }
    }

    // One-off reviews never enqueue an export, install an observer or update scoring inputs.
    /// A presentation hook only. Building the Journal performs no read. An explicit tap
    /// fetches one fresh, attributed total in mL or mg, never a cached or merged amount.
    public func intakeReader(_ measure: Measure, on day: Date, clock: DayClock, for token: SourceToken)
        -> (@MainActor () async throws -> (amount: Double, source: String, latest: Date, count: Int)?)? {
        let field: HealthFeed
        switch measure {
        case .hydration: field = .water
        case .caffeine: field = .caffeine
        default: return nil
        }
        let grant = options
        let id = generation
        guard running, !configuring, port.available, token == session.token, !session.store.isIsolated,
              grant.reads.contains(field), self.clock.calendar.timeZone == clock.calendar.timeZone,
              let span = clock.calendar.dateInterval(of: .day, for: day) else { return nil }
        func allowed(_ instant: Date) -> Bool {
            let today = clock.start(of: instant)
            return span.start <= today && span.start >= clock.shifted(today, by: grant.reviewsHistory ? -13 : 0)
        }
        guard allowed(now()) else { return nil }
        return { [weak self] in
            guard let self else { throw HealthFailure.session }
            @MainActor func check() async throws {
                try await self.validate(id)
                guard try await !self.session.store.requiresReconnect(),
                      try await HealthOptions.load(self.session) == grant,
                      !self.configuring, self.port.available, allowed(self.now()) else { throw HealthFailure.permissions }
                try await self.validate(id)
            }
            try await check()
            let until = min(span.end, self.now())
            guard span.start < until else { return nil }
            let rows = try await self.port.readings([field], from: span.start, to: until, current: false)
            try await check()
            guard let row = rows.rows[field], row.date >= span.start, row.date < until,
                  field.range.contains(row.value), row.value > 0, !row.origin.bundle.isEmpty else { return nil }
            return (row.value, row.origin.label, row.date, row.count ?? 1)
        }
    }

    func pulse(daysAgo: Int) async throws -> Reading? {
        let id = generation, until = now()
        try await validate(id)
        guard !configuring, options.reads.contains(.dailyPulse),
              (0...(options.reviewsHistory ? 13 : 0)).contains(daysAgo) else { throw HealthFailure.permissions }
        let day = clock.shifted(clock.start(of: until), by: -daysAgo)
        let rows = try await port.readings([.dailyPulse], from: day, to: min(until, clock.shifted(day, by: 1)),
                                           current: daysAgo == 0)
        try Task.checkCancellation()
        try await validate(id)
        return rows.rows[.dailyPulse]
    }

    func compareWorkouts() async throws -> [WorkoutComparison] {
        let id = generation, until = now()
        try await validate(id)
        guard !configuring, let optedIn = options.starts[.workout], port.allows(.workout) else {
            throw HealthFailure.permissions
        }
        let start = max(optedIn, clock.shifted(clock.start(of: until), by: -13))
        guard start < until else { return [] }
        let shared = try await port.sharedWorkouts(from: start, to: until, scope: scope)
        try await validate(id)
        try Task.checkCancellation()
        guard !shared.isEmpty else { return [] }
        let local = try await session.store.workouts(from: start, to: until, source: session.id,
                                                     includePayload: false, limit: 513)
        try await validate(id)
        guard local.count <= 512, port.allows(.workout) else { throw HealthFailure.incomplete }
        var times = [UUID: DateInterval]()
        for item in local where item.start < item.end { times[item.id] = DateInterval(start: item.start, end: item.end) }
        return shared.map { WorkoutComparison(id: $0.id, start: $0.start, status: $0.status(local: times[$0.id])) }
    }

    public func exportPending() async {
        guard running, !options.writes.isEmpty, port.available else { return }
        if exporting { rerun = true; return }
        let id = generation
        exporting = true
        defer { if generation == id { exporting = false } }
        repeat {
            rerun = false
            let selected = options
            let check: Fence = { [weak self] in
                guard let self else { throw HealthFailure.session }
                let saved = try await HealthOptions.load(self.session)
                try await self.validate(id)
                guard saved == selected else { throw HealthFailure.session }
            }
            do {
                try await check()
                denied = selected.writes.filter { !port.allows($0) }
                let authorized = selected.writes.subtracting(denied)
                let exporter = Exporter(session: session, port: port, clock: clock, options: selected,
                                        authorized: authorized, now: now(), check: check, scope: scope)
                let remaining = try await exporter.workouts()
                guard id == generation else { return }
                pending = remaining
                let conflicts = try await exporter.signals()
                if id == generation {
                    held = conflicts
                    writeProblem = conflicts.isEmpty ? nil : "A previously shared night changed. Review the earlier entries in Health. NOOP kept them unchanged to prevent duplicates."
                }
            } catch {
                if id == generation { writeProblem = "Some data is waiting. Review access or retry after unlocking." }
                return
            }
        } while rerun && id == generation
    }
}
