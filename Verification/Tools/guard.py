#!/usr/bin/env python3
"""3.0 source contracts. Behavioral evidence comes from the companion test suites.

Run from the repository root. Requires only the Python standard library.
"""
from __future__ import annotations

import json
from pathlib import Path
import plistlib
import re
import sys

ROOT = Path(__file__).resolve().parents[2]
MODULES = "Bluetooth Breathe Coach DeviceTools Health Import Insights Journal Logic Metrics Pipeline Storage Training".split()


def package(name: str) -> str:
    return f"Modules/NOOP{name}/Sources/NOOP{name}/"


def transparent_png(path):
    """An indexed PNG uses a tRNS alpha table, not an RGBA header."""
    if path.is_symlink() or path.stat().st_size > 8 << 20:
        return False
    raw = path.read_bytes()
    if not raw.startswith(b"\x89PNG\r\n\x1a\n") or raw[12:16] != b"IHDR" or len(raw) < 33:
        return False
    if raw[25] in (4, 6):
        return True
    if raw[25] != 3:
        return False
    start = 33
    while start + 12 <= len(raw):
        length = int.from_bytes(raw[start:start + 4], "big")
        end = start + length + 12
        if end > len(raw):
            return False
        kind = raw[start + 4:start + 8]
        if kind == b"tRNS":
            return 0 in raw[start + 8:end - 4]
        if kind in (b"IDAT", b"IEND"):
            break
        start = end
    return False


class Audit:
    def __init__(self, root=ROOT):
        self.root = root
        self.errors = []
        self.cache = {}
        self.contracts = 0
        self.domains = {}
        self.domain = ""

    def check(self, truth, description):
        self.contracts += 1
        self.domains[self.domain] = self.domains.get(self.domain, 0) + 1
        if not truth:
            self.errors.append(f"{self.domain} - {description}")

    def read(self, name):
        if name not in self.cache:
            path = self.root / name
            if not path.is_file() or path.is_symlink() or self.root not in path.resolve().parents:
                self.check(False, f"missing or redirected file {name}")
                return ""
            text = path.read_text(encoding="utf-8")
            text = re.sub(r'/\*.*?\*/|(?m:^\s*//[^\n]*)', '', text, flags=re.S)
            self.cache[name] = re.sub(r'\s+', ' ', text).strip()
        return self.cache[name]

    def ordered(self, path, *parts):
        text = self.read(path)
        offset = 0
        for part in parts:
            index = text.find(part, offset)
            self.check(index >= 0, f"{path} missing or misplaced {part!r}")
            if index < 0:
                return
            offset = index + len(part)

    def tests(self, file, *names):
        folder, tail = file.split("/", 1)
        path = f"Tests/{tail}" if folder == "Tests" else f"Modules/NOOP{folder}/Tests/NOOP{folder}Tests/{tail}"
        source = self.read(path + ".swift")
        for name in names:
            prefix = "" if name.startswith("test") else r"@Test\b[^{}]*?"
            self.check(re.search(prefix + r"\bfunc " + re.escape(name) + r"\(", source),
                       f"missing {name} in {path}")

    def check_files(self):
        self.domain = "app, privacy and resources"
        for name in MODULES:
            folder = self.root / f"Modules/NOOP{name}"
            self.check((folder / "Package.swift").is_file() and any((folder / "Tests").rglob("*.swift")),
                       f"missing NOOP{name} package or tests")
            self.check(f"path: Modules/NOOP{name}" in self.read("project.yml"), f"NOOP{name} product root missing")
        project = self.read("project.yml")
        for value in ["SWIFT_STRICT_CONCURRENCY: complete", "SWIFT_TREAT_WARNINGS_AS_ERRORS: YES",
                      'TARGETED_DEVICE_FAMILY: "1"', "PRODUCT_BUNDLE_IDENTIFIER: com.eastonplace.noop ",
                      "PRODUCT_BUNDLE_IDENTIFIER: com.eastonplace.noop.widgets "]:
            self.check(value in project, f"missing {value.strip()}")
        def plist(path):
            return plistlib.loads((self.root / path).read_bytes())
        app = plist("App/Resources/Info.plist")
        for key in ["NSSupportsLiveActivities", "NSHealthUpdateUsageDescription", "NSHealthShareUsageDescription",
                    "NSBluetoothAlwaysUsageDescription", "NSLocationWhenInUseUsageDescription"]:
            self.check(app.get(key), f"{key} missing")
        self.check("bluetooth-central" in app["UIBackgroundModes"], "lost BLE background mode")
        self.check("com.noopapp.noop.smartalarm" in app["BGTaskSchedulerPermittedIdentifiers"], "alarm lost")
        primary = plist("App/Resources/NOOP.entitlements")
        extension = plist("Extension/NOOPWidgets.entitlements")
        group = "com.apple.security.application-groups"
        self.check(primary[group] == extension[group] == ["$(APP_GROUP_ID)"], "app group mismatch")
        self.check(primary.get("com.apple.developer.healthkit") and
                   primary.get("com.apple.developer.healthkit.background-delivery") and
                   "com.apple.developer.healthkit" not in extension, "Health entitlement boundary changed")
        self.check(plist("App/Resources/PrivacyInfo.xcprivacy").get("NSPrivacyTracking") is False, "tracking enabled")
        self.check(self.read("App/Core/SampleData.swift").startswith("#if targetEnvironment(simulator)") and
                   self.read("App/Core/SampleData.swift").endswith("#endif"), "demo must be simulator-only")
        self.ordered("App/Core/Launch.swift", "#if targetEnvironment(simulator)", '"--demo-seed"',
                     "#else", "self.fixture = nil", "self.quiet = false", "#endif")
        resources = self.root / package("Training") / "Resources"
        items = json.loads((resources / "library.json").read_text())
        photos = {item["image"] for item in items}
        self.check(1324 <= len(items) == len({item["id"] for item in items}) == len(photos), "exercise inventory")
        self.check(photos == {p.name for p in (resources / "Moves").glob("*.png")}, "missing or orphaned Lift art")
        opaque = [name for name in sorted(photos) if not transparent_png(resources / "Moves" / name)]
        self.check(not opaque, f"{len(opaque)} Lift images missing transparency, first 3 {opaque[:3]}")

    def check_contracts(self):
        ble, store, pipe = (package(name) for name in ("Bluetooth", "Storage", "Pipeline"))
        self.domain = "radio ownership, clock and wake fallback"
        self.ordered(ble + "Radio.swift", "restored.removeValue(forKey: device)",
                     "attach(p, link: link, inherited: p.state == .connected)",
                     "if inherited && notifying", "states[channel] = .disabling",
                     "guard !notifying else { return .ignore }", "states[channel] = .rearming",
                     "peripheral.delegate === self", "case .disable: peripheral.setNotifyValue(false, for: c)",
                     "guard p === peripheral, ownsLink", "case .enable: p.setNotifyValue(true, for: c)",
                     "case .listening where channel < 10: emit(.listening(link, channel))")
        self.tests("Bluetooth/RestorationTests", "inheritedSubscriptionsRequireFreshPositiveConfirmation",
                   "ordinaryLinksAndInactiveCharacteristicsNeverRequestOff",
                   "failedOffAndLateCallbacksCannotConfirmAnotherChannelOrAttempt")
        self.ordered(ble + "Transactions.swift", "guard current === c", "seconds.isFinite",
                     "a.att && a.matched", "a.clockVerified", "req.origin == bytes[h + 3]", "guard result == 1")
        self.ordered("App/Services/Alerts.swift", "try await center.add(next)", "let actual = await center.pendingNotificationRequests()",
                     "alarms.isSubset(of: ids)", "center.removePendingNotificationRequests")
        self.tests("Bluetooth/SessionTests", "proofRequiresCompleteSubscriptionOriginChannelAndATT",
                   "reselectRejectsStaleCallbacksEvenForSameUUID", "invalidVerificationCannotUnlockControl",
                   "alarmMustReadBackExactTargetAndConfirmWrite", "clockSkewAbortsAlarm", "noConfirmationWithoutClock")
        self.tests("Tests/Native/AppTests", "alarmDoesNotLoseItsFallbackOnAnAmbiguousWrite")
        self.tests("Tests/Native/SurfaceTests", "aSourceChangeCannotCancelThePhoneWakeBackup")

        self.domain = "durable Bluetooth history and source switching"
        self.ordered(ble + "Offload.swift", "self.ready === c, c.history === transfer", "try await save(batch)",
                     "guard self.ready === c, c.history === transfer", "self.enqueue(c, [.acknowledge(token)]",
                     "transfer.confirmed.insert(token).inserted", "onSyncProgress?")
        self.ordered(store + "HealthStore.swift", "func write<T>", "try db.transaction",
                     "guard try currentToken() == token", "return try action()")
        self.ordered(store + "Samples.swift", "return try write(token)", "existing.data(1) == digest", "INSERT INTO sample")
        self.ordered("App/Core/Hub.swift", "try await oldClient?.quiesce()", "try await source.check()",
                     "SourceSession.activate(next", "await retireSurfaces()", "try await bind(session")
        self.tests("Storage/TransactionTests", "receiptAndCursorAreAtomicAndReplaySafe",
                   "sourceABARejectsDelayedCallbacksAndWrongHardware")
        self.tests("Bluetooth/SessionTests", "onlyDurableDistinctConfirmedBoundariesAdvanceProgress",
                   "quiesceSurfacesLateFailureAndRetriesOriginalBatchesInOrder", "whoop4LiveFloodDoesNotFillOrExtendHistory")
        self.tests("Pipeline/BacklogTests", "offlineReturnSpanningCutoverAndSixDaysOfSamples")

        self.domain = "score protection, Strain and migration"
        self.ordered(store + "HealthStore.swift", "ATTACH DATABASE ? AS legacy", "?mode=ro")
        self.ordered(store + "Summaries.swift", "legacy.dailyMetric", "guard old.int(0) == 0, value.model == summary.model",
                     "throw StorageError.protectedRecord", "INSERT OR REPLACE INTO day")
        self.ordered(pipe + "Scoring.swift", "var frontier = try await ScoringFrontier(",
                     "guard let key = frontier.next()", "try await frontier.changed(", "remaining: frontier.remaining")
        self.ordered(pipe + "ScoringFrontier.swift", "clock.start(options.modelStart)",
                     "resume.reversed().filter { $0 >= options.modelStart && $0 <= lastKey }",
                     "batch.editedDays.filter { $0 >= options.modelStart && $0 <= lastKey }",
                     "max(adoption, clock.start(of: range.lowerBound))",
                     "max(adoption, clock.shifted(day, by: 1))", "model: MetricsEngine.modelID")
        self.ordered(pipe + "Readings.swift", "case .strain:", "strain.map { $0 * 0.21 }")
        self.ordered(package("Logic") + "Preferences.swift",
                     'case .strain, .trainingLoad: strain100 ? "/100" : ""',
                     "case .strain, .trainingLoad: strain100 ? value * 100 / 21 : value",
                     "(key == .strain || key == .trainingLoad) && strain100 ? 0 : key.precision")
        self.tests("Logic/PairedTrendTests", "trainingLoadFollowsStrainDisplayScale")
        self.tests("Pipeline/FlowTests", "sensorsToDayAndReceiptAreAtomicAndOlderScoresStayPut")
        self.tests("Storage/CompatibilityTests", "v62KeepsScoresEditsNotesAndTransport")
        self.tests("Storage/UpgradeTests", "interruptedSelectionKeepsDurableOwnerAndRequiresExplicitConnection",
                   "deferredCleanupSurvivesCompletedJournalAndCommittedWAL")
        self.tests("Logic/TargetTests", "testCrossingRequiresFreshProgressOnTheSameGoal")

        self.domain = "bounded live receipt retirement"
        self.ordered(package("Storage") + "LiveReceiptCleanup.swift", "try Task.checkCancellation()",
                     "store.cleanSlice(", "await Task.yield()", "guard try currentToken() == token",
                     "seq BETWEEN ? AND ? AND source=? AND scanned=1 AND lastTs<?",
                     "raw IS NULL AND cursor IS NULL AND (id GLOB 'live.*' OR id GLOB 'battery.*')",
                     "deleted = try write(token)", "try Task.checkCancellation()",
                     r"DELETE FROM receipt NOT INDEXED WHERE \(eligible)")
        self.tests("Storage/LiveReceiptCleanupTests", "cleanupOnlyExpiresAnalyzedLiveOrBatteryReceipts",
                   "cleanupResumesWithinSnapshotThenRevisitsDeferredRows")
        self.domain = "workout recovery and replay-safe controls"
        self.ordered("App/Core/Hub.swift", "await configureTraining(session)", "await training.prepareForLaunch()",
                     "reconcileWorkoutRadio()", "wrist.radio?.holdAutomaticHistory(false)", "ready = true",
                     "self.reconcileWorkoutRadio()", "self.wrist.radio?.holdAutomaticHistory(false)",
                     "let active = !ending && training.controllableLive != nil", "wrist.radio?.setWorkout(active)",
                     "func backgroundHistory", "training.controllableLive == nil", "await wrist.backgroundSync()")
        self.ordered("App/Core/Hub.swift", "ready = true", "if !changingSource { bindingFinished?() }",
                     "changingSource = false", "bindingFinished?()", "func setForeground", "wrist.radio?.setBackground(!active)",
                     "guard let source, ready else")
        self.ordered("App/Core/NOOPApp.swift", "hub.bindingFinished =", "handoff.request()",
                     "handoff.take(ready: hub.ready, switching: hub.changingSource, foreground: hub.foreground)",
                     "func restoreCentral()", "CBManager.authorization == .allowedAlways", "await prepare()",
                     "self.hub.source?.token == owner", "self.backgroundPlan.fillMissing(existing",
                     "guard pending, ready, !switching", "ready && enabled && paired && !quiet && !isolated",
                     "where !existing.contains(job.rawValue)", 'restored.contains("com.openwhoop.ble.central")')
        self.tests("Tests/Native/LateBindingTests", "backgroundBeforeStartupOrWhileSwitchingWaitsForFinalBindingOnce",
                   "foregroundBeforeBindingCancelsPendingHandoff", "restorationFillsOnlyMissingRequestsOnAnEligibleSource")
        self.ordered("App/Core/NOOPApp.swift", "func stillCurrent()", "job != .history || hub.training.controllableLive == nil",
                     "await hub.backgroundHistory(for: session)")
        self.tests("Training/RecoveryControlsTests", "interruptedReviewNeedsPhoneConfirmationBeforeExternalResume",
                   "restoredReviewHasNoRadioOwnerButPausedWorkoutRetainsIt")
        self.ordered("App/Core/NOOPApp.swift", "await prepare()", "hub.live.accept(", "try await hub.training.perform(")
        self.ordered("App/Services/LiveCoordinator.swift", "expected == active.controlToken", "$0.attributes.sourceKey == sourceKey")
        self.tests("Training/ActivityControlsTests", "actionReplayAndRestTransitionsSurviveProcessReplacement",
                   "unsuccessfulExternalCommandCanRetryFromSameScreen")
        self.tests("Training/LaunchTests", "launchRecoversActiveDraftBeforeReturning",
                   "idleLaunchJoinsMigrationAndHydrationWithoutDoubleReads")
        self.tests("Training/StorageTests", "completionCanRetryAfterTerminationWithoutMutatingHistory")
        self.tests("Tests/UI/TrainingJourneyTests", "testLogSetThenRestorePausedLift", "testStartPauseReviewSaveFromToday")

        self.domain = "consent, Shortcut lifetime and diagnostics"
        self.ordered("App/Core/Hub.swift", "private func connectHealth", "!needsConnection",
                     "!session.store.isIsolated", "health = HealthBridge(")
        self.ordered(package("Health") + "Exporter.swift", "options.enabled.contains(.workout)",
                     "authorized.contains(.workout)", "options.permits(", "authorized.intersection(HealthFeed.signals)")
        self.ordered("App/Intents/ShortcutSession.swift", "func verify()", "requiresReconnect()", "try await source.check()",
                     "isProtectedDataAvailable", "hub.ready", "!hub.needsConnection", "hub.source?.store === source.store")
        self.ordered("App/Intents/ExportSyncIntent.swift", ".requiresLocalDeviceAuthentication", "ShortcutSession.capture()",
                     "requestConfirmation(", "try await context.verify()", "try await context.verify()", "let file = IntentFile(")
        self.tests("Health/ProjectionTests", "rejectedOrPreConsentWorkoutsStayPrivate", "readConsentCannotAuthorizeAnExport",
                   "pendingRouteSurvivesRestartWithoutDuplicatingWorkout", "workoutReviewIsReadOnlyAndChecksTimingAndScope")
        self.tests("Tests/Native/Intents/ShortcutTests", "authenticatedActions", "oneTimeDraftBoundToSourceGenerationAndExpiration")
        self.tests("Tests/Native/Intents/ShortcutSyncTests", "cancellationAndReturningToSameSourceNeverReuseConsent",
                   "foreignLibraryTokenAndSubstitutedRegistryAreRefusedBeforeConfirmation")
        diagnostics = self.read("App/Services/Diagnostics.swift")
        self.check(not re.search(r"URLSession|uploadTask|jsonRepresentation|dictionaryRepresentation", diagnostics),
                   "retain aggregate local diagnostics only")
        self.domain = "widget privacy, stale signals, accessibility and rendering"
        self.ordered("App/Core/Hub.swift", "func refreshSurfaces()", "guard ready, !needsConnection", "live.widgets")
        self.ordered("App/Services/LiveCoordinator.swift", "func widgets(", "guard !testing", "settings.live.widgets else",
                     "widgetPublisher.publish(")
        self.ordered("App/Services/WidgetPublisher.swift", "func publish(", "settings.live.widgets",
                     "scope.vitals && settings.live.sharesWidgetVitals", "bpm: visible ?", "trace: visible ?",
                     "if scope.coach && settings.live.details && settings.showCoach", "session.check()", "self.scope == scope", ".save(snapshot")
        self.ordered("Shared/WidgetCache.swift", "func save(", "scope == current", "scope.vitals ||", "scope.coach ||",
                     "payload.write(", "func read(", "record.scope == current")
        self.ordered("Shared/ActivityFace.swift", "func pulse(", "if context.hasReading, let bpm = context.state.bpm",
                     ".privacySensitive()", "func clock(", "self.state = state.checkingPulse(at: now, for: kind)",
                     "self.isStale = isStale || now >= expiry",
                     "var hasReading: Bool { !state.paused && restEnd == nil && !isStale && state.bpm != nil }")
        self.ordered("App/Core/AppContent.swift", "old.view.accessibilityElementsHidden = true", "old.view.isHidden = true",
                     "child.view.isHidden = false", "child.view.accessibilityElementsHidden = false")
        self.tests("Tests/Native/WidgetTests", "withdrawingSharingRemovingDetailsOrChangingSourceRejectsLateWrites",
                   "publisherReopensWithSharingRevokedAndDoesNotPollWidgetKit",
                   "snapshotHasIndependentMidnightPulseAndBriefExpiry", "tilesLinkToVisibleDataAndSetupWithoutImplicitConsent",
                   "liveReadingAndRestHaveDifferentLifetimes", "staleWorkoutPulseLeavesClockDistanceAndControlsIntact",
                   "pausedWorkoutKeepsItsClockLabelWithAndWithoutSharedDistance", "rapidLiveCommandsOnlyDebounceTheSameVersion",
                   "externalRoutesReturnToTodayAndRespectExplicitJournalDates",
                   "grantChangeCancelsPendingWritesAndNeverSharesVitalsByDefault")
        self.ordered("App/Core/Hub.swift", "func choose(", "await live.end()", "live.widgetPublisher.issue == nil",
                     "SourceSession.activate(next, in: source.store)")
        self.ordered("App/Services/LiveCoordinator.swift", "func armPulseExpiry(",
                     "let kind = current?.attributes.kind", "state.pulseDeadline(for: kind)",
                     "Task.sleep(", "revision == self.generation", "tile.id == tileID",
                     "previous.pulseDeadline(for: kind) == deadline", "previous.checkingPulse(at: Date(), for: kind)",
                     "guard clean.bpm == nil", "expiryTarget: tileID")
        self.ordered("App/Services/LiveCoordinator.swift", "candidate.checkingPulse(at: Date(), for: attributes.kind)",
                     "ActivityContent(state: state, staleDate: state.expires(for: attributes.kind))")
        self.tests("Tests/Native/SurfaceTests", "aLateReadingAfterOffWristCannotBringBackALiveNumber",
                   "restoredStrapWithSameIDStartsWithNoSharingAndKeepsOldPreferences",
                   "separateLibraryHasNoInheritedIdentityOrPermissions")
        self.tests("Tests/UI/ChartTests", "testChartPaintsImmediatelyAfterRepeatedTabReturns",
                   "testChartPaintsAfterHiddenTabsAreReclaimed", "testLinkedSignalsSurviveZoomAndReturnToHeartRate")
        self.tests("Tests/UI/HistoryTests", "testChangingADayUpdatesEveryVisibleTabAndKeepsTheCalendarComplete",
                   "testMissedNightReviewRequiresAnExplicitSaveAndSurvivesRestart")


def main():
    audit = Audit()
    audit.check_files()
    audit.check_contracts()
    for failure in audit.errors[:20]:
        print(failure, file=sys.stderr)
    if audit.errors:
        return 1
    for name, count in audit.domains.items():
        print(f"PASS  {name} ({count})")
    print(f"Passed {audit.contracts} source and inventory checks. Run package, native and UI tests separately.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
