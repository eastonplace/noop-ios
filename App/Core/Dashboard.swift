import Foundation
import Observation
import NOOPLogic
import NOOPMetrics
import NOOPStorage
import NOOPPipeline

@MainActor @Observable
final class Dashboard {
    private(set) var data: DailyOverview?
    @ObservationIgnored private var latestSnapshot: DailyOverview?
    var today: DailyOverview? {
        guard let value = latestSnapshot, value.page.key == clock.key(Date()) else { return nil }
        return value
    }
    private(set) var day: Date
    private(set) var clock: DayClock
    private(set) var error: String?
    private(set) var loading = false
    private(set) var revision = 0
    private(set) var currentStrain: Double?
    private(set) var stressFailed = false
    private(set) var legacyStress: [StressPoint]?
    var hourlyStress: [StressPoint] { page?.report?.stressHistory ?? (needsHourlyStress ? legacyStress ?? [] : []) }
    var hourlySeries: SignalSeries {
        SignalSeries(hourlyStress.map { SignalPoint($0.at, $0.score) })
    }
    var needsHourlyStress: Bool {
        summary?.fromLegacyStore == true && summary?.payload == nil && page?.report == nil
    }
    @ObservationIgnored private var sequence: UInt = 0
    @ObservationIgnored private var read: Task<Void, Never>?
    @ObservationIgnored private var latestDay: Date
    var page: DayPage? { data?.page }
    var summary: DaySummary? { data?.page.summary }
    var current: Bool { clock.calendar.isDateInToday(day) }

    init() {
        let clock = DayClock()
        self.clock = clock
        let today = clock.start(of: Date())
        day = today
        latestDay = today
    }

    func reset() {
        clearEstimates()
        sequence &+= 1
        read?.cancel()
        latestSnapshot = nil
        data = nil
        error = nil
        loading = false
        let today = clock.start(of: Date())
        day = today
        latestDay = today
    }

    @discardableResult func rollDay() -> Bool {
        let calendar = DayClock()
        let today = calendar.start(of: Date())
        if today != latestDay || clock.calendar.timeZone != calendar.calendar.timeZone {
            let old = day
            day = day == latestDay ? today : calendar.start(clock.key(old)) ?? today
            latestDay = today
            clock = calendar
            read?.cancel()
            sequence &+= 1
            latestSnapshot = nil
            data = nil
            clearEstimates()
            return true
        }
        return false
    }

    func select(_ date: Date, source: SourceSession?, tiles: [Measure]) {
        let selected = min(clock.start(of: date), clock.start(of: Date()))
        if day == selected && data != nil && error == nil { return }
        read?.cancel()
        sequence &+= 1
        let request = sequence
        loading = false
        error = nil
        if day != selected {
            clearEstimates()
            day = selected
            data = nil
        }
        guard let source else { return }
        read = Task { [weak self] in
            guard let self, self.sequence == request, self.day == selected, !Task.isCancelled else { return }
            await self.load(source, tiles: tiles)
        }
    }

    func updateToday(_ source: SourceSession, tiles: [Measure]) async {
        guard !current else { return }
        let request = sequence
        let now = Date()
        let snapshot = try? await source.overview(for: now, clock: clock, asOf: now, tiles: tiles)
        guard !Task.isCancelled, sequence == request, let snapshot else { return }
        latestSnapshot = snapshot
    }

    private func clearEstimates() {
        currentStrain = nil
        legacyStress = nil
        stressFailed = false
    }

    /// Display-only. Neither the original score nor a 3.0 report is written.
    func readHourlyStress(from session: SourceSession, options: DailyOptions) async {
        guard needsHourlyStress else { return }
        let request = revision
        let selected = day
        do {
            let points = try await session.legacyStress(for: selected, asOf: Date(), options: options)
            guard !Task.isCancelled, revision == request, selected == day, needsHourlyStress else { return }
            legacyStress = points
            stressFailed = false
        } catch is CancellationError { }
        catch {
            guard !Task.isCancelled, revision == request, selected == day, needsHourlyStress else { return }
            legacyStress = nil
            stressFailed = true
        }
    }

    func readCurrentStrain(from source: SourceSession, options: DailyOptions) async {
        let request = sequence, selected = day
        let estimate = try? await source.currentStrain(for: selected, now: Date(), options: options)
        guard !Task.isCancelled, request == sequence, selected == day, current else { return }
        currentStrain = estimate
    }

    func load(_ source: SourceSession, tiles: [Measure]) async {
        guard !Task.isCancelled else { return }
        let selected = day
        sequence &+= 1
        let request = sequence
        loading = true
        defer { if request == sequence { loading = false } }
        do {
            let next = try await source.overview(for: selected, clock: clock, asOf: Date(), tiles: tiles)
            guard sequence == request, day == selected, !Task.isCancelled else { return }
            data = next
            currentStrain = nil
            if !needsHourlyStress { clearEstimates() }
            if current { latestSnapshot = next }
            error = nil
            revision &+= 1
        } catch is CancellationError { }
        catch {
            if sequence == request, day == selected, !Task.isCancelled { self.error = "Couldn’t read this day. Pull down to try again." }
        }
    }
}
