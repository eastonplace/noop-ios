import Foundation
import Observation
import NOOPLogic
import NOOPInsights
import NOOPJournal
import NOOPPipeline
import NOOPStorage
import NOOPTraining
import UserNotifications

@MainActor @Observable
final class Alerts {
    private(set) var permission: UNAuthorizationStatus = .notDetermined
    private(set) var lastIssue: String?
    private(set) var queued = 0
    private(set) var backups = 0
    private(set) var upcoming: [Reminder] = []
    typealias PromptContext = (worn: Bool?, pulse: Bool, next: Date?, last: Date?)
    @ObservationIgnored var promptContext: (@MainActor () -> PromptContext?)?
    @ObservationIgnored private var contact = AlertContact()
    @ObservationIgnored private var linkRevision = 0
    @ObservationIgnored private var probes: [AlertPrompt: Date] = [:]
    private var promptKey: String?
    private(set) var prompts = PromptPolicy()
    var canPrompt: Bool { promptKey != nil }

    func observeWear(_ worn: Bool?, pulse: Bool, at date: Date) {
        if let event = contact.observe(worn, pulse: pulse, at: date) {
            evaluatePrompt(event.kind, at: event.at)
        }
    }

    func observedSync() { evaluatePrompt(.movement, at: Date()) }

    func setPrompt(_ kind: AlertPrompt, enabled: Bool) {
        guard canPrompt, !testing, !enabled || (allowed && !sharingPaused) else { return }
        prompts.set(kind, enabled: enabled, at: Date())
        probes[kind] = nil
        savePrompts()
    }

    private func savePrompts() {
        guard let preferences, let promptKey else { return }
        preferences.defaults.set(try? PropertyListEncoder().encode(prompts), forKey: promptKey)
    }

    private func permits(_ kind: AlertPrompt, at time: Date) -> Bool {
        guard !testing, !sharingPaused, allowed, !Task.isCancelled, prompts.enabled(kind),
              let prefs = preferences?.value.alerts, !(kind == .patterns && prefs.paused),
              kind != .movement || contact.sustained(at: time),
              let context = promptContext?() else { return false }
        return prompts.permits(kind, observed: time, now: Date(), quiet: prefs.quiet, worn: context.worn,
                              pulse: context.pulse, nextAlarm: context.next, lastRing: context.last)
    }

    /// Use existing callbacks only. Gate before storage work and recheck after suspension.
    private func evaluatePrompt(_ kind: AlertPrompt, at time: Date, level: Int? = nil, reset: Date? = nil) {
        guard permits(kind, at: time), let session else { return }
        if kind != .removed && kind != .returned {
            let cooldown: TimeInterval = kind == .movement ? 600 : 3600
            if let last = probes[kind], (0..<cooldown).contains(time.timeIntervalSince(last)) { return }
            probes[kind] = time
        }
        let revision = generation, link = linkRevision
        Task(priority: .utility) { [weak self] in
            guard let self, revision == generation, link == linkRevision else { return }
            let destination: String
            do {
                switch kind {
                case .removed, .returned: destination = "noop://device"
                case .recharge:
                    guard let level, let usage = try await session.batteryUse(at: Date()),
                          usage.needsChargeSoon(level: level, at: time) else { return }
                    destination = "noop://device"
                case .patterns:
                    guard try await session.hasOvernightShift(date: time, reset: reset) else { return }
                    destination = "noop://today"
                case .movement:
                    guard try await Self.lowMovement(session, now: time) else { return }
                    destination = "noop://today"
                }
                try await session.check()
            } catch { return }
            guard revision == generation, link == linkRevision, self.session?.token == session.token,
                  level == nil || lastPower == level, permits(kind, at: time) else { return }
            // Reserve first so reconnects or concurrent summaries cannot submit twice.
            prompts.reserve(kind, at: Date())
            savePrompts()
            let identifier = "noop3.event.prompt." + UUID().uuidString
            let content = Self.content("NOOP", body: kind.message, link: destination)
            content.sound = nil
            content.interruptionLevel = .passive
            do {
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
                if generation != revision || link != linkRevision || sharingPaused || !prompts.enabled(kind) || promptContext?() == nil {
                    center.removePendingNotificationRequests(withIdentifiers: [identifier])
                    center.removeDeliveredNotifications(withIdentifiers: [identifier])
                }
            } catch {
                if generation == revision { lastIssue = "iOS couldn’t deliver a quiet check-in." }
            }
        }
    }

    nonisolated private static func lowMovement(_ session: SourceSession, now: Date) async throws -> Bool {
        try await session.check()
        let rows = try await session.store.samples(.gravity, from: now.addingTimeInterval(-2880),
                                                    to: now, source: session.id, limit: 4097)
        guard rows.count <= 4096 else { return false }
        var samples: [MovementBreak.Sample] = []
        samples.reserveCapacity(rows.count)
        for row in rows {
            guard row.transport == "historical", row.suspect != true, row.ordinal == 0,
                  let y = row.secondary, let z = row.tertiary else { return false }
            samples.append(.init(row.timestamp, row.value, y, z))
        }
        return MovementBreak.supported(samples, now: now)
    }

    @ObservationIgnored private let center = UNUserNotificationCenter.current()
    @ObservationIgnored private weak var preferences: Preferences?
    @ObservationIgnored private var session: SourceSession?
    @ObservationIgnored private var testing = false
    private var sharingPaused = true
    @ObservationIgnored private var history: [AlertReceipt] = []
    @ObservationIgnored private var submitting = Set<String>()
    @ObservationIgnored private var progress: TargetProgress?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var rescheduling = false
    @ObservationIgnored private var pending = false
    @ObservationIgnored private var schedulingRevision = 0
    @ObservationIgnored private var plans: [TrainingPlan]?
    @ObservationIgnored private var routine: [Reminder] = []
    @ObservationIgnored private var lastPower: Int?
    @ObservationIgnored private var powerCycle = BatteryCycle()
    @ObservationIgnored private var powerKey = ""
    @ObservationIgnored private var disconnectedAt: Date?
    @ObservationIgnored private var sessionKey = ""
    @ObservationIgnored private var lastAwake = Date.distantPast
    @ObservationIgnored private var lastProbe = Date.distantPast
    @ObservationIgnored private var planned = false
    private static let prefix = "noop3.schedule."
    var allowed: Bool { [.authorized, .provisional, .ephemeral].contains(permission) }

    func resumeSharing() { sharingPaused = false }

    func bind(_ session: SourceSession, preferences: Preferences, testing: Bool, sharingPaused: Bool) {
        self.sharingPaused = sharingPaused
        contact = AlertContact()
        probes.removeAll()
        promptKey = nil
        prompts = PromptPolicy()
        if !testing, !session.store.isIsolated, session.source.kind == "liveBLE",
           let device = session.source.peripheralID {
            let key = preferences.scoped("noop3.prompts." + Data((session.id + "." + device.uuidString).utf8).contentID)
            promptKey = key
            if let data = preferences.defaults.data(forKey: key),
               let saved = try? PropertyListDecoder().decode(PromptPolicy.self, from: data) { prompts = saved }
        }
        queued = 0
        backups = 0
        upcoming = []
        lastIssue = nil
        self.session = session
        self.preferences = preferences
        self.testing = testing
        self.generation &+= 1
        sessionKey = preferences.scoped("noop3.receipts.\(session.id)")
        if let data = preferences.defaults.data(forKey: sessionKey),
           let receipts = try? PropertyListDecoder().decode([AlertReceipt].self, from: data) { history = receipts }
        else { history = [] }
        progress = preferences.defaults.data(forKey: sessionKey + ".progress").flatMap {
            try? PropertyListDecoder().decode(TargetProgress.self, from: $0)
        }
        lastPower = nil
        powerKey = sessionKey + ".power." + (session.source.peripheralID?.uuidString ?? "local")
        powerCycle = preferences.defaults.data(forKey: powerKey).flatMap {
            try? PropertyListDecoder().decode(BatteryCycle.self, from: $0)
        } ?? BatteryCycle()
        disconnectedAt = nil
        lastAwake = .distantPast
        lastProbe = .distantPast
        planned = false
        pending = false
        routine = []
        plans = nil
    }

    func refreshPermission() async {
        guard !testing else { return }
        let settings = await center.notificationSettings()
        permission = settings.authorizationStatus
    }

    func ask() async -> Bool {
        guard !testing else { lastIssue = "Alerts are off for simulator samples."; return false }
        await refreshPermission()
        if permission == .notDetermined {
            do { _ = try await center.requestAuthorization(options: [.alert, .sound, .badge]) }
            catch { lastIssue = "iOS couldn’t request notification access." }
            await refreshPermission()
        }
        return allowed
    }

    func disconnect() async {
        generation &+= 1
        session = nil
        promptKey = nil
        prompts = PromptPolicy()
        sharingPaused = true
        pending = false
        if !testing {
            let version = generation
            let requests = await center.pendingNotificationRequests()
            guard version == generation else { return }
            let ours = requests.map(\.identifier).filter(Self.removableOnSwitch)
            center.removePendingNotificationRequests(withIdentifiers: ours)
            let shown = await center.deliveredNotifications()
            guard version == generation else { return }
            center.removeDeliveredNotifications(withIdentifiers: shown.map(\.request.identifier).filter(Self.removableOnSwitch))
        }
    }

    nonisolated static func removableOnSwitch(_ id: String) -> Bool {
        (id.hasPrefix("noop3.") || id.hasPrefix("noop.notifications.")) && !id.hasPrefix("noop3.schedule.wake.")
    }

    func interacted(at time: Date = Date()) { lastAwake = time }

    func summary(_ data: DailyOverview, active: Bool, options: DailyOptions, now: Date = Date()) async {
        guard !testing, !sharingPaused, let preferences, let session, !Task.isCancelled else { return }
        let revision = generation
        let choices = preferences.value.alerts.enabled
        if !allowed || !choices.contains(.reachedTarget) {
            if progress != nil {
                progress = nil
                preferences.defaults.removeObject(forKey: sessionKey + ".progress")
            }
        } else if !active, let summary = data.page.summary,
                  let next = TargetProgress(source: session.id, day: summary.day, strain: summary.read(.strain),
                      target: summary.metrics["target"], computed: summary.metrics["asOf"], measured: data.measured, now: now),
                  next.advances(progress) {
            let previous = progress
            if let fact = next.crossing(after: previous, units: preferences.value.units) {
                guard await deliver(fact), revision == generation, progress == previous else { return }
            }
            progress = next
            preferences.defaults.set(try? PropertyListEncoder().encode(next), forKey: sessionKey + ".progress")
        }
        guard allowed, !active,
              let summary = data.page.summary,
              let night = data.page.mainNight, let measured = data.measured,
              let asOf = summary.metrics["asOf"], asOf >= night.end.timeIntervalSince1970,
              (0...7200).contains(now.timeIntervalSince1970 - asOf),
              (-2...900).contains(now.timeIntervalSince(measured)) else { return }
        if summary.day == options.clock.key(now), (0..<21600).contains(now.timeIntervalSince(night.end)) {
            evaluatePrompt(.patterns, at: now, reset: options.baselineReset)
        }
        guard !choices.isDisjoint(with: [.morning, .target]) else { return }
        let facts = MorningEvidence(source: session.id, day: summary.day, wake: night.end,
                                    recovery: summary.recovery, sleep: summary.sleepScore, strainTarget: summary.metrics["target"],
                                    scoreIsCurrent: true).facts(now: now, clock: .init(), choices: choices,
                                                                 units: preferences.value.units)
        for fact in facts {
            let eligible = AttentionPolicy.evaluate(fact, preferences: preferences.value.alerts, history: history,
                              source: session.id, permission: allowed, awake: true, active: active, now: now)
            guard eligible == .submit else { continue }
            let interacted = lastAwake >= night.end && (0..<900).contains(now.timeIntervalSince(lastAwake))
            if !interacted {
                guard now.timeIntervalSince(lastProbe) >= 120 else { continue }
                lastProbe = now
                guard let evidence = try? await session.wakeEvidence(now: now, options: options), evidence.awake,
                      !Task.isCancelled, generation == revision, self.session?.token == session.token, evidence.observed >= night.end else { continue }
            }
            _ = await deliver(fact, awake: true, active: active)
        }
    }

    func workout(_ record: TrainingRecord) async -> Bool {
        guard let session, let preferences else { return false }
        let minutes = Language.duration(minutes: record.seconds / 60)
        let strain = record.strain.map { " · \(preferences.value.units.value($0, .strain, units: true)) strain" } ?? ""
        let fact = AlertFact(.workout, occurrence: "workout.\(record.id.uuidString)", observed: record.end,
                             expires: record.end.addingTimeInterval(3600), source: session.id,
                             destination: "noop://workout/\(record.id.uuidString)", summary: "Your workout has been saved.",
                             details: "\(record.title.prefix(70)) · \(minutes)\(strain)")
        return await deliver(fact)
    }

    private func withdrawPower(_ issue: BatteryCycle.Issue) {
        let id = "noop3.event." + issue.key
        center.removePendingNotificationRequests(withIdentifiers: [id])
        center.removeDeliveredNotifications(withIdentifiers: [id])
    }

    private func savePower() {
        preferences?.defaults.set(try? PropertyListEncoder().encode(powerCycle), forKey: powerKey)
    }

    func battery(_ level: Int, charging: Bool?, at time: Date) async {
        let now = Date()
        guard !testing, let source = session?.id, let policy = preferences?.value.alerts,
              (0...100).contains(level), (0...60).contains(now.timeIntervalSince(time)) else { return }
        // Only a verified charge suppresses a low. A transient charging flag
        // never rearms the warning while the battery still reads below 25%.
        lastPower = charging == true ? nil : level
        if prompts.rearm(level: level, at: time) {
            probes[.recharge] = nil
            savePrompts()
        }
        if charging != true, (16...40).contains(level) { evaluatePrompt(.recharge, at: time, level: level) }

        let canNotify = !sharingPaused && allowed && !policy.quiet.contains(DayClock().minute(now))
        let previous = powerCycle.issued
        let issue = powerCycle.observe(level, charging: charging, enabled: canNotify ? policy.enabled : [])
        if previous != powerCycle.issued {
            savePower()
            if let previous { withdrawPower(previous) }
        } else if charging == true, let previous, previous.band != .full {
            withdrawPower(previous)
        }
        guard let issue else { return }
        let revision = generation
        let fact = AlertFact(issue.band.notice, occurrence: issue.key, observed: time,
            expires: time.addingTimeInterval(3600), source: source, destination: "noop://device",
            summary: issue.band == .full ? "Your WHOOP is charged." : "Your WHOOP battery is at \(level)%.")
        let posted = await deliver(fact)
        guard generation == revision, powerCycle.issued == issue else { withdrawPower(issue); return }
        if !posted { powerCycle.retry(issue); savePower() }
        else if lastPower == nil && issue.band != .full { withdrawPower(issue) }
    }

    /// True also covers policy exclusions. Delivery errors alone keep the original workout job for retry.
    private func deliver(_ fact: AlertFact, awake: Bool = false, active: Bool = false) async -> Bool {
        guard !sharingPaused else { return false }
        guard !testing, let prefs = preferences?.value.alerts, let token = session?.token else { return true }
        let revision = generation
        let time = Date()
        guard AttentionPolicy.evaluate(fact, preferences: prefs, history: history, source: token.id, permission: allowed,
               awake: awake, active: active, now: time) == .submit else { return true }
        guard submitting.insert(fact.occurrence).inserted else { return false }
        defer { submitting.remove(fact.occurrence) }
        let identifier = "noop3.event." + fact.occurrence
        let body = prefs.showDetails ? fact.details ?? fact.summary : fact.summary
        let request = UNNotificationRequest(identifier: identifier,
            content: Self.content(fact.kind.title, body: body, link: fact.destination), trigger: nil)
        do {
            try await center.add(request)
            guard generation == revision, session?.token == token, !sharingPaused else { center.removeDeliveredNotifications(withIdentifiers: [identifier]); return false }
            history.removeAll { time.timeIntervalSince($0.sent) > 8 * 86_400 }
            history.append(AlertReceipt(key: fact.occurrence, sent: time, coaching: [.morning, .target].contains(fact.kind)))
            preferences?.defaults.set(try PropertyListEncoder().encode(history), forKey: sessionKey)
            return true
        } catch {
            lastIssue = "iOS couldn’t deliver \(fact.kind.title.lowercased())."
            return false
        }
    }

    func connection(ready: Bool, paired: Bool) {
        if !ready {
            contact = AlertContact()
            linkRevision &+= 1
        }
        let before = disconnectedAt
        if ready || !paired { disconnectedAt = nil }
        else if disconnectedAt == nil { disconnectedAt = Date() }
        if before != disconnectedAt { reschedule() }
    }

    func reminderState(for plan: TrainingPlan, owner: SourceToken) -> PlanReminderState {
        guard !sharingPaused, !testing, session?.token == owner, let preferences else { return .unavailable }
        return plan.reminderState(using: preferences.value.alerts, now: Date(), clock: .init(),
                                  allowed: allowed, upcoming: upcoming)
    }

    func plansChanged(_ values: [TrainingPlan]) {
        plans = values
        reschedule()
    }

    /// Nil plans mean Train could not restore. An empty list explicitly cancels plans.
    func schedule(dashboard: Dashboard, plans: [TrainingPlan]?) async {
        guard !testing, !Task.isCancelled, let preferences, let session else { return }
        schedulingRevision &+= 1
        let request = schedulingRevision, revision = generation
        self.plans = plans
        let data = dashboard.today
        let check = allowed && !sharingPaused && preferences.value.features.journal && preferences.value.alerts.enabled.contains(.journal)
        // Only users who enabled a reminder need this read. Keep it out of Today
        // and all date changes, and use the same wake-day convention as Journal.
        var done = false
        if check, let day = data?.page.key, let date = dashboard.clock.start(day) {
            let wakeDay = dashboard.clock.key(dashboard.clock.shifted(date, by: 1))
            let entry = try? await session.journal(on: wakeDay)
            done = await Self.journalComplete(entry, session: session, includeCaffeine: preferences.value.features.caffeine)
        }
        if check {
            do { try await session.check() } catch { return }
        }
        guard !Task.isCancelled, generation == revision, request == schedulingRevision else { return }
        planned = true
        let now = Date(), clock = DayClock()
        let need = sharingPaused ? nil : data?.page.tonightMinutes(at: now, clock: clock, goal: preferences.value.sleepGoal)
        routine = Schedule.routine(preferences.value, now: now, clock: clock, need: need, journalDone: done)
        await reconcile()
    }

    static func journalComplete(_ entry: JournalEntry?, session: SourceSession, includeCaffeine: Bool = true) async -> Bool {
        guard let entry else { return false }
        return (try? await JournalQuestions.isComplete(entry, session: session, includeCaffeine: includeCaffeine)) == true
    }

    private func reschedule() {
        guard !testing, planned else { return }
        Task { [weak self] in await self?.reconcile() }
    }

    private func desired(existing: [UNNotificationRequest], planScope: String?) -> [Reminder] {
        guard let settings = preferences?.value else { return [] }
        let prefs = settings.alerts, clock = DayClock(), now = Date()
        var list = settings.phoneBackup ? Schedule.backup(settings.alarms) : []
        guard !sharingPaused else { return list }
        var queued = routine
        if settings.features.trainingPlans, let plans, prefs.enabled.contains(.plan) {
            for plan in plans where plan.remind {
                if case .requested(let item) = plan.reminderState(using: prefs, now: now, clock: clock) {
                    queued.append(item)
                }
            }
        } else if settings.features.trainingPlans, plans == nil, let planScope {
            queued += existing.compactMap { Self.preservedPlan($0, scope: planScope) }
        }
        if let disconnectedAt, prefs.enabled.contains(.disconnected) {
            var time = disconnectedAt.addingTimeInterval(30 * 60)
            if prefs.quiet.contains(clock.minute(time)) {
                time = clock.next(prefs.quiet.end, weekdays: [], after: time) ?? time
            }
            if time > now {
                queued.append(Reminder(id: "connection", trigger: .once(time), title: "Check your WHOOP",
                    message: "Open NOOP to check your connection and sync history.", destination: "noop://device"))
            }
        }
        let upcoming = queued.filter { item in
            if case .once(let date) = item.trigger { return date > now }
            return true
        }
        list += upcoming.sorted { a, b in
            if case .once(let x) = a.trigger, case .once(let y) = b.trigger { return x < y }
            return a.id < b.id
        }
        return Array(list.prefix(60))
    }

    // A missing index cannot establish ownership. Only carry over reminders
    // previously scoped to this library, strap, timing and privacy choice.
    static func planScope(owner: String, preferences: AlertPreferences) -> String? {
        guard preferences.enabled.contains(.plan) else { return nil }
        let quiet = preferences.quiet
        let scope = "\(owner)|\(preferences.showDetails)|\(preferences.planLead)|\(quiet.enabled)|\(quiet.start)|\(quiet.end)"
        return Data(scope.utf8).contentID
    }

    static func preservedPlan(_ request: UNNotificationRequest, scope: String) -> Reminder? {
        guard request.identifier.hasPrefix(prefix + "plan."),
              request.content.userInfo["planScope"] as? String == scope,
              let trigger = request.trigger as? UNCalendarNotificationTrigger, !trigger.repeats,
              let date = trigger.nextTriggerDate() else { return nil }
        let id = String(request.identifier.dropFirst(prefix.count))
        let uuid = String(id.dropFirst("plan.".count))
        guard UUID(uuidString: uuid) != nil, request.content.userInfo["url"] as? String == "noop://plan/\(uuid)" else { return nil }
        return Reminder(id: id, trigger: .once(date), title: request.content.title, message: request.content.body,
                        destination: "noop://plan/\(uuid)")
    }

    private func reconcile() async {
        guard !testing, session != nil, !Task.isCancelled else { return }
        pending = true
        guard !rescheduling else { return }
        rescheduling = true
        defer { rescheduling = false }
        while pending {
            // A second caller may have queued newer preferences while the
            // first one was cancelled. Hand that work to an independent task.
            if Task.isCancelled { reschedule(); return }
            pending = false
            await install(generation: generation)
        }
    }

    private static func matches(_ prior: UNNotificationRequest, _ next: UNNotificationRequest) -> Bool {
        guard prior.identifier == next.identifier, prior.content.title == next.content.title,
              prior.content.body == next.content.body,
              prior.content.userInfo["url"] as? String == next.content.userInfo["url"] as? String,
              prior.content.userInfo["planScope"] as? String == next.content.userInfo["planScope"] as? String,
              let a = prior.trigger as? UNCalendarNotificationTrigger, let b = next.trigger as? UNCalendarNotificationTrigger
        else { return false }
        return a.repeats == b.repeats && a.dateComponents == b.dateComponents
    }

    /// Removal requires no notification permission. Always revoke obsolete or
    /// more revealing bodies before trying a replacement. Wake backups follow
    /// the separate, confirmed-replacement policy.
    static func cleanup(_ existing: [UNNotificationRequest], desired: [String: UNNotificationRequest]) -> [String] {
        existing.compactMap { prior in
            let id = prior.identifier
            guard !isBackup(id), id.hasPrefix(prefix) || id.hasPrefix("noop.notifications.") else { return nil }
            if let next = desired[id], matches(prior, next) { return nil }
            return id
        }
    }

    private func install(generation current: Int) async {
        let existing = await center.pendingNotificationRequests()
        guard !Task.isCancelled, current == generation, !pending, let session, let preferences else { return }
        let scope = Self.planScope(owner: "\(sessionKey).\(session.token.generation)", preferences: preferences.value.alerts)
        let list = desired(existing: existing, planScope: scope)
        let requests = list.map { Self.request($0, planScope: scope) }
        let wanted = Dictionary(requests.map { ($0.identifier, $0) }, uniquingKeysWith: { _, latest in latest })
        let target = Set(wanted.keys)
        let stale = Self.cleanup(existing, desired: wanted)
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        guard allowed else { queued = 0; backups = 0; upcoming = []; return }
        var accepted = Set<String>()
        let prior = Dictionary(uniqueKeysWithValues: existing.map { ($0.identifier, $0) })
        var failures = false
        for next in requests {
            guard !Task.isCancelled, generation == current, !pending else { return }
            if let previous = prior[next.identifier], Self.matches(previous, next) {
                accepted.insert(next.identifier)
                continue
            }
            do {
                try await center.add(next)
                if generation != current {
                    if !Self.isBackup(next.identifier) { center.removePendingNotificationRequests(withIdentifiers: [next.identifier]) }
                    return
                }
                accepted.insert(next.identifier)
            } catch { failures = true }
        }
        guard !Task.isCancelled, generation == current, !pending else { return }
        // Replace native wake fallbacks only after confirming the entire replacement set in the system queue.
        let actual = await center.pendingNotificationRequests()
        guard !Task.isCancelled, current == generation, !pending else { return }
        let ids = Set(actual.map(\.identifier)).intersection(accepted)
        let alarms = target.filter { Self.isBackup($0) }
        let keepOlderWake = preferences.isolated && !preferences.value.phoneBackup
        if !keepOlderWake && alarms.isSubset(of: ids) {
            let obsolete = existing.map(\.identifier).filter { Self.isBackup($0) && !target.contains($0) }
            center.removePendingNotificationRequests(withIdentifiers: obsolete)
        }
        backups = alarms.intersection(ids).count
        queued = ids.count
        upcoming = list.filter { ids.contains(Self.prefix + $0.id) }
        lastIssue = failures || ids != target ? "Some requests are missing. Check the schedule before relying on a backup." : nil
    }

    private static func isBackup(_ id: String) -> Bool {
        id.hasPrefix(prefix + "wake.") || id.hasPrefix("smart-alarm-wake-backup")
    }

    static func request(_ item: Reminder, planScope: String?) -> UNNotificationRequest {
        var components: DateComponents
        let repeats: Bool
        switch item.trigger {
        case .repeating(let weekday, let minute):
            components = DateComponents(hour: minute / 60, minute: minute % 60, weekday: weekday)
            repeats = true
        case .once(let date):
            components = DayClock().calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
            repeats = false
        }
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: repeats)
        let body = content(item.title, body: item.message, link: item.destination)
        if item.id.hasPrefix("plan."), let planScope { body.userInfo["planScope"] = planScope }
        return UNNotificationRequest(identifier: prefix + item.id, content: body, trigger: trigger)
    }

    private static func content(_ title: String, body: String, link: String) -> UNMutableNotificationContent {
        let value = UNMutableNotificationContent()
        value.title = title
        value.body = body
        value.sound = .default
        value.userInfo = ["url": link]
        return value
    }
}
