import BackgroundTasks
import CoreBluetooth
import NOOPLogic
import NOOPTraining
import SwiftUI
import UserNotifications

@main
struct NOOPApp: App {
    @UIApplicationDelegateAdaptor(NOOPDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var hub = ApplicationServices.shared.hub

    var body: some Scene {
        WindowGroup {
            AppContent()
                .modifier(DisplayPreferences())
                .environment(hub).tint(Palette.ink).preferredColorScheme(.dark)
                .background(Palette.canvas.ignoresSafeArea())
                .task {
                    hub.setForeground(phase == .active)
                    await ApplicationServices.shared.prepare()
                }
                .onChange(of: phase) { _, state in
                    if state == .active {
                        // A transient inactive phase does not suspend the radio.
                        // Retry any presentation deferred while iOS was inactive.
                        if hub.foreground { hub.resumeInteraction() }
                        else { hub.setForeground(true) }
                    }
                    if state == .inactive { hub.suspendInteraction() }
                    if state == .background, hub.foreground {
                        hub.setForeground(false)
                        ApplicationServices.shared.scheduleBackground()
                    }
                }
                .onOpenURL { url in
                    if url.scheme == StravaClient.scheme { hub.strava.signIn.receive(url) }
                    else if let route = ExternalRoute(url: url) { hub.openExternal(route) }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    hub.dashboard.rollDay()
                    Task { await hub.reload(); await hub.schedule() }
                }
        }
    }
}

@MainActor
final class ApplicationServices {
    static let shared = ApplicationServices()
    let hub = Hub()
    private var preparing: Task<Void, Never>?
    private var prepared = false
    private var handoff = BackgroundHandoff()
    init() {
        hub.bindingFinished = { [weak self] in self?.finishBackgroundHandoff() }
    }
    enum CommandError: Error { case inactive }

    func prepare() async {
        if prepared && hub.ready && hub.startupFailure == nil { return }
        if let preparing { await preparing.value; return }
        let task = Task { await hub.start() }
        preparing = task
        await task.value
        prepared = hub.source != nil && hub.startupFailure == nil
        preparing = nil
    }

    func control(id: String, command: String, expected: String) async throws {
        guard let id = UUID(uuidString: id), let action = TrainingCommand(rawValue: command) else { throw CommandError.inactive }
        await prepare()
        guard hub.ready, !hub.changingSource, !hub.needsConnection, hub.startupFailure == nil,
              let source = hub.source else { throw CommandError.inactive }
        try await source.check()
        guard hub.ready, hub.source?.token == source.token, !hub.changingSource, !hub.needsConnection else {
            throw CommandError.inactive
        }
        do {
            guard hub.live.accept(id: id, action: action, expected: expected, active: hub.training.controllableLive)
            else { throw CommandError.inactive }
            try await hub.training.perform(action, sessionID: id, expected: expected)
        } catch {
            // A delayed button may target a rest period that already ended.
            // Refresh from the authoritative session without replaying the action.
            hub.updateLive()
            await hub.live.drain()
            throw error
        }
        hub.updateLive()
        await hub.live.drain()
    }

    enum Job: String, CaseIterable, Sendable {
        case alarm = "com.noopapp.noop.smartalarm"
        case history = "com.noopapp.noop.historysync"
        case refresh = "com.eastonplace.noop.rescore"
    }

    var backgroundPlan: BackgroundPlan {
        let delay = hub.wrist.radio.flatMap { $0.activeID != nil ? $0.backgroundMinutes : nil }
        return BackgroundPlan(
            quiet: hub.launch.quiet || hub.launch.demo,
            isolated: hub.preferences.isolated || hub.source?.store.isIsolated == true,
            enabled: hub.preferences.value.autoConnect && !hub.needsConnection && hub.legacyIssue == nil,
            ready: hub.ready && hub.source != nil, paired: hub.wrist.paired,
            alarm: hub.wake.next?.date, historyMinutes: delay ?? hub.wrist.tools.backgroundMinutes)
    }

    func scheduleBackground() {
        handoff.request()
        finishBackgroundHandoff()
    }

    private func finishBackgroundHandoff() {
        guard handoff.take(ready: hub.ready, switching: hub.changingSource, foreground: hub.foreground) else { return }
        backgroundPlan.apply(only: nil, update: BackgroundPlan.submit)
    }

    /// Restoration can have no SwiftUI scene at all. Fill gaps once without
    /// moving existing discretionary requests later on every BLE relaunch.
    func restoreCentral() async {
        guard !hub.launch.quiet, !hub.launch.demo, CBManager.authorization == .allowedAlways else { return }
        await prepare()
        guard hub.ready, !hub.foreground, !hub.changingSource, let owner = hub.source?.token,
              backgroundPlan.canRestore else { return }
        // Only identifiers cross back to the main actor. BGTaskRequest is mutable.
        let existing: Set<String> = await withCheckedContinuation { done in
            BGTaskScheduler.shared.getPendingTaskRequests { requests in
                done.resume(returning: Set(requests.map(\.identifier)))
            }
        }
        guard !Task.isCancelled, self.hub.source?.token == owner, !hub.foreground,
              !hub.changingSource, CBManager.authorization == .allowedAlways else { return }
        self.backgroundPlan.fillMissing(existing, update: BackgroundPlan.submit)
    }

    func run(_ job: Job, delivery: BackgroundJob) async -> Bool {
        guard !Task.isCancelled, !hub.launch.quiet, !hub.launch.demo, !hub.preferences.isolated else { return false }
        hub.beginJob()
        defer {
            delivery.refresh(backgroundPlan)
            hub.finishJob()
        }
        await prepare()
        delivery.refresh(backgroundPlan)
        guard let session = hub.source, hub.startupFailure == nil, !session.store.isIsolated else { return false }
        func stillCurrent() -> Bool {
            !Task.isCancelled && hub.ready && !hub.changingSource && session.token == hub.source?.token
                && !hub.needsConnection && hub.preferences.value.autoConnect && hub.wrist.paired
                && (job != .history || hub.training.controllableLive == nil)
        }
        guard stillCurrent() else { return false }
        var transferred = true
        if job == .history {
            // Join the initial transfer before notification work. A cold launch
            // can receive its completion while an unrelated job is still opening.
            guard hub.training.isReady || hub.training.restoring else { return false }
            transferred = await hub.backgroundHistory(for: session)
            guard stillCurrent() else { return false }
        }
        await hub.alerts.refreshPermission()
        guard stillCurrent() else { return false }
        if job == .alarm { hub.wake.refresh() }
        await hub.drainFinished(session)
        guard stillCurrent() else { return false }
        let refreshed = await hub.rescore(job == .history ? .backgroundSync : .background, reconcile: false)
        guard stillCurrent() else { return false }
        await hub.schedule()
        guard stillCurrent() else { return false }
        if job == .refresh { await hub.maintain(session) }
        guard stillCurrent() else { return false }
        await hub.live.drain()
        guard stillCurrent() else { return false }
        await hub.live.widgetPublisher.drain()
        return transferred && refreshed && stillCurrent()
    }
}

/// A lock or scene transition can occur before the selected source is known.
/// A cold BG job by itself never requests this full reschedule.
struct BackgroundHandoff {
    private var pending = false
    mutating func request() { pending = true }
    mutating func take(ready: Bool, switching: Bool, foreground: Bool) -> Bool {
        if foreground { pending = false }
        guard pending, ready, !switching else { return false }
        pending = false
        return true
    }
}

/// Capture only scheduling inputs. Expiration can arrive off the main queue,
/// even before the shared launch task finishes opening a library.
struct BackgroundPlan: Sendable {
    typealias Job = ApplicationServices.Job
    typealias Update = @Sendable (Job, Date?) -> Void
    let quiet, isolated, enabled, ready, paired: Bool
    let alarm: Date?
    let historyMinutes: Int

    var canRestore: Bool { ready && enabled && paired && !quiet && !isolated }

    func fillMissing(_ existing: Set<String>, update: Update) {
        guard canRestore else { return }
        for job in Job.allCases where !existing.contains(job.rawValue) {
            if job == .alarm && (alarm ?? .distantPast) <= .now { continue }
            apply(only: job, update: update)
        }
    }

    func apply(only delivered: Job?, now: Date = .now, update: Update) {
        guard !quiet, !isolated, ready || delivered != nil else { return }
        for job in Job.allCases where delivered == nil || job == delivered {
            guard enabled, !ready || paired else {
                update(job, nil)
                continue
            }
            // An existing delivery is the only evidence available on a cold
            // launch. Retry its identifier alone until pairing can be checked.
            switch job {
            case .alarm:
                let retry = now.addingTimeInterval(600)
                guard ready else { update(job, retry); continue }
                guard let alarm, alarm > now else { update(job, nil); continue }
                update(job, max(retry, alarm.addingTimeInterval(-1800)))
            case .history:
                update(job, now.addingTimeInterval(TimeInterval(historyMinutes * 60)))
            case .refresh:
                update(job, now.addingTimeInterval(3 * 3600))
            }
        }
    }

    static func submit(_ job: Job, _ date: Date?) {
        guard let date else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: job.rawValue)
            return
        }
        let request: BGTaskRequest
        if job == .alarm {
            request = BGAppRefreshTaskRequest(identifier: job.rawValue)
        } else {
            let processing = BGProcessingTaskRequest(identifier: job.rawValue)
            processing.requiresNetworkConnectivity = false
            processing.requiresExternalPower = false
            request = processing
        }
        request.earliestBeginDate = date
        do { try BGTaskScheduler.shared.submit(request) }
        catch { Diagnostics.log("Scheduling \(job.rawValue) failed") }
    }
}

/// One winner owns both the retry and completion. Do not await a cancelled
/// operation here: prepare() may still be shared with a foreground launch.
final class BackgroundJob: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: BackgroundPlan?
    init(_ plan: BackgroundPlan) { pending = plan }

    func refresh(_ plan: BackgroundPlan) {
        lock.withLock { if pending != nil { pending = plan } }
    }

    private func claim() -> BackgroundPlan? {
        lock.withLock {
            defer { pending = nil }
            return pending
        }
    }

    @MainActor func begin(_ job: ApplicationServices.Job, update: @escaping BackgroundPlan.Update,
                          complete: @escaping @Sendable (Bool) -> Void,
                          operation: @escaping @MainActor @Sendable () async -> Bool) -> @Sendable () -> Void {
        let work = Task { @MainActor in
            guard !Task.isCancelled else { return }
            let result = await operation()
            guard let plan = self.claim() else { return }
            plan.apply(only: job, update: update)
            complete(result)
        }
        return {
            guard let plan = self.claim() else { return }
            work.cancel()
            plan.apply(only: job, update: update)
            complete(false)
        }
    }
}

private final class SystemDelivery: @unchecked Sendable {
    let task: BGTask
    init(_ task: BGTask) { self.task = task }

    @MainActor func install(_ job: ApplicationServices.Job) {
        let services = ApplicationServices.shared
        let delivery = BackgroundJob(services.backgroundPlan)
        task.expirationHandler = delivery.begin(job, update: BackgroundPlan.submit, complete: { success in
            self.task.expirationHandler = nil
            self.task.setTaskCompleted(success: success)
        }, operation: { await services.run(job, delivery: delivery) })
    }
}

final class NOOPDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        application.shortcutItems = [IconAction.heart.item, IconAction.workout.item]
        for job in ApplicationServices.Job.allCases {
            BGTaskScheduler.shared.register(forTaskWithIdentifier: job.rawValue, using: .main) { task in
                // Registration uses .main. Install synchronously, before work can start.
                let delivery = SystemDelivery(task)
                MainActor.assumeIsolated { delivery.install(job) }
            }
        }
        Diagnostics.shared.start()
        if let restored = options?[.bluetoothCentrals] as? [String],
           restored.contains("com.openwhoop.ble.central") {
            Task { await ApplicationServices.shared.restoreCentral() }
        }
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if let value = response.notification.request.content.userInfo["url"] as? String,
           let url = URL(string: value), let route = ExternalRoute(url: url) {
            Task { @MainActor in ApplicationServices.shared.hub.openExternal(route) }
        }
        completionHandler()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                              withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler(Self.presentation(notification.request.content))
    }

    nonisolated static func presentation(_ content: UNNotificationContent) -> UNNotificationPresentationOptions {
        if content.interruptionLevel == .passive { return [.list] }
        return content.sound == nil ? [.banner, .list] : [.banner, .list, .sound]
    }
}
