#if os(iOS)
import SwiftUI
import ReceiptLiftFeature
import Combine
import NoopPhase34Core
import StrandDesign
import StrandAnalytics
import WhoopStore
import UserNotifications

/// A manual workout republishes the same reference after every accepted HR sample. External surfaces need
/// immediate start/end transitions, not another lifecycle callback for every mutation of that same session.
enum WorkoutLifecycleProjection {
    static func identity(_ workout: AppModel.ActiveWorkout?) -> ObjectIdentifier? {
        workout.map(ObjectIdentifier.init)
    }

    /// The workout's Start and End edges.
    @MainActor static func edges(of model: AppModel) -> AnyPublisher<ObjectIdentifier?, Never> {
        model.$activeWorkout
            .map(WorkoutLifecycleProjection.identity)
            .removeDuplicates()
            .dropFirst()
            .eraseToAnyPublisher()
    }

    /// The running workout's heart-rate readings, nil while none runs. The first is sent from inside the Start assignment.
    @MainActor static func readings(of model: AppModel) -> AnyPublisher<Int?, Never> {
        model.$activeWorkout.map { workout -> AnyPublisher<Int?, Never> in
            guard let workout else { return Just<Int?>(nil).eraseToAnyPublisher() }
            return workout.$currentBPM.eraseToAnyPublisher()
        }.switchToLatest().eraseToAnyPublisher()
    }

    /// Run an external-surface drive once the assignment behind it has happened. `@Published` sends from
    /// `willSet` and `onReceive` runs its closure inside that call, so a drive made there still saw the model from before the
    /// edge: the Start drive went out as a heart-rate drive, and the workout's own request waited for a later reading, often
    /// after the phone was locked, where ActivityKit refuses it. On the next main-queue turn the workout is there and the
    /// request is made while the app is still in front. A dispatched block rather than a scheduler on the publisher:
    /// SwiftUI may resubscribe an `onReceive` publisher when the body is rebuilt, and a delivery in flight would go with it.
    @MainActor static func afterAssignment(_ drive: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { drive() }
    }
}

@main
struct StrandiOSApp: App {
    @StateObject private var receiptLift: NoopReceiptLiftIntegration
    @StateObject private var model: AppModel
    @StateObject private var health: HealthKitBridge
    @StateObject private var alarmMode: SmartAlarmAdaptiveModeStore
    @StateObject private var alarmRuntime: SmartAlarmRuntimeController
    @StateObject private var router = NavRouter()
    @State private var liveActivity = LiveActivityController()
    @State private var workoutProjection = WorkoutLiveProjectionCache()
    /// The strap-went-quiet verdict the activity was last driven with, so the check below drives it only when it changes.
    @State private var activityHeartRateWasStale = false
    @State private var externalSurface: ExternalSurfaceProjection?
    /// Cold-start splash. App-struct `@State` is created once per process, so warm starts never see it again.
    @State private var splashActive = NoopSplashView.shouldShowOnLaunch
    @State private var externalPublicationWorker: ExternalPublicationWorker
    private let sourcePrivacyCleanupCoordinator: SourcePrivacyCleanupCoordinator
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppearanceMode.storageKey) private var appearanceRaw = AppearanceMode.system.rawValue
    @AppStorage(ChartStyle.storageKey) private var chartStyleRaw = ChartStyle.titanium.rawValue
    @AppStorage(UnitPrefs.liveActivityKey) private var liveHeartRateBannerEnabled = true
    @AppStorage(UnitPrefs.workoutLiveActivityKey) private var workoutBannerEnabled = true
    @AppStorage(LiftLiveActivityPreference.defaultsKey) private var liftBannerEnabled = true

    @MainActor
    init() {
        #if DEBUG
        DemoDayHarness.applyLaunchArgsIfNeeded()
        #endif
        WidgetSnapshot.assertGroupProvisioned()
        ScheduledDebugExport.register()
        UNUserNotificationCenter.current().delegate = NotificationPresenter.shared

        // Restore the durable HealthKit scoring journal and close the Repository publication fence BEFORE
        // AppModel schedules launch's initial refresh. Otherwise a process killed after HealthKit import could
        // relaunch, publish the imported HRV/RHR immediately, and only calculate its Recovery moments later.
        _ = HealthKitScoringCoordinator.shared

        let model = AppModel()
        MetricKitLog.shared.attach(to: model.live)
        _ = HistoricalSyncBackgroundTaskRegistrar.install(
            snapshot: { [weak model] in
                model?.ble.historicalSyncBackgroundSnapshot()
            },
            requestSync: { [weak model] in
                model?.ble.requestSync(.periodic) ?? false
            }
        )
        model.ble.setHistoricalSyncBackgroundStateDidChange {
            HistoricalSyncBackgroundTaskRegistrar.refresh()
        }
        let receiptLift = NoopReceiptLiftIntegration(model: model)
        model.discardLiftForDeletedSource = { [weak receiptLift] owner in receiptLift?.discardSource(owner) }
        model.hasActiveReceiptLift = { [weak receiptLift] in receiptLift?.coordinator?.hasActiveSession == true }
        model.notificationSessionRestorationReady = { [weak receiptLift, weak model] in
            guard let receiptLift, let model else { return false }
            return receiptLift.isNotificationSourceReady && receiptLift.notificationSourceContext == model.repo.notificationSourceContext
        }
        ActiveSessionGate.isActive = { [weak model] in model?.hasActiveWorkoutSession == true }
        // The Pause / Resume button on the workout's Live Activity runs in this process. The workout was restored by
        // `AppModel.init`, so a request that woke a relaunched app is applied here, before the first frame.
        WorkoutPauseCommand.apply = { [weak model] paused in
            model?.applyWorkoutPauseRequest(paused) ?? false
        }
        WorkoutPauseCommand.drain()
        // Widgets colour heart rate by the wearer's own zones: hand them the maximum now and on every profile change.
        WidgetPersonalZonesSync.start(profile: model.profile)
        _receiptLift = StateObject(wrappedValue: receiptLift)
        let alarmMode = SmartAlarmAdaptiveModeStore(legacy: model.behavior)
        let alarmRuntime = SmartAlarmRuntimeController(model: model, modeStore: alarmMode)
        SmartAlarmBackgroundTaskRegistrar.install(alarmRuntime)
        _model = StateObject(wrappedValue: model)
        _alarmMode = StateObject(wrappedValue: alarmMode)
        _alarmRuntime = StateObject(wrappedValue: alarmRuntime)
        let workoutProjectionCache = WorkoutLiveProjectionCache()
        _workoutProjection = State(initialValue: workoutProjectionCache)
        let healthBridge = HealthKitBridge(
            repo: model.repo,
            appleDeviceId: model.appleDeviceId,
            noopDeviceId: model.deviceId
        )
        let cleanupCoordinator = SourcePrivacyCleanupCoordinator(
            storeProvider: { [repo = model.repo] in
                await repo.storeHandle()
            },
            healthKitBridge: healthBridge
        )
        sourcePrivacyCleanupCoordinator = cleanupCoordinator
        _ = SourcePrivacyCleanupBackgroundTaskRegistrar.install(
            recover: { [weak model, weak healthBridge, cleanupCoordinator] in
                // BG execution may resume a process with a fresh `.unknown` bridge. Read the existing
                // grant first, but never request new permissions while the app is backgrounded.
                await healthBridge?.refreshAuthIfPreviouslyGranted(requestNewTypes: false)
                await model?.recoverPendingSourceTransition()
                guard let model,
                      let store = await model.repo.storeHandle() else {
                    return
                }
                do {
                    let latestTransition = try await store.latestSourceTransitionRecovery()
                    guard SourcePrivacyCleanupIndependentDrainPolicy.shouldDrain(
                        latestTransition: latestTransition
                    ) else { return }
                    _ = try await cleanupCoordinator.drainOldestUnresolved()
                } catch let error as SourcePrivacyCleanupCoordinatorError {
                    SourcePrivacyCleanupBackgroundTaskRegistrar.scheduleRetry(
                        for: error
                    )
                } catch {
                    SourcePrivacyCleanupBackgroundTaskRegistrar.schedule(.ready)
                }
            },
            pendingState: { [repo = model.repo] in
                guard let store = await repo.storeHandle() else {
                    throw SourcePrivacyCleanupCoordinatorError.storeUnavailable
                }
                let now = Date()
                let candidates = try await store.sourcePrivacyCleanupDrainCandidates(
                    now: now,
                    limit: 100
                )
                return SourcePrivacyCleanupBackgroundState.pendingState(
                    for: candidates.first,
                    now: now
                )
            }
        )
        model.attachSourcePrivacyCleanupDrain { [cleanupCoordinator] cleanupWorkId in
            do {
                try await cleanupCoordinator.drain(cleanupWorkId: cleanupWorkId)
            } catch let error as SourcePrivacyCleanupCoordinatorError {
                await MainActor.run {
                    SourcePrivacyCleanupBackgroundTaskRegistrar.scheduleRetry(for: error)
                }
                if SourcePrivacyCleanupTransitionHandoffPolicy.completesTransition(
                    after: error
                ) {
                    return
                }
                throw error
            }
        }
        let liveActivityController = LiveActivityController()
        let sinkLifecycle = IOSVerifiedSinkLifecycle(liveActivity: liveActivityController)
        model.attachVerifiedSinkLifecycle(sinkLifecycle)
        let worker = ExternalPublicationWorker(
            dependencies: ExternalPublicationWorkerDependencies(
                leaseNext: { owner, now, leaseDuration, preferredDestination in
                    guard let store = await model.repo.storeHandle() else {
                        throw HistoricalPipelineRuntimeError.storeUnavailable
                    }
                    return try await store.leaseNextExternalPublication(
                        owner: owner,
                        now: now,
                        leaseDuration: leaseDuration,
                        preferredDestination: preferredDestination)
                },
                applyEvent: { key, event, now in
                    guard let store = await model.repo.storeHandle() else {
                        throw HistoricalPipelineRuntimeError.storeUnavailable
                    }
                    return try await store.applyExternalPublicationEvent(
                        idempotencyKey: key, event: event, now: now)
                },
                loadBundle: { contextId, generation in
                    guard let store = await model.repo.storeHandle() else {
                        throw HistoricalPipelineRuntimeError.storeUnavailable
                    }
                    return try await store.verifiedExternalProjectionBundle(
                        contextId: contextId, generation: generation)
                },
                publishWidget: { bundle in
                    guard let expected = model.repo.activeVerifiedSinkContextId else {
                        return .superseded
                    }
                    return try await WidgetSnapshot.publish(
                        from: model,
                        verifiedBundle: bundle,
                        expectedActiveContextId: expected)
                },
                publishLiveActivity: { bundle in
                    let projection = bundle.projection
                    let surface = ExternalSurfaceProjection(projection)
                    guard let expected = model.repo.activeVerifiedSinkContextId else {
                        return .superseded
                    }
                    return try await LiveActivityFeed.current(
                        model: model, projections: workoutProjectionCache, liveActivity: liveActivityController
                    ).publishVerified(
                        liveActivityController,
                        projection: projection,
                        expectedActiveContextId: expected,
                        recovery: surface.recovery,
                        effort: surface.effort(todayStrain: { model.repo.canonicalStrain(for: $0) }))
                },
                publishHealthKitWriteOnly: { payload in
                    guard let store = await model.repo.storeHandle() else {
                        throw HistoricalPipelineRuntimeError.storeUnavailable
                    }
                    let eligible = try await store.eligibleHealthKitMutationDaysBatched(
                        contextId: payload.contextId,
                        deviceId: payload.deviceId,
                        days: payload.changedDays,
                        analysisGeneration: payload.analysisGeneration
                    )
                    guard let restricted = try payload.restricted(to: eligible) else {
                        return .superseded
                    }
                    try await healthBridge.publishExactHealthKit(payload: restricted)
                    try await store.recordHealthKitMutationDeliveryIdentitySafe(
                        contextId: payload.contextId,
                        deviceId: payload.deviceId,
                        days: restricted.changedDays,
                        analysisGeneration: restricted.analysisGeneration,
                        now: Date()
                    )
                    return .published
                },
                publishWatch: { _ in
                    // project.yml has no watchOS target. This row is intentionally
                    // non-applicable, not a fake write.
                    return .notApplicable
                },
                classifyError: { error in
                    if let error = error as? ExactPublicationError {
                        switch error {
                        case .authorizationUnavailable:
                            return PipelineFailureClassification(
                                code: "authorization_unavailable", disposition: .blocked)
                        case .storeUnavailable:
                            return PipelineFailureClassification(
                                code: "store_unavailable", disposition: .retryable)
                        case .invalidTimeZone:
                            return PipelineFailureClassification(
                                code: "invalid_time_zone", disposition: .permanent)
                        }
                    }
                    if error is WidgetPublicationError {
                        return PipelineFailureClassification(code: "widget_sink_write_failed", disposition: .retryable)
                    }
                    if error is LiveActivityPublicationError {
                        return PipelineFailureClassification(code: "live_activity_sink_failed", disposition: .retryable)
                    }
                    if let error = error as? ExternalPublicationWorkerError {
                        switch error {
                        case .destinationUnavailable, .payloadMissingOrMismatched:
                            return PipelineFailureClassification(
                                code: String(describing: error),
                                disposition: .permanent
                            )
                        case .bundleMissing, .projectionMismatch, .leaseRenewalFailed:
                            return PipelineFailureClassification(
                                code: String(describing: error),
                                disposition: .retryable
                            )
                        }
                    }
                    return PipelineFailureClassification(
                        code: String(describing: error),
                        disposition: .retryable
                    )
                },
                pruneCompleted: {
                    guard let store = await model.repo.storeHandle() else {
                        throw HistoricalPipelineRuntimeError.storeUnavailable
                    }
                    _ = try await store.pruneCompletedVerifiedProjections()
                },
                report: { message in
                    NSLog("NOOP external publication: %@", message)
                },
                now: Date.init
            )
        )
        model.attachExternalPublicationWorker(worker)
        _liveActivity = State(initialValue: liveActivityController)
        _health = StateObject(wrappedValue: healthBridge)
        _externalPublicationWorker = State(initialValue: worker)
        _ = HistoricalScoringBackgroundTaskRegistrar.install(
            drainHealthImport: {
                // A BG launch begins with a fresh `.unknown` bridge. Recover an existing grant without
                // showing a permission sheet, then replay only the already-journaled import window.
                await healthBridge.refreshAuthIfPreviouslyGranted(requestNewTypes: false)
                return await healthBridge.drainPendingDurableSync()
            },
            drainHealthScoring: {
                await Self.drainCommittedHealthScoring(
                    model: model,
                    liveActivity: liveActivityController,
                    workoutProjection: workoutProjectionCache,
                    externalPublicationWorker: worker
                )
            },
            healthImportPending: {
                healthBridge.hasPendingDurableSync
            },
            healthScoringPending: {
                HealthKitScoringCoordinator.shared.pending != nil
            },
            runHistorical: {
                await model.runHistoricalScoringBackgroundTask()
            },
            cancelWork: {
                await model.cancelHistoricalScoringBackgroundTask()
            },
            runEffortRescore: {
                await model.runEffortRescoreForBackgroundTask()
            },
            effortRescorePending: {
                await model.effortRescoreIsPending()
            }
        )
    }

    private var workoutBPMUpdates: AnyPublisher<Int?, Never> {
        WorkoutLifecycleProjection.readings(of: model)
    }

    private func driveLiveActivity(_ source: LiveActivityDriveSource, connected: Bool? = nil, workoutReading: Int? = nil) {
        LiveActivityFeed.current(
            model: model, projections: workoutProjection, liveActivity: liveActivity,
            connected: connected, workoutReading: workoutReading
        ).update(
            liveActivity, source: source,
            recovery: externalSurface?.recovery,
            effort: externalSurface?.effort(todayStrain: { model.repo.canonicalStrain(for: $0) }),
            verifiedContextId: externalSurface?.contextId,
            verifiedProjectionGeneration: externalSurface?.generation)
    }

    private func refreshExternalSurface() {
        externalSurface = model.repo.verifiedHealthProjection.map(ExternalSurfaceProjection.init)
    }

    @MainActor
    private func schedulePrivacyCleanupIfPending() async {
        guard let store = await model.repo.storeHandle(),
              let candidates = try? await store.sourcePrivacyCleanupDrainCandidates(
                  now: Date(),
                  limit: 100
              ) else { return }
        let now = Date()
        let state = SourcePrivacyCleanupBackgroundState.pendingState(
            for: candidates.first,
            now: now
        )
        SourcePrivacyCleanupBackgroundTaskRegistrar.schedule(state, now: now)
    }

    @MainActor
    private func drainOldestSourcePrivacyCleanup() async {
        do {
            guard let store = await model.repo.storeHandle() else { return }
            let latestTransition = try await store.latestSourceTransitionRecovery()
            guard SourcePrivacyCleanupIndependentDrainPolicy.shouldDrain(
                latestTransition: latestTransition
            ) else { return }
            _ = try await sourcePrivacyCleanupCoordinator.drainOldestUnresolved()
        } catch let error as SourcePrivacyCleanupCoordinatorError {
            SourcePrivacyCleanupBackgroundTaskRegistrar.scheduleRetry(for: error)
        } catch {
            SourcePrivacyCleanupBackgroundTaskRegistrar.schedule(.ready)
        }
    }

    @MainActor
    private func resumeBlockedWork(includeHealthKit: Bool) async {
        guard let store = await model.repo.storeHandle() else { return }
        _ = try? await store.resumeEnvironmentalBlockedHistoricalAnalysisWork(now: Date())
        _ = try? await store.resumeEnvironmentalBlockedExternalPublications(
            destinations: [.widget, .liveActivity],
            now: Date()
        )
        if includeHealthKit, health.auth == .authorized {
            _ = try? await store.resumeEnvironmentalBlockedExternalPublications(
                destinations: [.healthKit],
                now: Date()
            )
        }
        await model.resumeEnvironmentalBlockedHistoricalWorkAndDrain()
    }

    @MainActor
    private static func drainCommittedHealthScoring(
        model: AppModel,
        liveActivity: LiveActivityController,
        workoutProjection: WorkoutLiveProjectionCache,
        externalPublicationWorker: ExternalPublicationWorker
    ) async -> Bool {
        let scoring = HealthKitScoringCoordinator.shared
        await scoring.runAndWait(
            analyze: { window in
                let range = HealthKitAnalysisRange(window: window)
                return await model.intelligence.analyzeRecentForPublication(
                    maxDays: range.maxDays,
                    startOffset: range.startOffset,
                    refreshRepository: false,
                    verifyDurableRecovery: { results in
                        await IntelligenceRecoveryPersistenceReceipt.verify(
                            results: results,
                            reconciledDays: range.reconciledDays(),
                            repository: model.repo
                        ).complete
                    }
                )
            },
            publish: { _ in
                await publishCommittedHealthScoring(
                    model: model,
                    liveActivity: liveActivity,
                    workoutProjection: workoutProjection,
                    externalPublicationWorker: externalPublicationWorker
                )
            }
        )
        return scoring.pending == nil
    }

    @MainActor
    private static func publishCommittedHealthScoring(
        model: AppModel,
        liveActivity: LiveActivityController,
        workoutProjection: WorkoutLiveProjectionCache,
        externalPublicationWorker: ExternalPublicationWorker
    ) async -> Bool {
        guard await model.repo.refresh(days: 1) else { return false }
        let surface = model.repo.verifiedHealthProjection.map(ExternalSurfaceProjection.init)
        LiveActivityFeed.current(model: model, projections: workoutProjection, liveActivity: liveActivity).update(
            liveActivity, source: .scoring,
            recovery: surface?.recovery,
            effort: surface?.effort(todayStrain: { model.repo.canonicalStrain(for: $0) }),
            verifiedContextId: surface?.contextId,
            verifiedProjectionGeneration: surface?.generation)
        _ = await WidgetSnapshot.publish(from: model)
        await externalPublicationWorker.signal()
        return true
    }

    /// Drain the crash-safe HealthKit → Intelligence handoff. The scoring coordinator retains the widest
    /// committed window until its exact analysis completes, every newly calculated Recovery is verified in
    /// durable storage, and Repository/Home/widgets publish while the HealthKit import lease and Repository
    /// fence exclude every newer writer or unrelated refresh.
    @MainActor
    private func drainCommittedHealthScoring() async {
        // A HealthKit observer wake mid-run would rescore a multi-day window off screen, the sustained
        // background CPU iOS kills for. The scoring journal stays pending and the next foreground drain
        // picks it up.
        guard !ActiveSessionWorkPolicy.shouldDeferWhileOffScreen(
            sessionActive: model.hasActiveWorkoutSession,
            appIsActive: !RescoreBackgroundPolicy.isBackgrounded) else { return }
        let completed = await Self.drainCommittedHealthScoring(
            model: model,
            liveActivity: liveActivity,
            workoutProjection: workoutProjection,
            externalPublicationWorker: externalPublicationWorker
        )
        if completed { refreshExternalSurface() }
        #if DEBUG
        if CommandLine.arguments.contains("--noop-sleep-sync-probe") {
            await DebugSleepSyncProbe.export(repo: model.repo, health: health,
                                            intelligence: model.intelligence, sequence: 100)
        }
        #endif
    }

    #if DEBUG
    private var coachShellQARequested: Bool {
        #if targetEnvironment(simulator)
        CommandLine.arguments.contains("--noop-coach-shell-qa")
        #else
        false
        #endif
    }

    private var workoutRefinementQARequested: Bool {
        #if targetEnvironment(simulator)
        CommandLine.arguments.contains("--demo-seed") && CommandLine.arguments.contains(where: { $0.hasPrefix("--workout-review=") })
        #else
        false
        #endif
    }
    @ViewBuilder private var workoutRefinementQARoute: some View {
        #if targetEnvironment(simulator)
        WorkoutRefinementQA()
        #endif
    }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                #if DEBUG
                if coachShellQARequested {
                    RootTabView()
                } else if CommandLine.arguments.contains("--noop-coach-cards-qa") {
                    // Synthetic preview engine only: every widget-card kind, no model, no repository, no database.
                    LocalCoachPreviewHost(screen: LocalCoachScreen.chat.rawValue)
                } else if CommandLine.arguments.contains("--noop-widget-gallery") {
                    // Widget-card design-system gallery: synthetic data only (`--noop-widget-gallery-section <name>`).
                    WidgetGalleryView()
                } else if let coachIndex = CommandLine.arguments.firstIndex(of: "--noop-coach-preview"),
                   CommandLine.arguments.indices.contains(coachIndex + 1) {
                    LocalCoachPreviewHost(screen: CommandLine.arguments[coachIndex + 1])
                } else if let previewIndex = CommandLine.arguments.firstIndex(of: "--noop-lift-preview"),
                   CommandLine.arguments.indices.contains(previewIndex + 1) {
                    ReceiptLiftPreviewView(screen: CommandLine.arguments[previewIndex + 1])
                } else if AppleDemoSeeder.requested && CommandLine.arguments.contains("--noop-lift-integration-qa") {
                    NavigationStack { WorkoutsView() }
                } else if workoutRefinementQARequested {
                    workoutRefinementQARoute
                } else if let component41Shot = Component41QAShot.requestedKind {
                    Component41QAShot(kind: component41Shot)
                } else if AppleDemoSeeder.devicesQARequested {
                    NavigationStack { DevicesView() }
                } else if CommandLine.arguments.contains("--noop-health-monitor-qa") {
                    NavigationStack { HealthView() }
                } else if CommandLine.arguments.contains("--storage-recovery-qa") {
                    StorageView()
                } else {
                    iOSRootView()
                }
                #else
                iOSRootView()
                #endif
            }
                .contentSurfacePresentation(.flat)
                // UX-06: the quiet selection everywhere, including the shell's sheets and covers outside the tab view.
                .segmentedPillSelectionStyle(.quiet)
                .background(StrandPalette.appCanvas.ignoresSafeArea())
                .overlay {
                    if splashActive { NoopSplashView { splashActive = false } }
                }
                .personalHRZones(model.profile)
                .environmentObject(model)
                .environmentObject(model.ble)
                .environmentObject(model.live)
                .environmentObject(model.repo)
                .environmentObject(model.profile)
                .environmentObject(model.behavior)
                .environmentObject(alarmMode)
                .environmentObject(alarmRuntime)
                .environmentObject(model.intelligence)
                .environmentObject(model.coach)
                .environmentObject(model.localCoach)
                .environmentObject(health)
                .environmentObject(router)
                .environmentObject(receiptLift)
                .task(id: model.repo.notificationSourceContext) { [receiptLift, model] in
                    await receiptLift.selectCurrentSource()
                    NotificationCoordinator.shared.workoutPlans = { [weak receiptLift, weak model] in
                        guard let receiptLift, let model, receiptLift.isNotificationSourceReady,
                              receiptLift.notificationSourceContext == model.repo.notificationSourceContext else { return [] }
                        return receiptLift.coordinator?.notificationPlans.map {
                            NotificationWorkoutPlan(id: $0.id, plannedAt: $0.plannedAt,
                                completedSessionID: $0.completedSessionID, hasExplicitTime: $0.hasExplicitTime, revision: $0.revision)
                        } ?? []
                    }
                    await NotificationCoordinator.shared.start()
                }
                .task {
                    #if DEBUG
                    guard CommandLine.arguments.contains("--noop-sleep-sync-probe") else { return }
                    await DebugSleepSyncProbe.runInitialSeries(
                        repo: model.repo,
                        health: health,
                        intelligence: model.intelligence
                    )
                    #endif
                }
                .environmentObject(UpdateStore.shared)
                .environment(\.stressNudgeCenter, model.stressNudgeCenter)
                .preferredColorScheme(AppearanceMode.resolve(appearanceRaw).colorScheme)
                .chartStyle(chartStyleRaw)
                .onChange(of: liveHeartRateBannerEnabled) { _, _ in driveLiveActivity(.lifecycle) }
                .onChange(of: workoutBannerEnabled) { _, _ in driveLiveActivity(.lifecycle) }
                .onChange(of: liftBannerEnabled) { _, _ in receiptLift.coordinator?.refreshLiveActivity() }
                .onReceive(model.live.$heartRate) { _ in
                    if model.activeWorkout == nil { driveLiveActivity(.passiveHR) }
                }
                .onReceive(workoutBPMUpdates) { reading in
                    WorkoutLifecycleProjection.afterAssignment { driveLiveActivity(.workoutHR, workoutReading: reading) }
                }
                .onReceive(model.live.$connected) { driveLiveActivity(.connectivity, connected: $0) }
                // A pause or resume (or the workout starting to finish) reaches the Lock Screen and the Dynamic Island at
                // once, not on the next heart-rate tick, so the activity and the app never disagree about whether the
                // workout is running or can be paused.
                .onReceive(model.$workoutPauseEdge.dropFirst()) { _ in
                    liveActivity.noteWorkoutPauseEdge()
                    driveLiveActivity(.pauseEdge)
                }
                // A strap that stops sending publishes nothing, so nothing would ever tell the activity its reading has gone
                // stale. The app decides that on a clock (`LiveWorkoutSignals.heartRateIsStale`, the rule its own tiles use)
                // and the activity is rewritten when the verdict changes, through the same throttle bypass a pause edge uses.
                .onReceive(Timer.publish(every: 5, on: .main, in: .common).autoconnect()) { _ in
                    let stale = model.activeWorkout != nil && LiveActivityFeed.current(
                        model: model, projections: workoutProjection, liveActivity: liveActivity).heartRateIsStale
                    guard stale != activityHeartRateWasStale else { return }
                    activityHeartRateWasStale = stale
                    guard model.activeWorkout != nil else { return }
                    liveActivity.noteWorkoutPauseEdge()
                    driveLiveActivity(.timer)
                }
                .onReceive(model.live.$connectSettled.removeDuplicates().dropFirst()) { settled in
                    guard settled != 0 else { return }
                    Task { await model.correctSeededWhoopModelIfNeeded() }
                }
                .onReceive(WorkoutLifecycleProjection.edges(of: model)) { identity in
                    WorkoutLifecycleProjection.afterAssignment {
                        if identity == nil { workoutProjection.reset() }
                        driveLiveActivity(identity == nil ? .endEdge : .startEdge)
                        WidgetSnapshot.publishLive(from: model)
                    }
                }
                .onReceive(model.repo.$refreshSeq.dropFirst()) { _ in
                    guard scenePhase == .active else { return }
                    refreshExternalSurface()
                    Task { await WidgetSnapshot.publish(from: model) }
                }
                .onReceive(TodayDayBoundaryScheduler.shared.$presentationGeneration.dropFirst()) { _ in
                    guard scenePhase == .active else { return }
                    // The midnight/04:00 transition can be purely temporal: no store row needs to change for
                    // Home, widget, and Live Activity day labels to become stale. Publish from the same boundary
                    // source that invalidated Today instead of waiting for the next sync.
                    refreshExternalSurface()
                    driveLiveActivity(.dayBoundary)
                    Task { await WidgetSnapshot.publish(from: model) }
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: HealthKitSyncPublication.name,
                        object: HealthKitScoringCoordinator.shared)
                ) { _ in
                    Task { @MainActor in
                        await drainCommittedHealthScoring()
                    }
                }
                .onReceive(model.repo.$verifiedHealthProjection.dropFirst()) { projection in
                    // A context the App Group token does not name supersedes every verified write until it is repaired.
                    Task { await model.repairVerifiedSinkIfContextMoved(to: projection?.contextId) }
                    guard scenePhase == .active else { return }
                    refreshExternalSurface()
                    driveLiveActivity(.projection)
                    WidgetSnapshot.publishLive(from: model)
                }
                // These publishers send from willSet. Build the composite widget snapshot after assignment,
                // then check the current app/session state and the sink's existing source fences at delivery.
                .onReceive(model.live.$batteryPct.dropFirst()) { _ in
                    WorkoutLifecycleProjection.afterAssignment {
                        guard WidgetLivePublicationContext.shouldPublish(
                            sceneIsActive: UIApplication.shared.applicationState == .active,
                            hasActiveWorkout: model.activeWorkout != nil
                        ) else { return }
                        WidgetSnapshot.publishLive(from: model)
                    }
                }
                .onReceive(model.live.$connected.dropFirst()) { _ in
                    WorkoutLifecycleProjection.afterAssignment {
                        guard WidgetLivePublicationContext.shouldPublish(
                            sceneIsActive: UIApplication.shared.applicationState == .active,
                            hasActiveWorkout: model.activeWorkout != nil
                        ) else { return }
                        WidgetSnapshot.publishLive(from: model)
                    }
                }
                .onReceive(model.$bpm.dropFirst()) { _ in
                    WorkoutLifecycleProjection.afterAssignment {
                        guard WidgetLivePublicationContext.shouldPublish(
                            sceneIsActive: UIApplication.shared.applicationState == .active,
                            hasActiveWorkout: model.activeWorkout != nil
                        ) else { return }
                        guard WidgetSnapshot.HRPublishThrottle.admit() else { return }
                        WidgetSnapshot.publishLive(from: model)
                    }
                }
                .onReceive(NotificationCenter.default.publisher(for: PendingIntents.didAppend)) { _ in
                    guard scenePhase == .active else { return }
                    model.drainPendingIntents()
                }
                .onOpenURL { url in
                    if url.scheme == "noop", url.host == "coach" {
                        router.openCoach()
                    } else if url.host == "import-health" {
                        model.handleHealthImportURL(url)
                    } else if let link = WorkoutDeepLink(url: url) {
                        switch link {
                        case .activeRun:
                            // A stale Live Activity link must not open an empty workout screen.
                            if model.activeWorkout != nil { router.openActiveWorkout() }
                        case .activeLift:
                            router.openActiveLift()
                        }
                    }
                }
                .task {
                    #if DEBUG
                    // The synthetic screenshot route does not use HealthKit or background publication.
                    guard !workoutRefinementQARequested else { return }
                    // `--noop-qa-route live-workout`: a workout in flight first, which the shell then opens the way
                    // "Return to workout" does.
                    if QARoute.requested == .liveWorkout || QARoute.requested == .workoutMinimized {
                        model.seedDemoLiveWorkout(QARoute.liveWorkoutScenario)
                    }
                    #endif
                    // SwiftUI does not guarantee an initial scenePhase onChange edge. Arm the clock owner on
                    // first mount so a continuously-foregrounded fresh launch still invalidates at midnight
                    // and 04:00. Scene changes continue to re-arm it through the lifecycle bridge below.
                    TodayDayBoundaryScheduler.shared.setActive(
                        scenePhase == .active,
                        repository: model.repo)
                    if scenePhase == .active { model.drainPendingIntents() }
                    refreshExternalSurface()
                    alarmRuntime.start()
                    await health.refreshAuthIfPreviouslyGranted(
                        requestNewTypes: scenePhase == .active
                    )
                    _ = await health.drainPendingDurableSync()
                    await model.recoverPendingSourceTransition()
                    await drainOldestSourcePrivacyCleanup()
                    await schedulePrivacyCleanupIfPending()
                    await drainCommittedHealthScoring()
                    await externalPublicationWorker.signal()
                    #if DEBUG
                    if CommandLine.arguments.contains("--noop-whoop4-alarm-test") {
                        await DebugWhoop4AlarmProbe.run(model: model)
                    }
                    if CommandLine.arguments.contains("--component41-live-qa") {
                        await liveActivity.startComponent41QA(
                            paused: CommandLine.arguments.contains("--component41-live-qa-paused"))
                    }
                    #endif
                }
                .onReceive(
                    NotificationCenter.default.publisher(
                        for: UIApplication.protectedDataDidBecomeAvailableNotification
                    )
                ) { _ in
                    #if DEBUG
                    guard !workoutRefinementQARequested else { return }
                    #endif
                    Task { @MainActor in
                        await health.refreshAuthIfPreviouslyGranted(
                            requestNewTypes: scenePhase == .active
                        )
                        _ = await health.drainPendingDurableSync()
                        await drainCommittedHealthScoring()
                        await model.recoverPendingSourceTransition()
                        await drainOldestSourcePrivacyCleanup()
                        await schedulePrivacyCleanupIfPending()
                        await resumeBlockedWork(includeHealthKit: health.auth == .authorized)
                        await externalPublicationWorker.signal()
                    }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            #if DEBUG
            guard !workoutRefinementQARequested else { return }
            #endif
            model.setApplicationActiveOptimized(phase == .active)
            if phase == .active {
                Task { await NotificationCoordinator.shared.reconcileSchedules() }
                model.drainPendingIntents()
                WorkoutPauseCommand.drain()
                // ActivityKit refuses a request made from the background, so a missed one is asked again the moment the app
                // is in front.
                refreshExternalSurface()
                driveLiveActivity(.foreground)
                alarmRuntime.handleForeground()
                // A historical offload holds the strap link for about a minute and suspends the realtime-HR
                // keep-alive re-arm while it runs (BLEManager `guard !backfilling`). Unlocking mid-workout
                // would therefore open a gap in the live HR stream, so the foreground catch-up waits for the
                // next periodic sync.
                if model.activeWorkout == nil {
                    model.ble.requestSync(.foreground)
                }
                Task {
                    let trace = PerformanceTrace.begin("foreground_refresh")
                    defer { PerformanceTrace.end(trace) }
                    await health.refreshAuthIfPreviouslyGranted()
                    await model.recoverPendingSourceTransition()
                    await drainOldestSourcePrivacyCleanup()
                    await schedulePrivacyCleanupIfPending()
                    await resumeBlockedWork(includeHealthKit: false)
                    await resumeBlockedWork(includeHealthKit: health.auth == .authorized)
                    await health.foregroundCatchUp()
                    // Observer delivery can be suspended or its notification can land before this view's
                    // subscription is active. Foreground is the second deterministic drain, not a blind widget
                    // publish: wait for the durable scoring journal to settle first, then publish the snapshot.
                    await drainCommittedHealthScoring()
                    await externalPublicationWorker.signal()
                    _ = await WidgetSnapshot.publish(from: model)
                }
            } else if phase == .background {
                receiptLift.coordinator?.applicationDidEnterBackground()
                HistoricalSyncBackgroundTaskRegistrar.refresh()
                Task {
                    await schedulePrivacyCleanupIfPending()
                    await externalPublicationWorker.signal()
                    _ = await WidgetSnapshot.publish(from: model)
                }
                Task { await ShortcutHealthExport.writeIfEnabled(repo: model.repo) }
            }
        }
    }
}

private struct iOSRootView: View {
    @AppStorage("noop.onboarded") private var onboarded = false
    @AppStorage("noop.lastSeenChangelogVersion") private var lastSeenChangelog = ""
    @AppStorage("noop.acceptedTermsVersion") private var acceptedTerms = ""
    @State private var showWhatsNew = false

    var body: some View {
        shell
    }

    private var shell: some View {
        ZStack {
            RootTabView()
            if !onboarded {
                OnboardingWizard(onFinished: {
                    onboarded = true
                    lastSeenChangelog = AppChangelog.currentVersion
                })
                .transition(.opacity)
                .zIndex(1)
            }
            if acceptedTerms != Terms.currentVersion {
                TermsGateView(onAccept: { acceptedTerms = Terms.currentVersion })
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: onboarded)
        .animation(.easeInOut(duration: 0.35), value: acceptedTerms)
        // Onboarding, the terms gate and "What's New" all sit between launch and the tab shell. A restored
        // workout waits for them to finish rather than stacking a sheet on top.
        .blocksAutoPresent(while: showWhatsNew || !onboarded || acceptedTerms != Terms.currentVersion)
        .sheet(isPresented: $showWhatsNew) {
            WhatsNewView(onClose: {
                lastSeenChangelog = AppChangelog.currentVersion
                showWhatsNew = false
            })
        }
        .onAppear {
            showWhatsNewIfDue()
            UpdateStore.shared.seedWhatsNewIfNeeded()
        }
        .onChange(of: acceptedTerms) { _, _ in showWhatsNewIfDue() }
    }

    private func showWhatsNewIfDue() {
        if onboarded && acceptedTerms == Terms.currentVersion
            && lastSeenChangelog != AppChangelog.currentVersion
        {
            showWhatsNew = true
        }
    }
}
#endif
