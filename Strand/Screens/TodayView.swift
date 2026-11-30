import SwiftUI
import StrandDesign
import StrandAnalytics
import WhoopStore
import Foundation

// MARK: - Control Center (the home dashboard), HomeDensity rewrite
//
// The owner's complaint was "cards then random space". This rebuild is a tight,
// GAPLESS dashboard grid: one column of uniform sections, every gap == NoopMetrics.gap,
// every section break == NoopMetrics.sectionGap, equal margins from ScreenScaffold.
//
// Composition (top → bottom):
//   (a) HERO, full-width HStack that fills the width EQUALLY: RecoveryRing (left card)
//               + InsightCard "Today's Synthesis" (right card). No lone card, no gap.
//   (b) METRICS, one adaptive LazyVGrid of fixed-104pt StatTiles (Recovery, Strain,
//               Sleep, HRV, RHR, SpO2, Respiratory, Steps, Weight, Calories) each with
//               a 14-day sparkline so the grid tiles perfectly with no empty cells.
//   (c) LAST WORKOUTS, the SAME adaptive grid of fixed-104pt workout StatTiles.
//   (d) DATA SOURCES, one full-width NoopCard footer of SourceBadges + counts.
//
// Sparse series (weight) fall back to ALL history so a tile never shows an empty
// state when data exists. Only locked StrandDesign components are used.

/// #762: carries the hero ring ROW's measured width up so `scoreHeroRow` can size the three rings off the
/// real available width WITHOUT wrapping them in a height-clamped GeometryReader. The old GeometryReader was
/// pinned to `.frame(height: 150)`; once a Charge/Sleep ring also showed a provenance badge (the two-line
/// SourceBadge + ScoreStatePill block), the column's intrinsic height climbed past 150 and the fixed frame
/// CLIPPED it, so the badge under the Sleep ring overlapped the content below (the reported overlap glitch).
/// Measuring width via a zero-impact background reader instead lets the row self-size in height, so it grows
/// to fit the rings + labels + badges and never clips. Reduce keeps the max, ignoring any 0 default.
private struct HeroRingRowWidthKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

/// #829 follow-up: the Today HR chart's frame in the day-swipe gesture's coordinate space, published by a
/// zero-impact background reader on the chart. The page-level day-swipe uses it as a MASK: a drag that
/// STARTS inside this frame belongs to the chart's own pinch/pan/double-tap gestures, so a chart pan can
/// never also flip the day underneath it. Both the gesture's locations and this frame are measured in the
/// SAME named space, so plain rect containment is layout-direction safe (no leading/trailing or
/// alignment-guide math to break under RTL). The frame is content-relative (the named space scrolls with
/// the content), so scrolling never churns the preference; it only re-publishes on a real layout change.
/// When the chart leaves the tree (the sparse-day empty card) no view emits, the value falls back to
/// `.null`, and `.null.contains(_:)` is always false, so the mask disarms itself.
private struct HRChartFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .null
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        if !next.isNull { value = next }
    }
}

/// A value-fed leaf for Today's largest above-the-fold card. Repository/model observation stays in
/// `TodayView`; a refresh now rebuilds this subtree only when these rendered values change, rather than
/// giving the card direct access to either long-lived observable object.
private struct TodayPillarSnapshotCard: View {
    let recovery: Double?
    let recoveryAccent: Color
    let recoveryState: String
    let strain: Double?
    let strainState: String
    let sleep: Double?
    let sleepState: String
    let glance: String
    let workoutIsActive: Bool
    let onRecovery: () -> Void
    let onStrain: () -> Void
    let onSleep: () -> Void
    let onWorkout: () -> Void

    var body: some View {
        PaperCard(padding: 12) {
            VStack(spacing: 8) {
                HStack(alignment: .top, spacing: 6) {
                    pillar("Recovery", value: recovery, accent: recoveryAccent,
                           state: recoveryState, action: onRecovery)
                    pillar("Strain", value: strain, accent: StrandPalette.strainAccent,
                           range: 0...21, format: { String(format: "%.1f", $0) },
                           state: strainState, action: onStrain)
                    pillar("Sleep", value: sleep, accent: StrandPalette.sleepAccent,
                           state: sleepState, action: onSleep)
                }
                Divider().overlay(StrandPalette.hairline)
                HStack(spacing: 8) {
                    NavigationLink { WorkoutsView() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "figure.run")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(StrandPalette.textPrimary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Today at a glance")
                                    .font(StrandFont.micro.weight(.semibold))
                                    .foregroundStyle(StrandPalette.textPrimary)
                                Text(glance)
                                    .font(StrandFont.footnote)
                                    .foregroundStyle(StrandPalette.textSecondary)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(StrandPalette.textTertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Button(workoutIsActive ? "Open" : "Start", action: onWorkout)
                        .font(StrandFont.caption.weight(.semibold))
                        .foregroundStyle(StrandPalette.link)
                        .buttonStyle(.plain)
                        .accessibilityLabel(workoutIsActive ? "Open active workout" : "Start workout")
                }
            }
        }
    }

    private func pillar(_ label: LocalizedStringKey, value: Double?, accent: Color,
                        range: ClosedRange<Double> = 0...100,
                        format: @escaping (Double) -> String = { "\(Int($0.rounded()))" },
                        state: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 5) {
                if let value {
                    ScoreRing(value: value, range: range, accent: accent,
                              size: NoopMetrics.trioRingDiameter,
                              lineWidth: NoopMetrics.trioRingLineWidth, format: format)
                } else {
                    ZStack {
                        Circle().stroke(StrandPalette.inset, lineWidth: NoopMetrics.trioRingLineWidth)
                        Text("—").font(StrandFont.ringScoreSmall).foregroundStyle(StrandPalette.textTertiary)
                    }
                    .frame(width: NoopMetrics.trioRingDiameter, height: NoopMetrics.trioRingDiameter)
                }
                Text(label)
                    .font(StrandFont.caption.weight(.semibold))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(state).font(StrandFont.micro).foregroundStyle(StrandPalette.textTertiary).lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Immutable, value-fed inputs for the paper Today sections. Repository refreshes still re-evaluate the
/// small root to schedule the correct loads, but SwiftUI can now retain each section when the values it
/// actually renders are byte-identical. This is deliberately UI-shaped rather than a copy of Repository:
/// a changed raw row which produces the same rendered tiles must not rebuild charts, cards, and grids.
private struct TodayScreenSnapshot: Equatable {
    struct Hero: Equatable {
        let pillars: [TodayPillarModel]
        let glance: String
        let showsWorkoutAction: Bool
    }

    struct Heart: Equatable {
        let samples: [HRTrackPoint]
        let restingHR: Double?
    }

    struct Stress: Equatable {
        let hours: [Double?]
        let value: Double?
        let nowHour: Int
        let dateContext: StressModuleDateContext
        let presentationMode: StressPresentationMode
        let baselineBuilding: Bool
    }

    struct Health: Equatable {
        let tiles: [HealthDashboardTileModel]
    }

    let hero: Hero
    let heart: Heart
    let stress: Stress
    let health: Health
}

/// The only paper hero leaf that observes the workout command owner. Its broad publication scope is kept
/// here because the active-workout affordance must flip immediately; the rest of Today remains value-fed.
private struct TodaySnapshotHeroSection: View {
    @EnvironmentObject private var model: AppModel
    let snapshot: TodayScreenSnapshot.Hero
    let onPillar: (String) -> Void
    let onOpenWorkouts: () -> Void
    let onStartWorkout: () -> Void
    let onOpenActiveWorkout: () -> Void

    var body: some View {
        let workoutIsActive = model.activeWorkout != nil
        TodayHeroCard(
            pillars: snapshot.pillars,
            glance: snapshot.glance,
            workoutIsActive: workoutIsActive,
            showsWorkoutAction: snapshot.showsWorkoutAction,
            onPillar: onPillar,
            onOpenWorkouts: onOpenWorkouts,
            onWorkoutAction: workoutIsActive ? onOpenActiveWorkout : onStartWorkout
        )
    }
}

private struct TodaySnapshotHeartSection: View, @preconcurrency Equatable {
    let snapshot: TodayScreenSnapshot.Heart
    let onOpen: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.snapshot == rhs.snapshot }

    var body: some View {
        HRLiveModuleCard(samples: snapshot.samples, restingHR: snapshot.restingHR,
                         timeLabel: TodayView.paperClockLabel, onOpen: onOpen)
    }
}

private struct TodaySnapshotStressSection: View, @preconcurrency Equatable {
    let snapshot: TodayScreenSnapshot.Stress
    let onOpen: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.snapshot == rhs.snapshot }

    var body: some View {
        StressModuleCard(hours: snapshot.hours, value: snapshot.value, nowHour: snapshot.nowHour,
                         presentationMode: snapshot.presentationMode,
                         baselineBuilding: snapshot.baselineBuilding,
                         dateContext: snapshot.dateContext,
                         onOpen: onOpen)
    }
}

private struct TodaySnapshotHealthSection: View, @preconcurrency Equatable {
    let snapshot: TodayScreenSnapshot.Health
    let onTile: (String) -> Void
    let onShowAll: () -> Void
    let onDataSources: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.snapshot == rhs.snapshot }

    var body: some View {
        HealthDashboardCard(tiles: snapshot.tiles, onTile: onTile, onShowAll: onShowAll,
                            onDataSources: onDataSources)
    }
}

struct TodayView: View {
    @EnvironmentObject var repo: Repository
    // PERF (scroll stutter): TodayView deliberately does NOT observe `LiveState` directly. A connected
    // strap publishes `LiveState` ~1 Hz (heart rate + each R-R packet), and an `@EnvironmentObject live`
    // here would invalidate the ENTIRE Today `body` on every tick, re-evaluating the scene backdrop, the
    // three rings, every sparkline tile, the HR chart and the cards while the user is mid-scroll, which is
    // the reported jank. Instead the handful of regions that actually show live values (the top-bar
    // recording light, the "syncing history" note, the strap battery + sync rows) are extracted into small
    // leaf subviews that each own their OWN `@EnvironmentObject live`, so a 1 Hz tick only re-renders those
    // dots/rows, never the rest of the dashboard. The memoized derivations below already absorbed the
    // EXPENSIVE recomputes; this removes the cheap-but-constant view-tree re-evaluation flood on top.
    //
    // #755 FIX-3 (DEFERRED, note only, not done): a `repo.refreshSeq` bump still re-evaluates the WHOLE
    // Today `body` (TodayView observes `repo` via @EnvironmentObject, and every section reads it). #755's
    // fixes 1+2 cut the bump FREQUENCY hard (a multi-chunk backfill now coalesces to a handful of refreshes,
    // and the Repository diff-guard already drops no-op bumps), so the per-bump full-body re-eval is no
    // longer a STORM, that was the scroll-stutter root cause and it is addressed. A true fix-3 (stop a
    // single bump re-evaluating the full body) would mean extracting each section, heroSection,
    // heartRateTrendSection, the Key-Metrics grid, yourCardsSection, workoutsSection, sourcesSection, into
    // its own leaf view that reads ONLY the @State snapshot loadAll commits (sparks / restScore / hrPoints /
    // workouts / provenanceByMetric / the your-cards values) plus the specific `repo`-derived values it
    // needs (displayDay, selectedDayKey, repo.today) passed in as plain values, so the parent no longer
    // re-renders them on every `repo` change, exactly the leaf-isolation pattern used for LiveState above,
    // but for `repo`. That touches 10+ sections and dozens of `repo.*` references; doing it minimally is not
    // possible without risking the reactivity regressions #755 warns about (a 7.0.3-class subtle break that
    // passes clean tests), so it is left as a follow-up rather than rushed in alongside the load-path fix.
    @EnvironmentObject var profile: ProfileStore
    @EnvironmentObject var router: NavRouter
    /// The stable command owner captured by a zero-layout leaf below. Do not turn this back into an
    /// `@EnvironmentObject`: AppModel publishes at workout/HR cadence and Today only needs it for commands
    /// plus the already-isolated active-workout surface.
    @State private var appModel: AppModel?
    private var model: AppModel {
        guard let appModel else {
            preconditionFailure("TodayView rendered before AppModelReferenceCapture supplied AppModel")
        }
        return appModel
    }
    /// The "update ringer", the bell in the top bar opens this inbox; dismissed Today cards post into it.
    @EnvironmentObject var updateStore: UpdateStore

    // Imperial/Metric display preference (D#103). Only the Weight tile carries a convertible unit here.
    @AppStorage(UnitPrefs.systemKey) private var unitSystemRaw = UnitSystem.metric.rawValue
    private var unitSystem: UnitSystem { UnitSystem(rawValue: unitSystemRaw) ?? .metric }
    // Day-cycle scene backdrop (#698). Default ON. When the user turns it off in Settings → Appearance,
    // Today drops the SceneScreenBackground and falls back to the plain dark surfaceBase canvas. The
    // cards already sit on an opaque canvas, so readability is unchanged either way.
    @AppStorage(SceneBackgroundPrefs.enabledKey) private var showDayCycleBackground = true
    // Strain display scale (#268), drives the Strain tile's value + caption. Display-only.
    @AppStorage(UnitPrefs.effortScaleKey) private var effortScaleRaw = EffortScale.whoop.rawValue
    private var effortScale: EffortScale { UnitPrefs.resolveEffortScale(effortScaleRaw) }

    // Editable Key-Metrics layout (#251), an ordered list of the enabled tiles, persisted display-only.
    // Empty/unset shows the full default order. The "Edit" affordance on the section opens a local sheet.
    @AppStorage(KeyMetricPrefs.layoutKey) private var keyMetricsRaw = ""
    @State private var showingMetricsEditor = false
    private var enabledKeyMetrics: [KeyMetric] { KeyMetricPrefs.decodeEnabled(keyMetricsRaw) }

    @AppStorage(TodaySummaryPreferences.selectionKey) private var summaryMetricsRaw = ""

    // "Your cards" customisable dashboard (WHOOP "My Dashboard"), a persisted, reorderable selection of
    // metric cards. Empty/unset shows the sensible default set (Stress / Fitness age / Vitality + HRV +
    // Resting HR). The "CUSTOMISE" link on the section header opens a local sheet (no new nav destination).
    // Persistence is display-only, these cards read the SAME values the rest of Today already loads.
    @AppStorage(DashboardCardPrefs.selectionKey) private var dashboardCardsRaw = ""
    @AppStorage(DashboardCardPrefs.normalizedV2Key) private var dashboardCardsNormalizedV2 = false
    @State private var showingDashboardEditor = false
    @State private var showingDashboardCatalog = false
    @State private var showingTodayWorkouts = false
    @State private var showingDashboardDestination = false
    @State private var selectedDashboardDestination: DashboardCard?
    @State private var showingDashboardDataSources = false
    // Hydration tracker (opt-in, default OFF). When off the hydration dashboard card is hidden even if a
    // user had it in their saved selection, the feature owns its own gate.
    @AppStorage(HydrationStore.enabledKey) private var hydrationEnabled = false
    /// Today's hydration total + goal (ml), loaded in loadAll when the feature is on. nil hides the value.
    @State private var hydrationTotalML: Double?
    @State private var hydrationGoalML: Int?
    private var enabledDashboardCards: [DashboardCard] {
        // Opt-in gate (mirrors the Android TodayScreen filter `it != HYDRATION || hydrationEnabled`):
        // the hydration card only renders when the feature is on AND the user has added it via CUSTOMISE.
        // It's not in the default selection, so a fresh install never shows it until both are true.
        DashboardCardPrefs.decodeEnabled(dashboardCardsRaw, hydrationEnabled: hydrationEnabled)
    }

    // #755: a mirror of `LiveState.backfilling` (strap mid history-offload). TodayView must NOT observe
    // LiveState directly (the 1 Hz flood, see the top-of-type note), so a tiny leaf `BackfillFlagBridge`
    // owns the observation and pushes only the boolean EDGE into this @State. loadAll reads it to DEFER the
    // heavy history-wide reads while the offload's bulk writes are in flight, and the off→false edge re-runs
    // the deferred set immediately (belt-and-braces alongside the coalesced refreshSeq bump). A bare boolean
    // that flips ~twice per offload, so it costs nothing like the per-tick chunk count would.
    @State private var liveBackfillingFlag = false
    // #755: have the history-wide reads ever populated this session? Used so the FIRST load always runs them
    // (even mid-offload, so a cold launch during a sync is never a blank dashboard), while later re-loads can
    // safely defer them during an active backfill.
    @State private var loadedHistoryWideOnce = false

    // 14-day sparkline series, keyed by metric key. Loaded once in .task.
    @State private var sparks: [String: [Double]] = [:]
    /// Day key of the last point of the strap-derived steps sparkline (nil when it came from Apple Health).
    @State private var stepsSparkLastDay: String?
    @State private var workouts: [WorkoutRow] = []
    @State private var appleDays: [AppleDaily] = []
    // Design Reset / #582, the pinned "Your cards" values (Stress / Fitness age / Vitality), surfaced
    // on Today so the buried Explore features sit on the home screen. Loaded in loadAll; nil hides the row.
    @State private var stressToday: Double?
    /// Persisted Stress points used to resolve the exact selected day. Keeping the series alongside the
    /// history-wide cache prevents a past-day card from silently dropping the stored winner.
    @State private var stressStored: [(day: String, value: Double)] = []
    /// Coverage evidence cached with the history-wide snapshot. It distinguishes a first
    /// baseline from a known baseline that simply has no usable signal today.
    @State private var stressHistoryAvailable = false
    /// Today's intraday stress read for the ribbon (same DaytimeStress proxy the Stress
    /// screens use). nil until loaded; `.empty` when the day has no scorable hours.
    @State private var loadedDaytimeStress: DaytimeStress.Result?
    @State private var publishedStressRibbonKey: ForegroundStressTaskKey?
    @Environment(\.scenePhase) private var stressScenePhase

    private var daytimeStress: DaytimeStress.Result? {
        publishedStressRibbonKey == stressRibbonTaskKey ? loadedDaytimeStress : nil
    }
    @AppStorage(PersonalStressBaselinePreference.enabledKey) private var personalStressBaselineEnabled = false
    @State private var stressRibbonLoadState = LatestWinsLoadState()
    @State private var stressCalendarRevision = 0
    @State private var fitnessAgeToday: Double?
    @State private var vitalityToday: Double?
    /// Distinct days + sleep sessions imported from a Mi Band (Mi Fitness), for the Data Sources row.
    @State private var xiaomiDays = 0
    @State private var xiaomiSleeps = 0

    // The Sleep SCORE (0–100) for the logical day, IntelligenceEngine's Sleep composite, written to the
    // `sleep_performance` metric series (imported export wins, computed strap fills). The Key-Metrics
    // "Sleep" tile shows THIS, formatted like Charge/Strain, with hours-in-bed kept as the caption, the
    // tile previously showed hours where the score belonged (#248). nil until loaded / no night yet.
    @State private var restScore: Double?
    /// A day-scoped load can finish after the logical day changes. Retain its identity so the old score
    /// cannot paint the new day while the replacement read is in flight.
    @State private var restScoreLoadKey: String?

    /// The provenance-bearing point that backs `restScore`, when it is one of the two source-aware
    /// Sleep Performance series. Kept separate from the generic resolver source so shadow-mode legacy
    /// scores can never be mislabeled "NOOP V2" merely because they share the computed namespace.
    @State private var displayedSleepScorePoint: SleepScorePoint?

    // Component 4, the REAL per-day merge winner (provenance) for the selected day's derived scores,
    // keyed by metric key ("recovery" / "sleep_performance"); the value is the raw source id the resolver
    // returned (e.g. "my-whoop", "my-whoop-noop", "apple-health"). Resolved once per load via
    // `resolvedSeries` (the same imported-WHOOP > NOOP-computed > Apple-Health precedence the dashboard
    // merge uses), so a provenance badge reflects which source actually supplied that day's number rather
    // than a blanket "on-device" claim. Absent until loaded / when a day has no value. (spec 2026-06-20)
    @State private var provenanceByMetric: [String: String] = [:]

    // On-device steps ESTIMATE per day (key "steps_est", computed "-noop" source). The Steps tile
    // prefers a REAL step count (strap @57 counter / Apple Health); only when a day has neither does it
    // fall back to this estimate, shown with an "est." caption so it's never read as a measured count.
    // Loaded once via exploreSeries (same merged read fitness_age/vitality use), keyed by day. (#150)
    @State private var stepsEstByDay: [String: Int] = [:]

    // The SELECTED day's representative activity class (#316 / @63): the most-recent non-nil step-sample
    // activityClass (0=still, 1=walk, 2=run) over the day's window. nil when the day has no classed step
    // sample (a 4.0 strap, a pre-v19 row, or every record's @63 byte was invalid), then the steps tile
    // shows NO activity icon. A lightweight on-device readout that rides alongside the @57 step counter.
    @State private var stepActivityClassToday: Int?

    // Today's heart rate as 5-minute bucket means (midnight → now), for the 24h trend chart.
    @State private var hrPoints: [TrendPoint] = []

    // The night's sleep session overlapping the HR window, shaded as a band on the HR chart and
    // used to anchor the recovery marker at wake time (WHOOP-style Overview HR annotations).
    @State private var sleepToday: CachedSleepSession?

    // The HR chart's x-axis window. Today → midnight…now; a navigated PAST day → the full calendar
    // day (midnight…next midnight) so a morning with no banked data reads as empty space rather than
    // the axis silently starting at the first sample (#overview-hr gap clarity).
    @State private var hrAxis: ClosedRange<Date>?

    // #829 - the Today HR chart's pinch/drag ZOOM window. nil falls back to the full `hrAxis` day (the
    // chart uses its xRange). Unlike the Deep Timeline, this never re-reads the DB: the day's 5-minute
    // buckets are already loaded, so pinch/pan only narrows the visible x-domain over the points in hand,
    // which keeps it cheap (no per-frame query) and never touches the read layer. A double-tap on the
    // chart (or the Reset link below it) drops it back to nil. Cleared on day change / fresh load so a new
    // day always opens at full scale, never inheriting the prior day's zoom. `zoomBounds: hrAxis` clamps
    // it to the loaded day, and a non-nil bound also tells OverviewHRChart to keep full point resolution.
    @State private var hrZoomDomain: ClosedRange<Date>?
    /// Reduce Motion gates the Today HR reset animation (the pinch/pan frames are never animated).
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // #829 follow-up: the HR chart's frame in the day-swipe coordinate space (see HRChartFrameKey). The
    // day-swipe gesture skips any drag that STARTS inside it, giving the chart's pinch/pan/double-tap
    // exclusive ownership of touches over the chart. `.null` (no chart on screen) contains nothing, so
    // the swipe behaves exactly as before wherever the chart isn't.
    @State private var hrChartFrame: CGRect = .null

    // Day navigation, 0 = today (the logical day), 1 = yesterday, … The DayNavBar chevrons and date
    // jump drive this, and every day-scoped read-out (hero synthesis, the Key-Metrics tiles, the HR
    // trend and Sleep score) resolves to the selected day instead of always showing today. Mirrors the
    // Android TodayScreen.selectedDayOffset. Loads re-run when this changes (see .task(id:)).
    @State private var selectedDayOffset = 0
    @State private var notificationSelectedDayKey: String?
    @State private var notificationTimeZoneIdentifier = TimeZone.current.identifier

    /// A civil record key stays fixed; date-based queries use that day in the current timezone.
    nonisolated static func notificationSelectionDate(dayKey: String, calendar: Calendar = .current) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: dayKey), formatter.string(from: date) == dayKey else { return nil }
        return date
    }

    /// Notification taps use the existing historical-day navigation without changing the day or plan.
    init(notificationDay: String? = nil) {
        var offset = 0
        var selectedKey: String?
        if let notificationDay, let date = Self.notificationSelectionDate(dayKey: notificationDay) {
            selectedKey = notificationDay
            offset = Calendar.current.dateComponents([.day], from: date,
                to: Calendar.current.startOfDay(for: Repository.logicalDay(Date()))).day ?? 0
        }
        _selectedDayOffset = State(initialValue: max(0, offset))
        _notificationSelectedDayKey = State(initialValue: selectedKey)
    }

    // #762: the hero ring row's measured width, set by a zero-impact background preference reader so the
    // three rings size off the real available width without a height-clamped GeometryReader clipping the
    // badge under the Sleep/Charge ring. 0 until first layout (the row falls back to a sensible default
    // width then). Only changes on a genuine width change (rotation / size class), never on the ~1 Hz
    // live-HR re-render, so this @State doesn't add to the body-eval flood the type note warns about.
    @State private var heroRingRowWidth: CGFloat = 0
    // iOS top-bar state: the date-jump popover.
    @State private var showDayPicker = false
    /// The Updates inbox sheet (opened by the header bell). Shared across both platforms.
    @State private var showUpdatesInbox = false

    /// The NEWEST day-key (max yyyy-MM-dd in `repo.days`) announced to the inbox. Persisted (not @State)
    /// so a relaunch over the same history never re-announces (#521). We trigger on a strictly-newer KEY,
    /// not a count: a recompute that deletes-then-reinserts the window dips/recovers the count but keeps
    /// the same max key, so churn can't masquerade as new history. Empty = no baseline yet (first load
    /// just records the key silently, we only announce genuine forward growth).
    @AppStorage("today.lastAnnouncedDayKey") private var lastAnnouncedDayKey = ""

    // Per-card "dismissed into the inbox" flags for the two Today info-cards. A small × on each card
    // sets these (and posts a `.dismissedCard` update); "Restore to Today" in the inbox flips them back
    // (via the shared `TodayCardDismissal.flagKey`). @AppStorage matches the file's existing prefs style.
    @AppStorage(TodayCardDismissal.flagKey("scoresBuilding")) private var scoresBuildingDismissed = false
    @AppStorage(TodayCardDismissal.flagKey("newHere")) private var newHereDismissed = false
    // #827: the Charge calibration countdown repeats for several consecutive nights, so it's dismissible
    // into the inbox (restorable) like the cards above, rather than nagging a returning user every day. Same
    // card id as Android ("calibratingBaseline") so a dismissed flag round-trips an export/import.
    @AppStorage(TodayCardDismissal.flagKey("calibratingBaseline")) private var calibratingDismissed = false

    // Memoized repo-derived values that are expensive (a full-history sort + per-call
    // `repo.days.map`) yet INDEPENDENT of the ~1 Hz live-HR ticks that re-evaluate `body`
    // while a strap streams. `LiveState` publishes R-R every second, so `body` (and every
    // section it renders) re-runs ~1 Hz; recomputing Readiness and the recovery calibration
    // over the whole history on each of those passes is pure waste. Cache them keyed on a
    // cheap repo fingerprint and rebuild only when that changes, the same memoization
    // SleepView and StressView already use to absorb the live-HR re-render flood.
    @State private var derived: TodayDerived?
    @State private var derivedKey: TodayInputKey?

    // The dashboard is a large SwiftUI body and `Repository.today` resolves by scanning the complete
    // day history. Re-entering that resolver from every Health Monitor tile made one scene update do the
    // same 4,000-day walk repeatedly (the watchdog path captured on device). Keep the selected row as a
    // presentation snapshot instead: rebuild it once when either the repository generation, the selected
    // offset, or the logical/local day boundary changes, then hand the exact same row to every section.
    //
    // The key deliberately includes BOTH day keys. Around 00:00–04:00, the logical day and local calendar
    // day differ and `Repository.resolveToday` has a special banked-sleep preference. A cache keyed only by
    // refreshSeq would preserve a stale row across that boundary, so this keeps the existing rollover rule
    // intact while making ordinary body updates O(1).
    @State private var displayDaySnapshot: DisplayDaySnapshot?

    /// Immutable render inputs committed after a scoped Today load. Value-fed leaf sections below compare
    /// this rather than subscribing to Repository, so an unrelated refresh cannot rebuild unchanged cards.
    @State private var screenSnapshot: TodayScreenSnapshot?
    /// Advances only when a first-paint metric crosses its freshness boundary. It restarts the one-shot
    /// freshness task without adding a repeating timer to Today.
    @State private var firstPaintFreshnessScheduleRevision = 0

    // "How your scores work" guide, presented at a specific score's section when the ⓘ on that
    // score (or the first-run card) is tapped. nil = not shown. ScoreSection is Identifiable, so
    // .sheet(item:) drives both presentation and the deep-link target in one binding.
    @State private var guideSection: ScoreSection?
    /// The ⓘ explainer open from a Today tile (HRV), if any. Readiness lives in the Recovery sheet, so it has its own
    /// (`readinessInfo`): a sheet cannot present a second sheet from the screen underneath it.
    @State private var metricInfo: MetricInfo?
    @State private var readinessInfo: MetricInfo?
    @State private var paperPillarDetail: PaperPillarDetailKind?
    /// Component-library modules own their press interaction, so their production
    /// routes are driven by explicit navigation state rather than nesting a Button
    /// inside a NavigationLink.
    @State private var showingHeartRateTimeline = false
    @State private var showingStressDetail = false
    /// The Heads-Up page, from its card under Health Monitor or the banner at the top.
    @State private var showingHeadsUp = false
    /// `nil` means the user tapped the generic first-run card / a non-section entry: open at the top.
    @State private var showGuideTop = false

    // One-time, dismissible first-run card pointing at the guide. Set true by either the primary tap
    // or the ✕, so it never shows again. @AppStorage matches the file's existing prefs style (#103).
    @AppStorage(Self.guideCardSeenKey) private var scoringGuideCardSeen = false
    static let guideCardSeenKey = "scoringGuideCardSeen"

    /// #860 item 1: the launch day-landing policy, as ONE pure decision so the rule can't drift between the
    /// view and its test and stays byte-identical to the Kotlin twin. A FRESH-PROCESS launch ALWAYS lands on
    /// today (offset 0), even when today has no data yet and the only banked data is N days back (that exact
    /// case is what stranded a calibrating user on an old day after an app update, the reporter's case). A
    /// non-fresh (in-session) call returns `savedOffset` UNCHANGED, so tabbing away to an old day and coming
    /// back within the same process preserves the user-navigated day (#739/#614). `hasTodayData` and
    /// `latestDataDayBack` are accepted so the signature documents the inputs the retired auto-land consumed,
    /// but on a fresh launch they intentionally have NO effect: the old "land on the most recent data day"
    /// behaviour (#605/#739) is retired. Mirror EXACTLY in Kotlin.
    static func launchDayOffset(isFreshLaunch: Bool,
                                savedOffset: Int,
                                hasTodayData: Bool,
                                latestDataDayBack: Int) -> Int {
        // Fresh process: snap to today unconditionally. The data-shape inputs are deliberately ignored so a
        // calibrating user whose newest data is days back still opens on today, not on that old day.
        guard isFreshLaunch else { return savedOffset }
        return 0
    }

    /// Dashboard-card placeholder for a baseline-relative metric (Stress) still seeding its window, an
    /// honest "building your baseline" state rather than a bare dash (#706/#684). Rendered dimmed.
    /// Localized: it shows in the card value slot, and the dimming check compares against this same
    /// constant, so localizing both sides keeps the placeholder/real-value distinction intact.
    static let calibratingPlaceholder = String(localized: "Calibrating")

    // H6, the steps-calibration sheet, opened from the Steps tile when it's showing an ESTIMATE (a WHOOP
    // 4.0 user, whose strap doesn't transmit steps). Presents the SAME StepsCalibrationSheet Settings uses,
    // so a 4.0 user can reach calibration from where they actually notice the "est." caption.
    @State private var showStepsCalibration = false

    // A1 (#514/#706): the Charge breakdown sheet, opened by tapping the Today hero Charge ring. Its body
    // builds LAZILY on tap (#819 lag) and shows the drivers the engine stored with the ring's Charge (review
    // round 4, 3) plus the folded Readiness. A calibrating night (empty drivers) taps through to the EXISTING
    // calibration countdown.
    @State private var showChargeBreakdown = false
    /// The engine's stored breakdown for the breakdown row's day, loaded when the sheet opens, and the row key
    /// it was loaded for.
    @State private var chargeBreakdown: IntelligenceEngine.StoredChargeBreakdown?
    @State private var chargeBreakdownLoadedKey: String?

    // S4: the Synthesis card collapses to a single one-liner that expands on tap. Default collapsed so the
    // home screen stays tight; the live content (#506) is unchanged, only the chrome folds. @State (not
    // persisted) so a relaunch starts collapsed again.
    @State private var synthesisExpanded = false

    // S5: the Key Metrics grid caps at the first `metricsCollapsedCap` tiles behind a "Show all metrics"
    // expander, collapsing OVERFLOW only (never dropping or reordering a user-selected tile, #251). @State
    // (not persisted) so the home screen reopens compact.
    @State private var metricsExpanded = false
    /// The number of Key-Metric tiles shown before the "Show all metrics" expander (S5). Two columns, so
    /// six fills three clean rows; the rest fold behind the expander. Static so the cap is unit-testable.
    static let metricsCollapsedCap = 6

    // S5: the Data Sources footer collapses to a single "Synced from: …" summary line that expands inline
    // to the full per-source rows + strap battery/sync on tap. Default collapsed so the home screen ends
    // tight; nothing is removed, only folded behind a tap. @State (not persisted) so it reopens collapsed.
    @State private var sourcesExpanded = false

    // THE single grid definition, every tile group reuses it so margins line up. minimum 150 (not
    // 168) so two tiles reliably fit a phone's ~345pt content width; at 168 the grid sat on the
    // single-vs-two-column boundary and could collapse to one full-width column on a narrow phone.
    private let grid = [GridItem(.adaptive(minimum: 150), spacing: NoopMetrics.gap)]

    /// #817 - the furthest-back offset the day-nav (swipe + chevrons + date jump) may reach: today's
    /// logical day back to the earliest banked day across all sources. 0 when there's no data yet, so
    /// today stays the only navigable day. Drives the swipe clamp so a swipe can't strand the user on a
    /// day with no data behind it.
    private var earliestDayOffset: Int {
        Self.maxDayOffset(earliestDayKey: repo.freshness.earliestDay,
                          todayKey: Repository.logicalDayKey(Date()))
    }

    /// The logical day the selector resolves to: offset 0 is today's logical day (rolls at 04:00 like
    /// `repo.today`), past offsets count back from it. Presentation-only, used to pick which stored row
    /// is on screen and to anchor the HR-trend window. Mirrors Android TodayScreen.selectedDay.
    private var usesCurrentDayResolution: Bool { notificationSelectedDayKey == nil && selectedDayOffset == 0 }

    private var selectedLogicalDay: Date {
        if let notificationSelectedDayKey, let date = Self.notificationSelectionDate(dayKey: notificationSelectedDayKey) { return date }
        let base = Repository.logicalDay(Date())
        return Calendar.current.date(byAdding: .day, value: -selectedDayOffset, to: base) ?? base
    }
    /// The day key the day-scoped read-outs (Sleep score, HR window, sleep band) key on. At offset 0 it
    /// follows `repo.today?.day` so it tracks the row the resolver actually surfaces, including the
    /// non-UTC pre-04:00 case (#304) where Today is the LOCAL-calendar-day row, not the logical-day one.
    /// Falls back to the logical key when no row is banked yet. Past offsets use the logical key directly.
    private var selectedDayKey: String {
        if let notificationSelectedDayKey { return notificationSelectedDayKey }
        if usesCurrentDayResolution,
           let snapshot = displayDaySnapshot,
           snapshot.key == displayDayKey,
           let todayKey = snapshot.day?.day {
            return todayKey
        }
        return Repository.localDayKey(selectedLogicalDay)
    }

    /// The inputs that can change which row Today presents. `logicalKey` and `localKey` are both retained
    /// because they intentionally differ during the rollover window.
    private struct DisplayDayKey: Equatable {
        let refreshSeq: Int
        let todayHealthSnapshotRevision: Int
        let offset: Int
        let exactDaySelection: Bool
        let logicalKey: String
        let localKey: String
        let selectedDayKey: String
    }

    private struct DisplayDaySnapshot {
        let key: DisplayDayKey
        let day: DailyMetric?
    }

    private var displayDayKey: DisplayDayKey {
        let now = Date()
        let logicalDay = Repository.logicalDay(now)
        let selectedDay = Calendar.current.date(byAdding: .day, value: -selectedDayOffset,
                                                to: logicalDay) ?? logicalDay
        return DisplayDayKey(
            refreshSeq: repo.refreshSeq,
            todayHealthSnapshotRevision: repo.todayHealthSnapshotRevision,
            offset: selectedDayOffset,
            exactDaySelection: notificationSelectedDayKey != nil,
            logicalKey: Repository.logicalDayKey(now),
            localKey: Repository.localDayKey(now),
            selectedDayKey: notificationSelectedDayKey ?? Repository.localDayKey(selectedDay))
    }

    /// Stable value identity for the `.task(id:)` reload contract. A temporal
    /// boundary changes one of these day keys even if the Repository's durable
    /// projection is byte-identical, which is exactly when Today must rebuild
    /// its day-scoped snapshot instead of retaining yesterday's cached fields.
    private var presentationDayLoadKey: String {
        let key = displayDayKey
        return "\(key.logicalKey)|\(key.localKey)|\(key.selectedDayKey)|exact:\(key.exactDaySelection)|zone:\(notificationTimeZoneIdentifier)"
    }

    /// This is intentionally separate from the snapshot revision. A new first-paint snapshot can arrive
    /// without invalidating a completed score read for the same selected day.
    private var restScorePresentationKey: String {
        let key = displayDayKey
        return "\(key.logicalKey)|\(key.localKey)|\(key.selectedDayKey)|\(key.offset)|exact:\(key.exactDaySelection)|zone:\(notificationTimeZoneIdentifier)|canonical:\(repo.canonicalHealth.presentationRevision)"
    }

    /// Pure selection policy behind the snapshot. The selected-day case remains a backward lookup, while
    /// Today delegates to the existing logical/local resolver so the #144 and #304 rollover guarantees are
    /// byte-for-byte shared with Repository.
    nonisolated static func resolveDisplayDay(days: [DailyMetric], selectedDayOffset: Int,
                                              logicalKey: String, localKey: String,
                                              selectedDayKey: String, exactDaySelection: Bool = false) -> DailyMetric? {
        if selectedDayOffset == 0 && !exactDaySelection {
            return Repository.resolveToday(days: days, logicalKey: logicalKey, localKey: localKey)
        }
        return days.last(where: { $0.day == selectedDayKey })
    }

    /// The phone-imported steps for exactly `dayKey`: the last row with that day, nil when there is none. The key is a
    /// parameter so a caller reads `selectedDayKey` once; evaluated inside the `last(where:)` closure it was rebuilt
    /// for every one of up to 4,000 rows, on the main thread, on every body pass.
    nonisolated static func phoneSteps(on dayKey: String, in appleDays: [AppleDaily]) -> Int? {
        appleDays.last(where: { $0.day == dayKey })?.steps
    }

    /// A replaced `.task(id:)` may finish its actor-bound reads after SwiftUI has cancelled it. Keep every
    /// day-scoped state mutation behind one identity check, so a result for an old refresh or day cannot
    /// repaint the current screen while its replacement is still loading.
    nonisolated static func shouldCommitDayScopedLoad(
        loadSeq: Int,
        currentSeq: Int,
        loadDayKey: String,
        currentDayKey: String,
        loadRestScoreKey: String,
        currentRestScoreKey: String,
        isCancelled: Bool
    ) -> Bool {
        !isCancelled
            && loadSeq == currentSeq
            && loadDayKey == currentDayKey
            && loadRestScoreKey == currentRestScoreKey
    }

    /// The DailyMetric shown for the selected day. The normal path is the O(1) presentation snapshot. The
    /// fallback only covers the single render before SwiftUI commits a changed key; it is deliberately pure
    /// and has the identical resolver semantics, so a rollover or refresh never renders a stale row.
    private var displayDay: DailyMetric? {
        let key = displayDayKey
        if let snapshot = displayDaySnapshot, snapshot.key == key {
            return snapshot.day
        }
        return resolvedDisplayDay(for: key)
    }

    private func refreshDisplayDaySnapshot() {
        let key = displayDayKey
        displayDaySnapshot = DisplayDaySnapshot(
            key: key,
            day: resolvedDisplayDay(for: key))
    }

    /// The current-day snapshot is a per-metric-resolved row. Its own display day may lag the wall clock
    /// during the midnight/04:00 handoff, but it must never describe a future day. Past-day navigation
    /// always reads the normal history.
    private func firstPaintSnapshot(for key: DisplayDayKey) -> TodayHealthSnapshot? {
        guard notificationSelectedDayKey == nil else { return nil }
        guard let snapshot = repo.todayHealthSnapshot,
              Self.acceptsFirstPaintSnapshot(
                displayDay: snapshot.displayDay,
                selectedDayOffset: key.offset,
                logicalKey: key.logicalKey,
                localKey: key.localKey
              )
        else { return nil }
        return snapshot
    }

    nonisolated static func acceptsFirstPaintSnapshot(
        displayDay: String,
        selectedDayOffset: Int,
        logicalKey: String,
        localKey: String
    ) -> Bool {
        selectedDayOffset == 0 && displayDay <= max(logicalKey, localKey)
    }

    /// Select one first-paint metric against the CURRENT day boundary. Recovery and Sleep may carry a
    /// prior-night value. Strain is intraday and must never cross the current logical day. The local-day
    /// allowance preserves the existing midnight-to-04:00 display handoff for completed overnight values.
    nonisolated static func firstPaintMetric(
        _ metric: TodayHealthSnapshot.Metric,
        snapshot: TodayHealthSnapshot?,
        selectedDayOffset: Int,
        currentLogicalDay: String,
        currentLocalDay: String
    ) -> TodayHealthMetricValue? {
        guard selectedDayOffset == 0,
              let snapshot,
              let value = snapshot.metric(metric)
        else { return nil }

        let metricDay = value.metricDay ?? snapshot.displayDay
        guard metricDay <= max(currentLogicalDay, currentLocalDay) else { return nil }
        if metric == .strain, metricDay != currentLogicalDay { return nil }
        return value
    }

    /// Recompute freshness at the UI boundary. Recovery and Sleep are daily scores: once scored for the
    /// current day, their overnight observation time must not make them look stale later that same day.
    /// Strain is intraday, so it still requires metric-specific evidence from the last 60 minutes. A
    /// one-day carry is aging; an older carry is stale.
    nonisolated static func firstPaintMetricFreshness(
        _ metric: TodayHealthSnapshot.Metric,
        value: TodayHealthMetricValue?,
        snapshot: TodayHealthSnapshot?,
        currentLogicalDay: String,
        currentLocalDay: String,
        nowTimestamp: Int
    ) -> TodayHealthMetricFreshness? {
        guard let value else { return nil }
        let metricDay = value.metricDay ?? snapshot?.displayDay
        guard let metricDay else { return .stale }

        if metricDay != currentLogicalDay, metricDay != currentLocalDay {
            guard let dayGap = dayDistance(from: metricDay, to: currentLogicalDay), dayGap > 0 else {
                return .stale
            }
            return dayGap == 1 ? .aging : .stale
        }

        guard metric == .strain else { return .fresh }
        let evidenceTimestamp = value.rawFrontierTs ?? value.observedAt
        guard let evidenceTimestamp else { return .stale }
        let age = nowTimestamp - evidenceTimestamp
        return age >= 0 && age <= 60 * 60 ? .fresh : .stale
    }

    /// Return the next local deadline at which a fresh first-paint metric can become stale. The caller
    /// schedules exactly one wake-up and reschedules only if another metric remains fresh afterward.
    nonisolated static func nextFirstPaintFreshnessDeadline(
        snapshot: TodayHealthSnapshot?,
        selectedDayOffset: Int,
        currentLogicalDay: String,
        currentLocalDay: String,
        nowTimestamp: Int
    ) -> Int? {
        let visibleMetrics: [TodayHealthSnapshot.Metric] = [.recovery, .strain, .sleepScore]
        return visibleMetrics.compactMap { metric in
            guard metric == .strain else { return nil }
            guard let value = firstPaintMetric(
                metric,
                snapshot: snapshot,
                selectedDayOffset: selectedDayOffset,
                currentLogicalDay: currentLogicalDay,
                currentLocalDay: currentLocalDay
            ) else { return nil }
            let metricDay = value.metricDay ?? snapshot?.displayDay
            guard metricDay == currentLogicalDay || metricDay == currentLocalDay,
                  let evidenceTimestamp = value.rawFrontierTs ?? value.observedAt,
                  evidenceTimestamp <= nowTimestamp
            else { return nil }
            let deadline = evidenceTimestamp + 60 * 60 + 1
            return deadline > nowTimestamp ? deadline : nil
        }.min()
    }

    /// A first-paint metric is current only when its own day matches the current logical day. The snapshot
    /// display day is not an age anchor because it can lag the wall clock during the rollover handoff.
    /// `dayLabel` renders the stored `yyyy-MM-dd` day key for display; the default keeps the raw key.
    nonisolated static func firstPaintMetricDetail(
        metricDay: String?, snapshotDisplayDay: String?, currentLogicalDay: String,
        freshness: TodayHealthMetricFreshness? = nil,
        dayLabel: (String) -> String = { $0 }
    ) -> String? {
        guard let metricDay = metricDay ?? snapshotDisplayDay,
              metricDay != currentLogicalDay || freshness == .stale
        else { return nil }
        if freshness == .stale { return String(localized: "Stale · \(dayLabel(metricDay))") }
        return String(localized: "Last scored · \(dayLabel(metricDay))")
    }

    nonisolated private static func dayDistance(from earlierDay: String, to laterDay: String) -> Int? {
        let parts: (String) -> Date? = { key in
            let components = key.split(separator: "-").compactMap { Int($0) }
            guard components.count == 3 else { return nil }
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone(secondsFromGMT: 0)!
            return calendar.date(from: DateComponents(year: components[0], month: components[1],
                                                       day: components[2]))
        }
        guard let earlier = parts(earlierDay), let later = parts(laterDay) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.dateComponents([.day], from: earlier, to: later).day
    }

    /// Select the Strain value rendered by Today. Once a first-paint snapshot exists, a rejected Strain
    /// metric must stay empty; its daily row can still contain the old snapshot value.
    nonisolated static func renderedStrainValue(
        firstPaint: TodayHealthSnapshot?, strainMetric: TodayHealthMetricValue?, fallback: Double?
    ) -> Double? {
        strainMetric?.value ?? (firstPaint == nil ? fallback : nil)
    }

    private func carriedMetricDetail(
        _ metric: TodayHealthSnapshot.Metric,
        value: TodayHealthMetricValue?, snapshot: TodayHealthSnapshot?, currentLogicalDay: String,
        currentLocalDay: String, nowTimestamp: Int
    ) -> String? {
        guard value != nil else { return nil }
        return Self.firstPaintMetricDetail(metricDay: value?.metricDay,
                                           snapshotDisplayDay: snapshot?.displayDay,
                                           currentLogicalDay: currentLogicalDay,
                                           freshness: Self.firstPaintMetricFreshness(
                                               metric, value: value, snapshot: snapshot,
                                               currentLogicalDay: currentLogicalDay,
                                               currentLocalDay: currentLocalDay,
                                               nowTimestamp: nowTimestamp),
                                           dayLabel: { Self.lastChargeDateFmt($0) })
    }

    private func resolvedDisplayDay(for key: DisplayDayKey) -> DailyMetric? {
        if let snapshot = firstPaintSnapshot(for: key) { return snapshot.dailyMetric }
        return Self.resolveDisplayDay(days: repo.days,
                                      selectedDayOffset: key.offset,
                                      logicalKey: key.logicalKey,
                                      localKey: key.localKey,
                                      selectedDayKey: key.selectedDayKey,
                                      exactDaySelection: notificationSelectedDayKey != nil)
    }

    /// The exact Sleep/Rest score that shares the durable first-paint handoff with Recovery and Strain.
    /// Once the day-scoped loader has a newer score it is incorporated into Repository's snapshot resolver.
    private var displayedRestScore: Double? {
        let key = displayDayKey
        if let snapshotValue = Self.firstPaintMetric(
            .sleepScore,
            snapshot: firstPaintSnapshot(for: key),
            selectedDayOffset: key.offset,
            currentLogicalDay: key.logicalKey,
            currentLocalDay: key.localKey
        ) {
            return snapshotValue.value
        }
        guard restScoreLoadKey == restScorePresentationKey else { return nil }
        return restScore
    }

    /// Recovery cold-start: recovery is nil until the HRV baseline crosses the seed gate
    /// (Baselines.minNightsSeed valid nights). While calibrating, this is the count of nights
    /// banked so far, it drives an honest "Calibrating, N of 4 nights" on the recovery ring,
    /// the synthesis card and the Key Metrics tile instead of a bare empty state. It self-clears
    /// the moment recovery populates, and never claims "calibrating" at/above the seed gate.
    /// Mirrors Android TodayScreen.recoveryCalibrationNights (7b5f212). Only meaningful for today,     /// a past day with no recovery is missing data, not mid-calibration, so navigated days return nil.
    private var recoveryCalibration: Int? {
        guard usesCurrentDayResolution else { return nil }
        if derivedKey == todayInputKey, let d = derived { return d.calibration }
        return computeCalibration()
    }

    /// The most recent fully-SCORED recovery day to carry over on TODAY while tonight's recovery hasn't
    /// been computed yet (#543). Right after the logical-day rollover the new day has no recovery (the new
    /// night isn't scored until you wear it tonight), so a baseline-established user, past calibration,
    /// so `recoveryCalibration` is nil, saw the whole recovery side blank ("No Data" Charge AND blank
    /// HRV / resting-HR / respiratory / SpO₂ tiles + Synthesis) while live HR kept ticking, which reads
    /// as broken. This is the ONE prior row every recovery-derived read-out carries over from, the way
    /// WHOOP keeps showing last recovery until the new one lands. It NEVER fabricates a number for the new
    /// day, each carried tile shows the REAL prior value, labelled as prior, and any metric the prior row
    /// genuinely lacks still falls through to ", ". Non-nil only when: it's today, today itself has no
    /// recovery, and we're not mid-calibration (calibration owns its own copy). Past offsets / scored
    /// today / mid-calibration all return nil so live behaviour is unchanged.
    private var lastScoredRecoveryDay: DailyMetric? {
        Self.lastScoredRecoveryDay(
            days: repo.days,
            selectedDayKey: selectedDayKey,
            isToday: usesCurrentDayResolution,
            todayScored: displayDay?.recovery != nil,
            isCalibrating: recoveryCalibration != nil)
    }

    /// The recovery-INDEPENDENT prior-day vitals carry for the recovery-VITALS card only (HRV / RHR /
    /// respiratory). Unlike `lastScoredRecoveryDay` (gated on the prior night's recovery), this carries the
    /// last night that recorded any vital, so a night with real HRV/RHR but a null recovery still feeds the
    /// vitals — it is read PER-FIELD, today-first, so today's own value always wins. Only on today (a
    /// navigated past day shows its own row verbatim); today's own key bounds it so it can't echo today.
    private var lastVitalsDay: DailyMetric? {
        guard usesCurrentDayResolution else { return nil }
        return Repository.lastVitalsDay(days: repo.days, todayKey: displayDay?.day ?? selectedDayKey)
    }

    /// Pure carry-over selector behind `lastScoredRecoveryDay`, extracted so the gate + selection can be
    /// unit-tested without a live view (mirrors `buildingHintCopy` / the Android `lastScoredRecoveryDay`).
    /// Returns the freshest scored prior row to carry over, or nil. `days` is oldest→newest; the chosen
    /// row is the last with a non-nil recovery that ISN'T today's (still-nil) key. nil unless: it's today,
    /// today itself isn't scored, and we're not mid-calibration (calibration owns its own copy), so past
    /// days / a scored today / a calibrating today all carry nothing and live behaviour is unchanged.
    static func lastScoredRecoveryDay(days: [DailyMetric], selectedDayKey: String,
                                      isToday: Bool, todayScored: Bool, isCalibrating: Bool) -> DailyMetric? {
        guard isToday, !todayScored, !isCalibrating else { return nil }
        // Defensive future-day guard (#547): the carry-over must NEVER select a day after today's key, or a
        // stray future-dated row (a bad-clock strap that slipped past the ingest gate / pre-heal DB) would
        // surface as "last night · 12 Jul". `selectedDayKey` is today's logical-day key here (isToday), and
        // yyyy-MM-dd compares lexicographically, so `$0.day < selectedDayKey` keeps only genuine prior days.
        // Belt-and-suspenders on top of the gate + one-time heal, cheap and never wrong.
        return days.last(where: { $0.recovery != nil && $0.day < selectedDayKey })
    }

    /// #817 - day-nav swipe/arrow clamp. Pure + unit-testable so the bounds can't drift between the
    /// swipe gesture, the chevrons and the date jump. `current` is the days-back offset (0 = today),
    /// `delta` is +1 to step one day OLDER, -1 to step one day NEWER. The result is clamped to
    /// `0 ... maxOffset`: never past today (no future day), never older than the earliest data day.
    /// `maxOffset` is the number of whole days from today's logical day back to the earliest banked day
    /// (0 when there's no data yet, so the only reachable day is today). Mirror EXACTLY in Kotlin.
    static func clampedDayOffset(current: Int, delta: Int, maxOffset: Int) -> Int {
        let upper = max(0, maxOffset)
        return min(upper, max(0, current + delta))
    }

    /// #16 - whole days-back offset for a date chosen in the day-nav picker, measured from the LOGICAL day
    /// (not raw Date()). Pure + unit-testable so the 00:00-04:00 rollover case is locked: in that window the
    /// logical day is the PREVIOUS calendar day, so anchoring the offset here (rather than on raw Date())
    /// keeps the picked day in step with the visible date and the a11y label. Clamped at 0 so a future-
    /// relative pick collapses to today. Both dates are reduced to their start-of-day before counting.
    static func pickedDayOffset(pickedDate: Date, anchorLogicalDay: Date) -> Int {
        let cal = Calendar.current
        let days = cal.dateComponents([.day],
                                      from: cal.startOfDay(for: pickedDate),
                                      to: cal.startOfDay(for: anchorLogicalDay)).day ?? 0
        return max(0, days)
    }

    /// Whole days from today's logical day back to `earliestDayKey` (the oldest banked day across all
    /// sources). nil/unparseable earliest, or a key on/after today, both yield 0 - today is then the only
    /// navigable day. Both keys are "yyyy-MM-dd". Pure + unit-testable.
    static func maxDayOffset(earliestDayKey: String?, todayKey: String) -> Int {
        guard let earliestKey = earliestDayKey,
              let earliest = dayKeyParser.date(from: earliestKey),
              let today = dayKeyParser.date(from: todayKey) else { return 0 }
        let gap = Calendar.current.dateComponents([.day],
                                                  from: Calendar.current.startOfDay(for: earliest),
                                                  to: Calendar.current.startOfDay(for: today)).day ?? 0
        return max(0, gap)
    }

    /// Carry-over recency cap (#779): the "Last night" framing only holds when the carried scored day is
    /// within this many days of today. A weeks-old import is still carried so the recovery side isn't a bare
    /// blank, but it is relabelled "Latest sleep · <date>" so a stale number is NEVER passed off as today's.
    static let carryFreshnessDays = 2

    /// True when the carried scored day is OLDER than the freshness cap (#779), which drives the "Latest
    /// sleep" relabel. Pure + unit-testable. Both keys are "yyyy-MM-dd"; an unparseable key (or non-positive gap)
    /// reads as fresh so we never over-claim staleness. `todayKey` is today's logical-day key (carry-over is
    /// today-only). Mirror EXACTLY in Kotlin.
    static func isCarryStale(priorDayKey: String, todayKey: String) -> Bool {
        guard let prior = dayKeyParser.date(from: priorDayKey),
              let today = dayKeyParser.date(from: todayKey) else { return false }
        let days = Calendar.current.dateComponents([.day], from: prior, to: today).day ?? 0
        return days > carryFreshnessDays
    }

    /// #977 — HONEST Sleep resolution for the selected day. Today's own scored Sleep wins; otherwise, ONLY on
    /// today, tail-fall-back to the last scored night — but ONLY when that night is within the carry-freshness
    /// window (`isCarryStale == false`). A live 5.0 whose sleep never scores (no overnight gravity ⇒ no
    /// `sleep_performance` point ever written) used to pin Sleep to a weeks-old scored night while Charge kept
    /// advancing; gating the tail-fallback lets the Sleep hero fall through to its No-Data/calibrating state
    /// instead of freezing on a stale number. The legitimate morning carry of last night's Sleep (before today
    /// scores) is preserved unchanged. Pure + unit-testable. Mirror EXACTLY in Kotlin.
    static func freshRestScore(todayValue: Double?, lastDay: String?, lastValue: Double?,
                               isTodaySelected: Bool, todayKey: String) -> Double? {
        if let v = todayValue { return v }
        guard isTodaySelected, let lastDay, let lastValue,
              !isCarryStale(priorDayKey: lastDay, todayKey: todayKey) else { return nil }
        return lastValue
    }

    /// The carried recovery caption stamp, keyed on that scored day's own date and its recency. Within the
    /// freshness cap it reads "Last night · <date>"; once the carried day is older than the cap (#779) it
    /// reads "Latest sleep · <date>" so a weeks-old import is never surfaced as "Last night". Shared by every
    /// carried recovery read-out so the prior-day provenance reads identically. Mirror EXACTLY in Kotlin.
    static func carriedCaption(priorDayKey: String, todayKey: String) -> String {
        let date = lastChargeDateFmt(priorDayKey)
        return isCarryStale(priorDayKey: priorDayKey, todayKey: todayKey)
            ? String(localized: "Latest sleep · \(date)")
            : String(localized: "Last night · \(date)")
    }

    /// Instance convenience over the pure `carriedCaption`. `selectedDayKey` is today's logical-day key in
    /// every carry-over context (the selector gates `isToday`), so it supplies the recency anchor.
    private func carriedCaption(_ prior: DailyMetric) -> String {
        Self.carriedCaption(priorDayKey: prior.day, todayKey: selectedDayKey)
    }

    /// The most recent SCORED Charge to carry over on TODAY (#543), the prior row's recovery value plus
    /// its "Last night · <date>" caption. Derived from `lastScoredRecoveryDay` so Charge and every other
    /// recovery tile carry the SAME prior day; recovery is always present on that row by construction.
    private var lastScoredCharge: (value: Double, caption: String)? {
        guard let prior = lastScoredRecoveryDay, let rec = prior.recovery else { return nil }
        return (rec, carriedCaption(prior))
    }

    // MARK: A1/A3 Charge breakdown drivers (stored with the displayed score)

    /// The row the breakdown reads, mirroring the ring: today's own when scored, else the carried last-
    /// scored day (#543) so the sheet matches the carried ring instead of being empty at the rollover.
    private var chargeBreakdownRow: DailyMetric? { lastScoredRecoveryDay ?? displayDay }

    /// Identity of the breakdown row's Charge: the stored breakdown is loaded again when it changes.
    private var chargeBreakdownKey: String? {
        chargeBreakdownRow.map {
            "\($0.day)|\($0.recovery.map { String($0) } ?? "-")|\(repo.todayHealthMetricSources[$0.day]?.recovery ?? "")|\(repo.refreshSeq)"
        }
    }

    /// The engine's stored breakdown when it explains exactly the Charge the ring shows (review round 4, 3): the
    /// drivers the fold that scored the day (strap, Apple Watch or wearable import) built against that same
    /// number. Nothing here is recomputed, so the sheet can't describe a term or baseline the ring didn't use.
    private var matchedChargeBreakdown: IntelligenceEngine.StoredChargeBreakdown? {
        guard chargeBreakdownLoadedKey == chargeBreakdownKey,
              let row = chargeBreakdownRow, let recovery = row.recovery,
              let stored = chargeBreakdown, stored.day == row.day,
              abs(stored.score - recovery) < 0.001 else { return nil }
        return stored
    }

    /// The ordered "What shaped it" Charge drivers for the displayed Charge ring, biggest mover first. Empty for
    /// a calibrating night, and for a scored day the engine stored no breakdown for.
    private var chargeDrivers: [ChargeDriver] { matchedChargeBreakdown?.drivers ?? [] }

    /// The Charge confidence tier the engine stored with the displayed Charge, so the dot + tier tag in the
    /// sheet header agree with the breakdown.
    private var chargeBreakdownConfidence: ScoreConfidence { matchedChargeBreakdown?.confidence ?? .calibrating }

    /// The night's relative skin-temp marker for the displayed row (A5), or nil. Surfaced verbatim from
    /// `RecoveryScorer.skinTempRelative` (no recompute) so it reads identically to the Intelligence screen.
    private var chargeSkinTempRel: SkinTempRelative? {
        RecoveryScorer.skinTempRelative(deviationC: chargeBreakdownRow?.skinTempDevC)
    }

    /// #205 (one-word readiness read kept on the hero: Push / Maintain / Sleep). PURE mapping of the
    /// existing `ReadinessEngine.Level` so the hero keeps a glanceable verdict even though the full
    /// Readiness card folds into the Charge breakdown sheet (S4). `insufficient` returns nil (the hero then
    /// shows no readiness word, matching the old card hiding itself). Mirror EXACTLY in Kotlin.
    static func readinessWord(_ level: ReadinessEngine.Level) -> String? {
        switch level {
        case .primed:       return String(localized: "Push")
        case .balanced:     return String(localized: "Maintain")
        case .strained:     return String(localized: "Sleep")
        case .rundown:      return String(localized: "Sleep")
        case .insufficient: return nil
        }
    }

    // MARK: Component 2, explained score states (calibrating / carriedLastNight / needsStrap)

    /// The Charge (recovery) score's explained state for the selected day. Built ENTIRELY from the
    /// bindings the rings/tiles already drive, today's recovery, the running calibration count, the
    /// #543 carry-over, re-expressed through the honest `MetricTileState` precedence so the hero/tile show
    /// a clear state, detail and next step rather than a bare blank when there's no number. `calibrating`
    /// reports the nights REMAINING (seed gate minus banked), never a fabricated value.
    private var chargeScoreState: MetricTileState {
        MetricTileState.resolve(
            hasTodayValue: displayDay?.recovery != nil,
            calibratingNightsRemaining: recoveryCalibration.map { max(1, Baselines.minNightsSeed - $0) },
            carriedDate: lastScoredRecoveryDay.map { Self.lastChargeDateFmt($0.day) },
            carriedStale: lastScoredRecoveryDay.map {
                Self.isCarryStale(priorDayKey: $0.day, todayKey: selectedDayKey)
            } ?? false)
    }

    // MARK: Component 3, recording status

    /// The strap's live recording state, mapped from the connection, the live heart-rate sample, and the
    /// last-sync timestamp. Only TODAY carries a recording chip (a navigated past day isn't "recording
    /// now"), so this returns the honest state at offset 0 and `nil` otherwise (the chip then isn't
    /// rendered). "Recording" requires BOTH a live connection AND a current live HR sample, so a connected
    /// strap that isn't yet streaming HR reads as a last-sync / not-recording state, not a false "Recording".
    /// Resolves the recording state for the selected day from a `LiveState` snapshot. Takes `live` as a
    /// parameter rather than reading `self.live` so TodayView itself doesn't observe `LiveState` (see the
    /// PERF note on the missing `@EnvironmentObject live`); the small `RecordingStatusLight` subview that
    /// DOES observe `live` calls this. Past days aren't "recording", so it's nil off offset 0.
    static func recordingState(live: LiveState, selectedDayOffset: Int) -> RecordingState? {
        guard selectedDayOffset == 0 else { return nil }
        // #580, a connected WHOOP 5/MG streaming live HR but offloading no history reads "Connected,         // history sync is experimental on 5.0" rather than a WHOOP-4-style "not recording"/sync-error.
        // BLEManager only flips this true while connected + streaming, so it overrides the honest mapper.
        if live.connected && live.historySyncExperimental { return .historyExperimental }
        if live.connected && live.historicalSyncSessionState == .waitingForSecureHandshake { return .liveOnly }
        return RecordingState.resolve(connected: live.connected,
                                      heartRate: live.heartRate,
                                      lastSyncedAt: live.lastSyncedAt)
    }

    // MARK: Component 4, provenance badge (the real per-day merge winner)

    /// The display name for a derived score's per-day merge winner ("On-device" / "Whoop" / "Apple
    /// Health"), or nil when no source supplied that metric for the selected day (the badge is then
    /// hidden rather than guessing). Delegates to the PURE `provenanceDisplayLabel` mapper so the
    /// raw-source-id → spec-label mapping unit-tests without the live view.
    private func provenanceLabel(_ metricKey: String) -> String? {
        guard let raw = provenanceByMetric[metricKey] else { return nil }
        return Self.provenanceDisplayLabel(rawSource: raw, deviceId: repo.deviceId)
    }

    /// PURE mapper (unit-testable), a raw resolver source id onto the spec's provenance labels, given
    /// the strap's real `deviceId`. The NOOP-computed strap sibling (`deviceId + "-noop"`) reads
    /// "On-device" (scored on THIS device from the raw strap stream); the imported strap source
    /// (`deviceId`, normally "my-whoop") reads "Whoop"; the Apple-Health source reads "Apple Health".
    /// Any other real source (Mi Band, Health Connect, nutrition) keeps its `FusionSource.displayName`
    ///, still the genuine merge winner, never a blanket claim. Mirror EXACTLY in Kotlin.
    static func provenanceDisplayLabel(rawSource: String, deviceId: String) -> String {
        if rawSource == deviceId + "-noop" { return "On-device" }
        if rawSource == deviceId || rawSource == Repository.whoopSource { return "Whoop" }
        if rawSource == Repository.appleHealthSource { return "Apple Health" }
        // Fall back to the FusionSource display name for any other known source; else the raw id.
        return FusionSource(rawValue: rawSource)?.displayName ?? rawSource
    }

    /// The tint for a provenance badge, gold for Whoop, cyan for Apple Health, the positive status hue
    /// for on-device, matching the Data Sources footer so the same source reads the same colour on Today.
    private func provenanceTint(_ metricKey: String) -> Color {
        switch provenanceLabel(metricKey) {
        case "Whoop":       return StrandPalette.accent
        case "Apple Health": return StrandPalette.metricCyan
        default:            return StrandPalette.statusPositive
        }
    }

    // MARK: Apple Watch provenance (M1): "the watch is the sensor, NOOP is the brain"

    /// True when the selected day's value for `metricKey` was supplied by the Apple-Health source (a
    /// watch-only user's Charge/Sleep). The store source stays `apple-health` so the engines and the
    /// multi-source resolver are unchanged; the friendlier "Apple Watch" label + its confidence are a
    /// Today-only presentation layer over that source. We don't touch the cross-lane
    /// `provenanceDisplayLabel` (it's Kotlin-mirrored and feeds the Data Sources footer's "Apple Health").
    private func isWatchSourced(_ metricKey: String) -> Bool {
        Self.isWatchSource(provenanceByMetric[metricKey], appleHealthSource: Repository.appleHealthSource)
    }

    /// PURE (unit-testable), whether a resolved raw source id is the Apple-Health/watch source. Kept
    /// separate from the cross-lane `provenanceDisplayLabel` so the Today-only "Apple Watch" relabel never
    /// leaks into the Kotlin-mirrored footer mapping.
    static func isWatchSource(_ rawSource: String?, appleHealthSource: String) -> Bool {
        rawSource == appleHealthSource
    }

    /// PURE (unit-testable), the Today chip label for a resolved source, relabelling the Apple-Health
    /// source as "Apple Watch" (the device the audience knows) and otherwise deferring to the shared
    /// provenance label so Whoop / on-device read identically to the footer.
    static func todayProvenanceChipLabel(rawSource: String, deviceId: String, appleHealthSource: String) -> String {
        if rawSource == appleHealthSource { return "Apple Watch" }
        return provenanceDisplayLabel(rawSource: rawSource, deviceId: deviceId)
    }

    /// Resolves the badge from the exact point that supplied the displayed Sleep number. Imported WHOOP
    /// is eligible in every mode because it is already an authoritative dashboard source. NOOP V2 is
    /// eligible only after the authority flag is on; in shadow/off, a computed `sleep_performance` winner
    /// is legacy V1 and deliberately returns nil instead of receiving a false V2 label.
    static func displayedSleepSourcePoint(
        day: String,
        value: Double?,
        resolvedSource: String?,
        deviceId: String,
        v2IsAuthoritative: Bool,
        noopV2: [SleepScorePoint],
        whoop: [SleepScorePoint]
    ) -> SleepScorePoint? {
        guard let value, let resolvedSource else { return nil }
        let matching: ([SleepScorePoint]) -> SleepScorePoint? = { points in
            points.last { $0.day == day && $0.value == value }
        }
        if resolvedSource == deviceId || resolvedSource == Repository.whoopSource {
            return matching(whoop)
        }
        if v2IsAuthoritative,
           resolvedSource == deviceId + "-noop" || resolvedSource == Repository.whoopSource + "-noop" {
            return matching(noopV2)
        }
        return nil
    }

    /// True for a watch-context user with no strap supplying scores (Apple-Health days present and no WHOOP
    /// recovery banked anywhere). Used for the calibrating case, where there's no value yet so the resolver
    /// returns no winning source for `provenanceByMetric`, `isWatchSourced` can only fire once a number
    /// lands. Robust watch-only detection is the onboarding lane's job; this is the minimal Today-side gate
    /// so the "Needs more data" affordance shows for the obvious watch-only case without claiming a strap.
    private var isWatchOnlyContext: Bool {
        !appleDays.isEmpty && !repo.days.contains { $0.recovery != nil }
    }

    /// The Today chip label for a watch-sourced score: the audience knows the device, not the framework,
    /// so a watch-derived number reads "Apple Watch" rather than the generic "Apple Health" the footer uses.
    /// Delegates to the pure `todayProvenanceChipLabel` so the relabel logic is unit-tested.
    private func watchProvenanceLabel(_ metricKey: String) -> String {
        let raw = provenanceByMetric[metricKey] ?? Repository.appleHealthSource
        return Self.todayProvenanceChipLabel(rawSource: raw, deviceId: repo.deviceId,
                                             appleHealthSource: Repository.appleHealthSource)
    }

    /// The watch chip's confidence tier for the selected day, bound to the SAME `ScoreState` affordance the
    /// rest of the app uses (`ScoreStatePill`'s dot+label). Charge rides the HRV baseline exactly like the
    /// strap path, `.calibrating` until ~a week of nights, then `.building`, then `.solid` once trusted,     /// so an honest watch week reads differently from a thin one, never a blind number. Sleep follows whether
    /// the night actually has a score; any other key falls back to `.building`.
    private func watchScoreState(_ metricKey: String) -> ScoreState {
        let conf: ScoreConfidence
        switch metricKey {
        case "recovery":
            // Same HRV-baseline gate the Charge engine uses, fed by the loaded nightly SDNN history.
            let hrvBase = Baselines.foldHistory(repo.days.map(\.avgHrv), cfg: Baselines.hrvCfg)
            conf = ScoreConfidence.charge(recovery: displayDay?.recovery, hrvBaseline: hrvBase)
        case "sleep_performance":
            // A watch night with a Sleep score reads as built; without one it's still calibrating.
            conf = displayedRestScore != nil ? .building : .calibrating
        default:
            conf = .building
        }
        return InsightsHubView.scoreState(conf)
    }

    /// Whether a watch-context score is still calibrating for the selected day, so the chip area shows an
    /// honest "Needs more data" rather than a bare dash/number. Only meaningful on today (a past day with no
    /// value is missing data, not mid-calibration), mirroring `recoveryCalibration`'s today-only gate, and
    /// only when the value itself is absent (a scored watch day shows its "Apple Watch" chip + confidence).
    private func watchNeedsMoreData(_ metricKey: String) -> Bool {
        guard usesCurrentDayResolution, isWatchOnlyContext, !ringHasValue(metricKey) else { return false }
        return watchScoreState(metricKey) == .calibrating
    }

    /// Parses a stored `yyyy-MM-dd` day key in the device-local zone (matching how DailyMetric.day
    /// is written), local so a key never shifts a day under timezone conversion.
    private static let dayKeyParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
    /// "d MMM" for a stored `yyyy-MM-dd` day key, used by the carried-over Charge caption (#543) and the
    /// "Stale · …" / "Last scored · …" detail. A day outside the current year carries its year ("Dec 30, 2025"),
    /// so an old carry never reads as this year's. Falls back to the raw key if it can't be parsed so the
    /// caption is never empty.
    private static func lastChargeDateFmt(_ dayKey: String, now: Date = Date()) -> String {
        guard let date = dayKeyParser.date(from: dayKey) else { return dayKey }
        let f = DateFormatter()
        f.locale = Locale.current
        let sameYear = Calendar.current.isDate(date, equalTo: now, toGranularity: .year)
        f.setLocalizedDateFormatFromTemplate(sameYear ? "dMMM" : "dMMMy")
        return f.string(from: date)
    }

    /// On-device training-readiness synthesis (HRV / resting-HR / load). Read through the
    /// memoized cache so the full-history sort inside `evaluate` runs once per data change,
    /// not once per ~1 Hz `body` pass while HR streams.
    private var readiness: ReadinessEngine.Readiness {
        if derivedKey == todayInputKey, let d = derived { return d.readiness }
        return computeReadiness()
    }

    // MARK: Memoization plumbing (absorbs the 1 Hz live-HR body flood)

    /// Cached expensive derivations and the inputs they were built from.
    private struct TodayDerived { let readiness: ReadinessEngine.Readiness; let calibration: Int? }

    /// A cheap, O(1) fingerprint of the inputs `derived` depends on. Recomputed every render
    /// (and per accessor call), but it only holds counts + the identity of the first/last and
    /// today rows + the selected offset, so equality is fast and never walks the history.
    private struct TodayInputKey: Equatable {
        let loaded: Bool
        let daysCount: Int
        let firstDay: String?
        let lastDay: DailyMetric?
        let today: DailyMetric?   // covers repo.today?.recovery (calibration) and day rollover
        let offset: Int
        let refreshSeq: Int
    }

    private var todayInputKey: TodayInputKey {
        TodayInputKey(
            loaded: repo.loaded,
            daysCount: repo.days.count,
            firstDay: repo.days.first?.day,
            lastDay: repo.days.last,
            today: displayDay,
            offset: selectedDayOffset,
            refreshSeq: repo.refreshSeq)
    }

    private func computeReadiness() -> ReadinessEngine.Readiness {
        // Carry-over (#543): Readiness anchors on the day whose row carries today's vitals. Normally that's
        // today's logical day; right after the rollover today has no scored row, so `evaluate` would read
        // `.insufficient` and the whole Readiness card would VANISH while live HR ticks, the same blank
        // the carried Charge/Synthesis avoid. So when carrying, anchor Readiness on the last scored day's
        // key instead (the section header then stamps "Last night · <date>"). Honest: it's the real prior
        // read, not a fabricated today's, and today's own readiness wins the instant tonight is scored.
        let anchor = lastScoredRecoveryDay?.day ?? Repository.logicalDayKey(Date())
        return ReadinessEngine.evaluate(days: repo.days, today: anchor)
    }

    private func computeCalibration() -> Int? {
        guard usesCurrentDayResolution else { return nil }
        return repo.chargeCalibrationNights(asOf: selectedDayKey, hasRecovery: displayDay?.recovery != nil)
    }

    private func buildDerived() -> TodayDerived {
        TodayDerived(readiness: computeReadiness(), calibration: computeCalibration())
    }

    /// Synthesis-card copy while the recovery baseline calibrates; nil otherwise. Built as
    /// LocalizedStringKey literals so the String Catalog picks up the %lld patterns.
    private var calibrationStatus: LocalizedStringKey? {
        recoveryCalibration == nil ? nil : "Calibrating"
    }
    private var calibrationDetail: LocalizedStringKey? {
        guard let n = recoveryCalibration else { return nil }
        return "Learning your baseline, \(n) of \(Baselines.minNightsSeed) nights."
    }

    /// The iOS tab is already labelled "Today", and "Control Center" collides with the OS feature of
    /// that name (on both platforms). Match the tab on iOS; keep the established name on macOS.
    private var screenTitle: LocalizedStringKey {
        #if os(iOS)
        "Today"
        #else
        "Control Center"
        #endif
    }

    /// The shared header owns the page title; the local bar retains only the selected date.
    private var scaffoldTitle: LocalizedStringKey? { screenTitle }

    #if os(iOS)
    /// The day-nav label: relative for today/yesterday, else a short date.
    private var dayNavLabel: String {
        if notificationSelectedDayKey != nil { return selectedLogicalDay.formatted(date: .abbreviated, time: .omitted) }
        switch selectedDayOffset {
        case 0:  return String(localized: "Today")
        case 1:  return String(localized: "Yesterday")
        default:
            // Anchor to the LOGICAL day, not raw Date(), so the a11y date label agrees with the visible
            // date and the picker highlight in the 00:00-04:00 window (a raw Date() reads a calendar day
            // ahead there, mismatching at offset >= 2) (#16).
            return Self.navDayFmt.string(from: selectedLogicalDay)
        }
    }

    private static let navDayFmt: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()

    /// The selected day as a small locale-aware date. The top bar shows just this now, no "Today" /
    /// "Yesterday" word and no prev/next arrows. Day-change is by horizontal swipe or by tapping to open
    /// the picker; the date remains visible while the affordance is discoverable through accessibility.
    private var dayNavDateText: String {
        if notificationSelectedDayKey != nil { return selectedLogicalDay.formatted(date: .abbreviated, time: .omitted) }
        // At offset 0 date off the row the resolver actually surfaces (`repo.today?.day`, same as
        // `selectedDayKey`) so the top-bar date matches Android (which dates off `today?.day`) and the
        // data on screen, including the pre-04:00 case where `repo.today` is still the logical day's row
        // but raw `selectedLogicalDay` formatting could read a calendar day ahead (#15). Past offsets, and
        // a not-yet-banked today, fall back to the logical day.
        if usesCurrentDayResolution, let day = displayDay?.day, let date = Self.dayParser.date(from: day) {
            return Self.navDayFmt.string(from: date)
        }
        return Self.navDayFmt.string(from: selectedLogicalDay)
    }

    #endif

    /// #829 follow-up: the named coordinate space the day-swipe drag and the HR-chart frame reader share,
    /// declared on the scaffold's content stack (the view the swipe gesture is attached to), so the mask's
    /// containment check compares like with like. Content-relative, so it is scroll-position independent.
    /// OUTSIDE the iOS conditional: the `.coordinateSpace` modifier and the chart's frame reader compile
    /// on macOS too (only iOS consults the mask), so the constant must exist on both platforms.
    private static let daySwipeSpace = "todayDaySwipeSpace"
    #if os(iOS)

    /// #817 - the day-nav swipe. A horizontal drag flips the day: swipe right (toward today) to the newer
    /// day, swipe left to the older one. Gated so it only fires on a clearly-horizontal drag past a small
    /// threshold (vertical scrolling keeps winning), and clamped to `0 ... earliestDayOffset` so it can't
    /// reach a future day or step older than the earliest banked day. Mirrors the chevron bounds exactly.
    /// #829 follow-up: measured in the named `daySwipeSpace` and MASKED over the HR chart, a drag that
    /// starts inside the chart's frame belongs to the chart's pinch/pan/double-tap, never a day flip.
    private var daySwipeGesture: some Gesture {
        DragGesture(minimumDistance: 24, coordinateSpace: .named(Self.daySwipeSpace))
            .onEnded { value in
                // #829 follow-up: the chart owns every touch that starts within its frame (its pan is the
                // same horizontal drag). startLocation and hrChartFrame share the daySwipeSpace coordinate
                // space, so this containment check is layout-direction safe with no RTL special-casing.
                guard !hrChartFrame.contains(value.startLocation) else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                // Horizontal-dominant and far enough to count as a deliberate day flip.
                guard abs(dx) > abs(dy) * 1.5, abs(dx) > 50 else { return }
                // Swipe LEFT (dx < 0) -> OLDER day (+1 offset); swipe RIGHT -> NEWER day (-1 offset).
                let delta = dx < 0 ? 1 : -1
                let next = Self.clampedDayOffset(current: selectedDayOffset, delta: delta,
                                                 maxOffset: earliestDayOffset)
                guard next != selectedDayOffset else { return }
                withAnimation(StrandMotion.interactive) { notificationSelectedDayKey = nil; selectedDayOffset = next }
            }
    }

    /// Picker binding that converts a chosen date back to a whole-day offset (capped at today).
    private var dayPickerBinding: Binding<Date> {
        Binding(
            // Pre-highlight the LOGICAL day for the current offset (not raw Date()), so in the 00:00-04:00
            // window the calendar opens on the day actually shown rather than a calendar day ahead (#16).
            get: { selectedLogicalDay },
            set: { newValue in
                // Offset from today's logical day (pure helper, unit-tested), so a pick in the rollover
                // window maps to the same offset the visible date and a11y label count back from (#16).
                notificationSelectedDayKey = nil
                selectedDayOffset = Self.pickedDayOffset(pickedDate: newValue,
                                                         anchorLogicalDay: Repository.logicalDay(Date()))
                showDayPicker = false
            }
        )
    }

    /// The selected day, small and secondary, set inline after the pinned "Today" title. Tapping opens the
    /// calendar sheet. Day-change by swipe still works; this stays discoverable through accessibility.
    private var dateAccessory: AnyView? {
        AnyView(
            Button { showDayPicker = true } label: {
                HStack(spacing: 4) {
                    animatedDayNavText
                        .font(StrandFont.caption)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(StrandFont.micro.weight(.semibold))
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(dayNavLabel). Swipe or tap to change day")
            .accessibilityIdentifier("today.dateButton")
        )
    }

    /// Keep the date visible while preserving the lightweight numeric transition when the selected day
    /// changes. This does not own or mutate the day cursor.
    @ViewBuilder private var animatedDayNavText: some View {
        if #available(iOS 17.0, *) {
            Text(dayNavDateText)
                .contentTransition(.numericText())
                .animation(reduceMotion ? nil : StrandMotion.value, value: selectedDayOffset)
        } else {
            Text(dayNavDateText)
                .contentTransition(.opacity)
                .animation(reduceMotion ? nil : StrandMotion.fade, value: selectedDayOffset)
        }
    }
    #endif

    /// The Updates "ringer": a bell button (~30pt) with a small gold unread-count badge. Tapping opens
    /// the Updates inbox sheet. Shared by the iOS top bar and the macOS toolbar.
    private var updateBell: some View {
        Button { showUpdatesInbox = true } label: {
            Image(systemName: updateStore.unreadCount > 0 ? "bell.badge" : "bell")
                .font(.system(size: 18))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(StrandPalette.textSecondary)
                .frame(width: 34, height: 34)
                .overlay(alignment: .topTrailing) {
                    if updateStore.unreadCount > 0 {
                        Text("\(min(updateStore.unreadCount, 99))")
                            .font(StrandFont.rounded(9))
                            .monospacedDigit()
                            .foregroundStyle(StrandPalette.onInk)
                            // Fixed 14pt square + Circle() = a true CIRCLE on both platforms, kept INSIDE
                            // the 34pt bell frame (offset -1,1) so the macOS toolbar (at the window's top
                            // edge) no longer clips the badge's top (2026-06-23).
                            .frame(width: 14, height: 14)
                            .background(Circle().fill(StrandPalette.statusCritical))
                            .offset(x: -1, y: 1)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(updateStore.unreadCount > 0
                            ? "Updates, \(updateStore.unreadCount) unread"
                            : "Updates")
    }

    /// The local hour driving the day-cycle scene. DEBUG promo harness: a pinned `--demo-hour` frame
    /// overrides it; otherwise (and always in Release) the live clock hour. Byte-identical in Release.
    private var demoSceneHour: Int {
        #if DEBUG
        return DemoDayHarness.hour ?? Calendar.current.component(.hour, from: Date())
        #else
        return Calendar.current.component(.hour, from: Date())
        #endif
    }

    // MARK: - Paper Today (S1)

    private func buildScreenSnapshot() -> TodayScreenSnapshot {
        let key = displayDayKey
        let day = displayDay
        let firstPaint = firstPaintSnapshot(for: key)
        let nowTimestamp = Int(Date().timeIntervalSince1970)
        // A morning handoff can contain yesterday's completed Recovery/Sleep. Those values remain visible
        // with an explicit age label. Strain is different: an older snapshot value must not become today's
        // current strain after the logical-day boundary.
        let recoveryMetric = Self.firstPaintMetric(
            .recovery, snapshot: firstPaint, selectedDayOffset: key.offset,
            currentLogicalDay: key.logicalKey, currentLocalDay: key.localKey)
        let strainMetric = Self.firstPaintMetric(
            .strain, snapshot: firstPaint, selectedDayOffset: key.offset,
            currentLogicalDay: key.logicalKey, currentLocalDay: key.localKey)
        let sleepMetric = Self.firstPaintMetric(
            .sleepScore, snapshot: firstPaint, selectedDayOffset: key.offset,
            currentLogicalDay: key.logicalKey, currentLocalDay: key.localKey)
        let charge = recoveryMetric?.value ?? (firstPaint == nil ? day?.recovery : nil)
        let effort = Self.renderedStrainValue(
            firstPaint: firstPaint,
            strainMetric: strainMetric,
            fallback: firstPaint == nil ? effortStrain(day) : nil
        )
        let strain = effort.map { StrainScale.displayValue(fromStored: $0) }
        let rest = sleepMetric?.value ?? displayedRestScore
        let pillars = [
            TodayPillarModel(
                id: "recovery", label: String(localized: "Recovery"), value: charge, maximum: 100,
                valueText: charge.map { "\(Int($0.rounded()))" } ?? "—",
                state: Self.paperScoreState(charge, kind: .charge),
                detail: carriedMetricDetail(.recovery, value: recoveryMetric, snapshot: firstPaint,
                                            currentLogicalDay: key.logicalKey,
                                            currentLocalDay: key.localKey, nowTimestamp: nowTimestamp),
                accent: charge.map { RecoveryBands.color(for: $0) } ?? StrandPalette.recoveryData,
                bandTicks: [0.34, 0.67]
            ),
            TodayPillarModel(
                id: "strain", label: String(localized: "Strain"), value: strain, maximum: 21,
                valueText: strain.map { String(format: "%.1f", $0) } ?? "—",
                state: Self.paperScoreState(effort, kind: .effort),
                detail: carriedMetricDetail(.strain, value: strainMetric, snapshot: firstPaint,
                                            currentLogicalDay: key.logicalKey,
                                            currentLocalDay: key.localKey, nowTimestamp: nowTimestamp),
                accent: StrandPalette.strainAccent
            ),
            TodayPillarModel(
                id: "sleep", label: String(localized: "Sleep"), value: rest, maximum: 100,
                valueText: rest.map { "\(Int($0.rounded()))" } ?? "—",
                state: Self.paperScoreState(rest, kind: .rest),
                detail: carriedMetricDetail(.sleepScore, value: sleepMetric, snapshot: firstPaint,
                                            currentLogicalDay: key.logicalKey,
                                            currentLocalDay: key.localKey, nowTimestamp: nowTimestamp)
                    ?? day.map(sleepValue),
                accent: StrandPalette.sleepAccent
            ),
        ]
        let midnight = Calendar.current.startOfDay(for: selectedLogicalDay)
        let cutoff = (hrPoints.last?.date ?? selectedLogicalDay).addingTimeInterval(-2 * 60 * 60)
        let heartSamples = hrPoints
            .filter { $0.date >= cutoff }
            .suffix(240)
            .enumerated()
            .map { index, point in
                HRTrackPoint(id: index, t: point.date.timeIntervalSince(midnight), bpm: point.value)
            }
        // The Calories card resolves its day and sparkline once per snapshot build: the glance line, the tile value
        // and the tile sparkline all read it, and each used to resolve it again.
        let calories = caloriesCard
        let tiles = enabledDashboardCards.map { healthDashboardTile($0, day: day, calories: calories) }
        let stressTargetDay = day?.day ?? selectedDayKey
        let stressDaily = usesCurrentDayResolution
            ? stressToday
            : StressPresentation.dailyScore(
                for: stressTargetDay,
                days: repo.days,
                stored: stressStored
            )
        let stressIntraday = usesCurrentDayResolution ? daytimeStress : nil
        let stressHasHistory = usesCurrentDayResolution
            ? stressHistoryAvailable
            : StressPresentation.historyAvailable(
                for: stressTargetDay,
                days: repo.days,
                stored: stressStored
            )
        let stressMode = StressPresentation.mode(
            dailyAvailable: stressDaily != nil,
            intraday: stressIntraday,
            historyAvailable: stressHasHistory
        )
        let stressValue = StressPresentation.headlineScore(
            dailyScore: stressDaily,
            intraday: stressIntraday
        )
        return TodayScreenSnapshot(
            hero: .init(pillars: TodaySummaryPreferences.orderedValues(pillars, raw: summaryMetricsRaw, id: \.id),
                        glance: paperGlanceText(calories: calories),
                        showsWorkoutAction: usesCurrentDayResolution),
            heart: .init(samples: heartSamples, restingHR: day?.restingHr.map(Double.init)),
            stress: .init(
                hours: usesCurrentDayResolution ? stressRibbonSlots : Array(repeating: nil, count: 24),
                value: stressValue,
                nowHour: demoSceneHour,
                dateContext: usesCurrentDayResolution
                    ? .today
                    : .historical(date: selectedLogicalDay),
                presentationMode: stressMode,
                baselineBuilding: !stressHasHistory && stressDaily == nil
            ),
            health: .init(tiles: tiles)
        )
    }

    private func refreshScreenSnapshot() {
        screenSnapshot = buildScreenSnapshot()
    }

    /// Metadata changes and day changes cancel the previous task through this key. The revision is bumped
    /// by the one-shot task itself when the next deadline is reached.
    private var firstPaintFreshnessScheduleKey: String {
        let key = displayDayKey
        return "\(key.refreshSeq)|\(key.todayHealthSnapshotRevision)|\(key.offset)|\(key.logicalKey)|\(key.localKey)|\(key.selectedDayKey)|exact:\(key.exactDaySelection)|\(firstPaintFreshnessScheduleRevision)"
    }

    private func refreshFirstPaintFreshnessWhenDue() async {
        let key = displayDayKey
        let nowTimestamp = Int(Date().timeIntervalSince1970)
        guard let deadline = Self.nextFirstPaintFreshnessDeadline(
            snapshot: firstPaintSnapshot(for: key),
            selectedDayOffset: key.offset,
            currentLogicalDay: key.logicalKey,
            currentLocalDay: key.localKey,
            nowTimestamp: nowTimestamp
        ) else { return }
        let delay = deadline - nowTimestamp
        guard delay > 0 else { return }
        do {
            try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
        } catch {
            return
        }
        guard !Task.isCancelled else { return }
        firstPaintFreshnessScheduleRevision &+= 1
        refreshScreenSnapshot()
    }

    /// Today's sections: dials and glance, a workout suggestion when there is one, the current-day training target, Live Heart Rate,
    /// Stress and Health Monitor. Exactly one hairline sits between each adjacent pair and none after the last;
    /// every separator shows the same visible gap above and below (see `TodaySectionSeparator`). The
    /// conditional cards above (alert banner, active workout, syncing note) are outside this rule
    /// and keep the column's normal spacing.
    @ViewBuilder
    private var paperSections: some View {
        if screenSnapshot != nil {
            VStack(alignment: .leading, spacing: 0) {
                paperPillarCard
                // Below the rings and "Today at a glance", so a suggestion never pushes the scores down. It draws
                // its own leading hairline, so there is no gap when there is nothing to suggest.
                autoWorkoutSuggestion
                if selectedDayOffset == 0 && selectedDayKey == Repository.logicalDayKey(Date()) {
                    TodaySectionSeparator(above: 12, below: 13.3)
                    DailyTrainingTargetSection()
                }
                TodaySectionSeparator(above: 12, below: 13.3)
                paperLiveHeartRateCard
                TodaySectionSeparator(above: 15, below: 13.3)
                paperStressCard
                TodaySectionSeparator(above: 15, below: 13.3)
                paperHealthMonitorCard
                // Heads-Up reads the newest nights, so it belongs to today only (also before today's row exists,
                // or between midnight and the 04:00 roll). It draws its own hairline and nothing at all before the
                // day history first loads.
                if usesCurrentDayResolution {
                    TodayHeadsUpSection(onOpen: { showingHeadsUp = true })
                }
            }
        }
    }

    @ViewBuilder
    private var autoWorkoutSuggestion: some View {
        #if DEBUG
        // `--demo-auto-workout`: a synthetic suggestion, so the card can be captured without a strap.
        AutoWorkoutCard(demoCandidate: ProcessInfo.processInfo.arguments.contains("--demo-auto-workout")
            ? Self.demoAutoWorkout : nil)
        #else
        AutoWorkoutCard()
        #endif
    }

    @ViewBuilder
    private var paperPillarCard: some View {
        if let screenSnapshot {
            TodaySnapshotHeroSection(
                snapshot: screenSnapshot.hero,
                onPillar: { id in
                    switch id {
                    case "recovery": paperPillarDetail = .charge
                    case "strain": paperPillarDetail = .effort
                    case "sleep": paperPillarDetail = .rest
                    default: break
                    }
                },
                onOpenWorkouts: { showingTodayWorkouts = true },
                onStartWorkout: { router.beginWorkout() },
                onOpenActiveWorkout: { router.openActiveWorkout() }
            )
        }
    }

    static func paperScoreState(_ value: Double?, kind: PaperPillarDetailKind) -> String {
        guard let value else {
            return kind == .charge ? String(localized: "Not rated") : String(localized: "Not available")
        }
        if kind == .effort {
            return StrainScale.band(StrainScale.displayValue(fromStored: value)).title
        }
        // Recovery gets the word its colour already follows; the sleep pillar keeps its own scale.
        if kind == .charge { return RecoveryBands.word(for: value) }
        switch value {
        case ..<35: return String(localized: "Low")
        case ..<70: return String(localized: "Moderate")
        default: return String(localized: "Good")
        }
    }

    private func paperGlanceText(calories card: HealthDailyPick.CaloriesCard) -> String {
        let day = displayDay
        // `selectedDayKey` builds Dates, Calendars and a String(format:) per read: take it once, never per element.
        let dayKey = selectedDayKey
        let phoneSteps = Self.phoneSteps(on: dayKey, in: appleDays)
        let steps = TodaySteps(daily: day?.steps, apple: phoneSteps, estimate: stepsEstByDay[dayKey])
            .value.map { intString(Double($0)) } ?? "—"
        let calories = caloriesString(card)
        let dayStart = Calendar.current.startOfDay(for: selectedLogicalDay)
        let dayEnd = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart
        let workoutCount = workouts.filter {
            let start = Date(timeIntervalSince1970: TimeInterval($0.startTs))
            return start >= dayStart && start < dayEnd
        }.count
        let workoutWord = workoutCount == 1 ? String(localized: "workout") : String(localized: "workouts")
        return "\(workoutCount) \(workoutWord) · \(steps) steps · \(calories) cal"
    }

    @ViewBuilder
    private var paperLiveHeartRateCard: some View {
        if let screenSnapshot {
            TodaySnapshotHeartSection(snapshot: screenSnapshot.heart,
                                      onOpen: { showingHeartRateTimeline = true })
                .equatable()
        }
    }

    private var stressRibbonTaskKey: ForegroundStressTaskKey {
        ForegroundStressTaskKey(scope: repo.stressReadScope, personalBaseline: personalStressBaselineEnabled,
                                calendarRevision: stressCalendarRevision)
    }

    private func loadDaytimeStressForRibbon() async {
        let requestID = stressRibbonLoadState.begin()
        // Invalidate the cached dashboard presentation before the replacement read suspends.
        refreshScreenSnapshot()
        guard stressScenePhase == .active else {
            _ = stressRibbonLoadState.finish(.cancelled, requestID: requestID)
            return
        }
        guard await repo.storeHandle() != nil else { return }
        let requestKey = stressRibbonTaskKey
        do {
            let read = try await repo.foregroundStressRead(personalBaseline: personalStressBaselineEnabled)
            guard !Task.isCancelled, stressRibbonLoadState.owns(requestID),
                  requestKey == stressRibbonTaskKey, read.scope == repo.stressReadScope else { return }
            loadedDaytimeStress = read.daytime
            publishedStressRibbonKey = requestKey
            _ = stressRibbonLoadState.finish(.loaded, requestID: requestID)
            refreshScreenSnapshot()
        } catch is CancellationError {
            _ = stressRibbonLoadState.finish(.cancelled, requestID: requestID)
        } catch {
            guard !Task.isCancelled, stressRibbonLoadState.owns(requestID),
                  requestKey == stressRibbonTaskKey else { return }
            loadedDaytimeStress = nil
            publishedStressRibbonKey = requestKey
            _ = stressRibbonLoadState.finish(.failed("Stress signals could not refresh."), requestID: requestID)
            refreshScreenSnapshot()
        }
    }

    /// 24 hour-slots for the ribbon: scored hours carry their 0–3 level and every
    /// missing hour stays nil. The daily rollup never fabricates an hourly history.
    private var stressRibbonSlots: [Double?] {
        StressTimelineSlots.map((daytimeStress?.hours ?? []).map { ($0.hour, $0.level) })
    }

    /// The ONE canonical Stress detail. Both Today entry points (the paper module below and the
    /// "Your cards" Stress row) push this same screen, so the routes can't drift apart the way
    /// they did while the module still opened the retired PaperPillarDetailView stress sheet.
    private var stressDetail: some View { StressView() }

    @ViewBuilder
    private var paperStressCard: some View {
        if let screenSnapshot {
            TodaySnapshotStressSection(snapshot: screenSnapshot.stress,
                                       onOpen: { showingStressDetail = true })
                .equatable()
        }
    }

    fileprivate static func paperClockLabel(_ seconds: TimeInterval) -> String {
        // HRTrackPoint.t is a nominal seconds-from-midnight coordinate for this compact live card,
        // not a civil-day boundary. Keep the display coordinate bounded to one clock face.
        let nominalClockSpan = TimeInterval(24 * 60 * 60)
        let normalized = min(max(seconds, 0), nominalClockSpan)
        let date = Calendar.current.startOfDay(for: Date()).addingTimeInterval(normalized)
        return paperClockFormatter.string(from: date)
    }

    private static var paperClockFormatter: DateFormatter { AppClock.hourMinuteFormatter() }

    #if DEBUG
    /// The window `--demo-auto-workout` suggests: a 35-minute walk that ended five minutes ago.
    private static var demoAutoWorkout: DetectedWorkout {
        let end = Int(Date().timeIntervalSince1970) - 5 * 60
        return DetectedWorkout(startSec: end - 35 * 60, endSec: end, avgBpm: 112, peakBpm: 131, durationMin: 35)
    }
    #endif

    private func paperStressState(_ value: Double?) -> LocalizedStringKey {
        guard let value else { return "Calibrating" }
        switch value {
        case ..<1: return "Low"
        case ..<2: return "Moderate"
        default: return "High"
        }
    }

    @ViewBuilder
    private var paperHealthMonitorCard: some View {
        if let screenSnapshot {
            TodaySnapshotHealthSection(
                snapshot: screenSnapshot.health,
                onTile: { id in
                    guard let card = DashboardCard(rawValue: id) else { return }
                    selectedDashboardDestination = card
                    showingDashboardDestination = true
                },
                onShowAll: { showingDashboardCatalog = true },
                onDataSources: { showingDashboardDataSources = true }
            )
            .equatable()
        }
    }

    private func healthDashboardTile(
        _ card: DashboardCard, day: DailyMetric?, calories: HealthDailyPick.CaloriesCard? = nil
    ) -> HealthDashboardTileModel {
        let skinTemperature = card == .skinTemp ? resolvedSkinTemperaturePresentation(for: day) : nil
        let fullValue = dashboardValue(card, day: day, skinTemperature: skinTemperature?.current, calories: calories)
        let unit = card.unit.isEmpty ? nil : card.unit
        let value = unit.map { fullValue.replacingOccurrences(of: " \($0)", with: "") } ?? fullValue
        return HealthDashboardTileModel(
            id: card.id, icon: card.icon, label: card.title, value: value, unit: unit,
            detail: skinTemperature.flatMap { Self.skinTemperatureAgeLabel(ageDays: $0.current.ageDays) }
                ?? (card == .fitnessAge ? monthDelta("fitness_age", card: card)
                    : card == .vitality ? monthDelta("vitality", card: card) : nil),
            spark: dashboardSpark(card, day: day, skinTemperature: skinTemperature, calories: calories),
            rail: dashboardRail(card, day: day, skinTemperature: skinTemperature), accent: dashboardTint(card)
        )
    }

    private var dashboardCatalogItems: [DashboardCatalogItem] {
        let day = displayDay
        return DashboardCardPrefs.eligibleCards(hydrationEnabled: hydrationEnabled).map {
            let skinTemperature = $0 == .skinTemp ? resolvedSkinTemperaturePresentation(for: day) : nil
            return DashboardCatalogItem(
                card: $0,
                value: dashboardValue($0, day: day, skinTemperature: skinTemperature?.current),
                spark: dashboardSpark($0, day: day, skinTemperature: skinTemperature),
                tint: dashboardTint($0)
            )
        }
    }

    private func dashboardSpark(
        _ card: DashboardCard,
        day: DailyMetric? = nil,
        skinTemperature: DatedHealthMetricPresentation? = nil,
        calories: HealthDailyPick.CaloriesCard? = nil
    ) -> [Double] {
        switch card {
        // The per-source metricSeries these keys read is only populated for imported/legacy data; a strap-only
        // account keeps these values on the daily rows, so fall back to the last 14 daily rows (as Steps and
        // Skin Temp already do) instead of drawing nothing.
        case .hrv: return nonEmpty(sparks["hrv"]) ?? dailySpark { $0.avgHrv }
        case .restingHr: return nonEmpty(sparks["rhr"]) ?? dailySpark { $0.restingHr.map(Double.init) }
        case .respiratory: return nonEmpty(sparks["resp_rate"]) ?? dailySpark { $0.respRateBpm }
        case .bloodOxygen: return nonEmpty(sparks["spo2"]) ?? dailySpark { $0.spo2Pct }
        case .stress:
            return nonEmpty(StressModel(days: repo.days, stored: stressStored)?.sparkValues) ?? []
        case .skinTemp:
            return skinTemperature?.history
                ?? resolvedSkinTemperaturePresentation(for: day)?.history
                ?? []
        case .sleep: return nonEmpty(sparks["sleep_total_min"]) ?? dailySpark { $0.totalSleepMin }
        // Cumulative day totals: today is still filling in, so its partial value would read as a cliff.
        case .steps:
            if let series = nonEmpty(sparks["steps"]) {
                return droppingPartialToday(series, lastDay: stepsSparkLastDay)
            }
            return droppingPartialToday(dailySpark { $0.steps.map(Double.init) },
                                        lastDay: repo.days.suffix(14).last(where: { $0.steps != nil })?.day)
        case .calories:
            let card = calories ?? caloriesCard
            // The card's sparkline ends on the shown day's own number whenever it has one.
            return droppingPartialToday(card.sparkline, lastDay: card.value != nil ? selectedDayKey : nil)
        default: return []
        }
    }

    /// Ends a cumulative metric's sparkline on yesterday when the series' last point is today's still-filling total.
    /// `lastDay` is the day key of that last point (nil when unknown, which never drops). Today is the logical day
    /// the repository keys `days` by.
    private func droppingPartialToday(_ values: [Double], lastDay: String?) -> [Double] {
        guard values.count > 2, let lastDay, lastDay == Repository.logicalDayKey(Date()) else { return values }
        return Array(values.dropLast())
    }

    private func nonEmpty(_ values: [Double]?) -> [Double]? {
        guard let values, values.count > 1 else { return nil }
        return values
    }

    /// The last 14 daily rows' value for one metric, skipping days without it.
    private func dailySpark(_ value: (DailyMetric) -> Double?) -> [Double] {
        repo.days.suffix(14).compactMap(value)
    }

    /// Slow-moving scores (Fitness Age, Vitality) read as a change over the last month rather than a flat line.
    private func monthDelta(_ key: String, card: DashboardCard) -> String? {
        guard let values = sparks[key], values.count > 1, let first = values.first, let last = values.last else { return nil }
        let delta = Int((last - first).rounded())
        if delta == 0 { return String(localized: "Steady this month") }
        let magnitude = abs(delta)
        let down = delta < 0
        if card == .fitnessAge {
            return down ? String(localized: "↓\(magnitude) yrs this month") : String(localized: "↑\(magnitude) yrs this month")
        }
        return down ? String(localized: "↓\(magnitude) this month") : String(localized: "↑\(magnitude) this month")
    }

    private func dashboardRail(
        _ card: DashboardCard,
        day: DailyMetric?,
        skinTemperature: DatedHealthMetricPresentation? = nil
    ) -> HealthTileRail {
        switch card {
        case .hrv:
            return vitalRail(value: day?.avgHrv, history: sparks["hrv"] ?? [],
                             population: 40...120, cfg: Baselines.hrvCfg)
        case .restingHr:
            return vitalRail(value: day?.restingHr.map(Double.init), history: sparks["rhr"] ?? [],
                             population: 40...60, cfg: Baselines.restingHRCfg)
        case .respiratory:
            return vitalRail(value: day?.respRateBpm ?? sparks["resp_rate"]?.last,
                             history: sparks["resp_rate"] ?? [], population: 12...20, cfg: Baselines.respCfg)
        case .bloodOxygen:
            return vitalRail(value: day?.spo2Pct, history: [], population: 95...100, cfg: nil)
        case .skinTemp:
            guard let skinTemperature else { return .none }
            let value = skinTemperature.current.value
            let absolute = VitalBands.isAbsoluteSkinTemp(value)
            let population: ClosedRange<Double> = absolute ? (33.0...36.0) : (-0.6...0.6)
            return vitalRail(value: value,
                             history: VitalBands.skinTempHistory(
                                matching: value,
                                in: skinTemperature.history.map(Optional.some)
                             ).compactMap { $0 },
                             population: population,
                             cfg: absolute ? Baselines.metricCfg["skin_temp"] : VitalBands.skinTempDeviationCfg)
        case .hydration:
            guard let goal = hydrationGoalML, goal > 0 else { return .none }
            return .progress((hydrationTotalML ?? 0) / Double(goal))
        default:
            return .none
        }
    }

    private func vitalRail(value: Double?, history: [Double], population: ClosedRange<Double>,
                           cfg: MetricCfg?) -> HealthTileRail {
        guard let value else { return .none }
        let prior = history.last == value ? Array(history.dropLast()) : history
        let baseline = cfg.map { Baselines.foldHistory(prior.map(Optional.some), cfg: $0) }
        let typical: ClosedRange<Double>
        if let baseline, baseline.trusted {
            let lower = baseline.baseline - VitalBands.sigmaK * baseline.spread
            let upper = baseline.baseline + VitalBands.sigmaK * baseline.spread
            typical = lower...upper
        } else {
            typical = population
        }
        let result = VitalBands.band(value: value, history: prior.map(Optional.some),
                                     populationRange: population, cfg: cfg)
        let low = min(value, typical.lowerBound)
        let high = max(value, typical.upperBound)
        let padding = max((high - low) * 0.15, 0.1)
        let domain = (low - padding)...(high + padding)
        let span = max(domain.upperBound - domain.lowerBound, 0.001)
        let normalize: (Double) -> Double = { ($0 - domain.lowerBound) / span }
        return .typical(position: normalize(value),
                        range: normalize(typical.lowerBound)...normalize(typical.upperBound),
                        inRange: result.band != .outOfRange)
    }

    var body: some View {
        Group {
            if appModel != nil {
                dashboard
            } else {
                Color.clear
            }
        }
        // Keep broad AppModel observation in this inert leaf. The root retains only a stable reference, so
        // a live HR/workout publication cannot re-evaluate the full Today dashboard.
        .background(AppModelReferenceCapture(reference: $appModel))
    }

    private var dashboard: some View {
        ScreenScaffold(title: scaffoldTitle, onRefresh: {
                           model.ble.syncNow()
                           _ = await repo.refresh(.currentDay)
                           // Raw-only corrections need not change daily rows or refreshSeq.
                           stressCalendarRevision &+= 1
                       },
                       // PERF (scroll): lazy column so the scaffold materialises Today's content on demand.
                       // Today supplies its own inner eager VStack (below), so the staggered section reveal is
                       // unchanged, this only defers building the single inner stack until it scrolls in.
                       // Byte-identical layout (LazyVStack == eager VStack alignment/spacing/header).
                       lazy: true,
                       // R7: Paper is the one Today surface. The retired day-scene preference remains
                       // stored for compatibility but no longer changes the rendered root.
                       topBackground: nil,
                       titleAccessory: dateAccessory,
                       showsDeviceStatusPanel: true) {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                #if !os(iOS)
                DayNavBar(selectedOffset: selectedDayOffset,
                          today: Repository.logicalDay(Date())) { notificationSelectedDayKey = nil; selectedDayOffset = $0 }
                #endif
                HealthAlertBanner(onOpen: { showingHeadsUp = true })
                // Keeps an empty Recovery honest while a historical offload is still writing: only when the displayed
                // day has no Recovery yet (the header spinner covers an ordinary sync).
                if displayDay?.recovery == nil { SyncingHistoryNoteIfBackfilling() }
                paperSections
                // D17 (Easton, 2026-07-10): Key Metrics section removed — it duplicated the
                // pillar trio + Health Monitor. The editor/prefs code stays; only the Today
                // rendering is gone.
            }
            #if os(iOS)
            // #817 - horizontal swipe to change day. A right-swipe (positive X) steps to the NEWER day
            // (toward today), a left-swipe to the OLDER day, both clamped by `clampedDayOffset` so it can't
            // pass today or go older than the earliest banked day - the same bounds the chevrons use. A
            // height/width ratio gate keeps a near-vertical scroll from registering as a day swipe, and a
            // ~50pt minimum distance avoids stray taps flipping the day. minimumDistance lets the scroll view
            // win short drags so vertical scrolling is unaffected. #829 follow-up: the gesture is masked over
            // the HR chart's frame (see daySwipeGesture), the chart's own pinch/pan owns that region.
            .gesture(daySwipeGesture)
            #endif
            // #829 follow-up: the shared space the day-swipe drag + the HR-chart frame reader both measure
            // in (see daySwipeSpace). Declared on BOTH platforms so the chart's `.named` frame lookup is
            // always defined; only iOS reads it (the swipe is iOS-only, macOS never consults the mask).
            .coordinateSpace(name: Self.daySwipeSpace)
            .onPreferenceChange(HRChartFrameKey.self) { hrChartFrame = $0 }
            // #755: mirror `LiveState.backfilling` into `liveBackfillingFlag` WITHOUT TodayView observing
            // LiveState (which would re-flood `body` ~1 Hz, see the top-of-type note). The bridge is a
            // zero-size leaf in `.background` (no layout impact) that owns the observation and pushes only
            // the boolean EDGE up. loadAll reads the flag to defer the heavy history-wide reads during an
            // active offload; the off→false edge below re-runs them as a safety net to the coalesced refresh.
            .background(BackfillFlagBridge(flag: $liveBackfillingFlag))
        }
        // Reload when the data refreshes OR the selected day changes, the HR trend and Sleep score are
        // day-scoped, so navigating must re-fetch them for the newly selected window.
        .task(id: TodayLoadKey(
            seq: repo.refreshSeq,
            offset: selectedDayOffset,
            presentationDay: "\(presentationDayLoadKey)|canonical:\(repo.canonicalHealth.presentationRevision)"
        )) { await loadAll() }
        // Foreground-only and independent of the daily-history cache: toggling the personal lens must
        // refresh the hourly ribbon even when the stored daily scores did not change.
        .task(id: stressRibbonTaskKey) { await loadDaytimeStressForRibbon() }
        .onChangeCompat(of: stressScenePhase) { _ in
            stressCalendarRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .receive(on: DispatchQueue.main)) { _ in
            stressCalendarRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name.NSSystemTimeZoneDidChange)
            .receive(on: DispatchQueue.main)) { _ in
            if notificationSelectedDayKey != nil { notificationTimeZoneIdentifier = TimeZone.current.identifier }
            stressCalendarRevision &+= 1
        }
        // Freshness is time-based even while the repository is quiet. This is a one-shot task, not a
        // periodic redraw: it wakes only at the earliest direct metric-evidence expiry.
        .task(id: firstPaintFreshnessScheduleKey) { await refreshFirstPaintFreshnessWhenDue() }
        // #989: hydration writes don't bump refreshSeq, so the card needs its own triggers, a logged /
        // edited / deleted drink (hydrationSeq) and the Settings feature toggle both re-read just the two
        // hydration fields. Cheap (one metricSeries row), never re-runs the heavy loads.
        .task(id: repo.hydrationSeq) { await reloadHydration() }
        .onChangeCompat(of: hydrationEnabled) { _ in
            refreshScreenSnapshot()
            Task { await reloadHydration() }
        }
        .onChangeCompat(of: dashboardCardsRaw) { _ in refreshScreenSnapshot() }
        .onChangeCompat(of: summaryMetricsRaw) { _ in refreshScreenSnapshot() }
        // #755: NO per-edge safety net here, on purpose. A deep offload segments into many slices that each
        // flip `backfilling` false→true, so re-running the heavy history-wide reads on that edge would re-fire
        // them dozens of times mid-offload and re-create the very write-contention this fix removes. The
        // deferred reads land via the SINGLE coalesced trigger instead: AppModel's debounced
        // `backfillDataAvailableAt`
        // sink fires one refresh ~2s after the offload quiesces, which bumps `refreshSeq` and re-fires the
        // task above with `backfilling` now settled false (and a return-to-tab re-fires it too). If that final
        // refresh diffs byte-identical, nothing new landed, so the already-shown history-wide data is correct.
        // Persist the freshly-built derivations so subsequent (1 Hz) renders with the same
        // inputs hit the cache instead of recomputing. Writing @State during `body` is not
        // allowed, so commit it after layout, the memoized accessors already return the
        // correct value for the change frame, so there is no flash and no missed update.
        // macOS-13-safe single-param onChange.
        .onChangeCompat(of: todayInputKey) { newKey in
            derived = buildDerived()
            derivedKey = newKey
            refreshScreenSnapshot()
        }
        .onChangeCompat(of: displayDayKey) { _ in
            refreshDisplayDaySnapshot()
            refreshScreenSnapshot()
        }
        .onAppear {
            refreshDisplayDaySnapshot()
            if !dashboardCardsNormalizedV2 {
                dashboardCardsRaw = DashboardCardPrefs.encode(
                    DashboardCardPrefs.migratedSelection(dashboardCardsRaw,
                                                         hydrationEnabled: hydrationEnabled))
                dashboardCardsNormalizedV2 = true
            }
            if derivedKey != todayInputKey {
                derived = buildDerived()
                derivedKey = todayInputKey
            }
            refreshScreenSnapshot()
        }
        .navigationDestination(isPresented: $showingHeartRateTimeline) {
            FullDayChartView()
        }
        .navigationDestination(isPresented: $showingStressDetail) {
            stressDetail
        }
        .navigationDestination(isPresented: $showingHeadsUp) {
            HeadsUpDetailView()
                .environment(\.screenScaffoldNavigationRole, .detail)
        }
        .navigationDestination(isPresented: $showingTodayWorkouts) {
            TodayWorkoutsView(day: selectedLogicalDay)
                .environment(\.screenScaffoldNavigationRole, .detail)
        }
        .navigationDestination(isPresented: $showingDashboardCatalog) {
            DashboardCatalogDestination(items: { dashboardCatalogItems },
                                        selectionRaw: $dashboardCardsRaw,
                                        hydrationEnabled: hydrationEnabled)
                .environment(\.screenScaffoldNavigationRole, .detail)
        }
        .navigationDestination(isPresented: $showingDashboardDestination) {
            if let selectedDashboardDestination {
                DashboardCardDestination(card: selectedDashboardDestination)
                    .environment(\.screenScaffoldNavigationRole, .detail)
            }
        }
        .navigationDestination(isPresented: $showingDashboardDataSources) {
            DataSourcesView().environment(\.screenScaffoldNavigationRole, .detail)
        }
        #if os(macOS)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                updateBell.help("Updates")
            }
        }
        #endif
        // The scoring guide, opened at a specific score from its ⓘ.
        .sheet(item: $guideSection) { section in
            ScoringGuideView(initialSection: section, onClose: { guideSection = nil })
        }
        .metricInfoSheet($metricInfo)
        // Pillar details are full-screen destinations, not draggable sheets. A sheet made the
        // Recovery/Strain page rubber-band around under vertical gestures and, because it entered
        // the shared scaffold as a root, omitted the only route back to Today. Mark the presented
        // hierarchy as a detail so ScreenScaffold owns one consistent back button.
        #if os(iOS)
        .fullScreenCover(item: $paperPillarDetail) { kind in
            Group {
                switch kind {
                case .rest:
                    // Its own stack, like the Recovery and Strain pages carry: a cover with no stack has no edge swipe
                    // back (`EdgeSwipeBack` needs the stack's recogniser), and the chevron is then its only way out.
                    NavigationStack { SleepView() }
                case .stress:
                    // Nothing sets .stress any more (paperStressCard pushes stressDetail directly);
                    // this case only keeps a future setter from resurrecting the retired
                    // PaperPillarDetailView stress surface instead of the canonical StressView.
                    NavigationStack { stressDetail }
                case .charge, .effort:
                    PaperPillarDetailView(kind: kind, anchorDayKey: selectedDayKey)
                }
            }
            .environment(\.screenScaffoldNavigationRole, .detail)
        }
        #else
        .sheet(item: $paperPillarDetail) { kind in
            Group {
                switch kind {
                case .rest:
                    SleepView()
                case .stress:
                    stressDetail
                case .charge, .effort:
                    PaperPillarDetailView(kind: kind, anchorDayKey: selectedDayKey)
                }
            }
        }
        #endif
        // The scoring guide opened at the top (the first-run card's primary action).
        .sheet(isPresented: $showGuideTop) {
            ScoringGuideView(onClose: { showGuideTop = false })
        }
        .sheet(isPresented: $showingDashboardEditor) {
            DashboardCardsEditorSheet(selectionRaw: $dashboardCardsRaw, hydrationEnabled: hydrationEnabled)
                .environment(\.appHeaderChromeVisibility, .hidden)
        }
        // The Updates inbox (the header bell). Both platforms.
        .sheet(isPresented: $showUpdatesInbox) {
            UpdatesInboxView(onClose: { showUpdatesInbox = false })
        }
        // H6, the steps-calibration sheet, opened from an estimated Steps tile (the same sheet Settings
        // hosts). Presented from Today so a WHOOP 4.0 user can calibrate from where the "est." caption shows.
        .sheet(isPresented: $showStepsCalibration) {
            StepsCalibrationSheet(repo: repo, onClose: { showStepsCalibration = false })
        }
        #if os(iOS)
        .sheet(isPresented: $showDayPicker) {
            DayCalendarSheet(selected: selectedLogicalDay,
                             today: Repository.logicalDay(Date()),
                             daysWithData: Set(repo.days.map(\.day))) { dayPickerBinding.wrappedValue = $0 }
        }
        #endif
        // A1 (#514/#706): the Charge breakdown, opened by tapping the Today hero Charge ring. The body
        // builds lazily here (#819 lag) from the drivers DERIVED off the displayed row (never a second read).
        .sheet(isPresented: $showChargeBreakdown) { chargeBreakdownSheet }
        // A workout request (Quick Actions, the Live Activity, a deep link) closes whatever Today is presenting, so the
        // workout journey's cover can open at the root.
        #if os(iOS)
        .collapsesForWorkoutJourney {
            showDayPicker = false
            guideSection = nil
            showGuideTop = false
            showingDashboardEditor = false
            showUpdatesInbox = false
            showStepsCalibration = false
            showChargeBreakdown = false
            paperPillarDetail = nil
            showingTodayWorkouts = false
        }
        #endif
        // Honour a "Restore to Today" tap from the inbox: flip the matching dismissed flag back so the
        // card reappears (the inbox also clears the @AppStorage key directly, but this covers an
        // already-mounted Today). Cleared once handled.
        .onChangeCompat(of: updateStore.restoreRequest) { payload in
            guard let payload else { return }
            withAnimation(StrandMotion.interactive) { restoreTodayCard(payload) }
            updateStore.restoreRequest = nil
        }
    }

    /// Flip a Today info-card's dismissed flag back to false so it reappears (driven by the inbox's
    /// "Restore to Today"). Keyed on the card id stored in the update's `restorePayload`.
    private func restoreTodayCard(_ cardID: String) {
        switch cardID {
        case "scoresBuilding":      scoresBuildingDismissed = false
        case "newHere":             newHereDismissed = false
        case "calibratingBaseline": calibratingDismissed = false
        default:                    break
        }
    }

    /// Dismiss a Today info-card INTO the inbox: set its @AppStorage flag (so it stays gone) and post a
    /// `.dismissedCard` update carrying the card id so it can be restored.
    private func dismissTodayCard(id: String, title: String, message: String) {
        StrandHaptic.selection.play()
        switch id {
        case "scoresBuilding":      scoresBuildingDismissed = true
        case "newHere":             newHereDismissed = true
        case "calibratingBaseline": calibratingDismissed = true
        default:                    break
        }
        updateStore.post(UpdateItem(
            kind: .dismissedCard,
            title: title,
            message: message,
            restorePayload: id
        ))
    }

    /// A small top-trailing × for a Today info-card that has no built-in dismiss control (the shared
    /// `DataPendingNote`). Matches the "New here?" card's × styling.
    private func todayCardDismissButton(_ action: @escaping () -> Void) -> some View {
        Button { withAnimation(StrandMotion.interactive) { action() } } label: {
            Image(systemName: "xmark")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(StrandPalette.textTertiary)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Dismiss to Updates")
    }

    // MARK: First-run scoring-guide card (one-time, dismissible)

    /// "New here?", a single, dismissible card that points first-time users at the guide. Tapping the
    /// card opens the guide; the ✕ closes it. Either action sets `scoringGuideCardSeen`, so it shows
    /// once and never again. It stays in-flow and never blocks the dashboard.
    private var scoringGuideFirstRunCard: some View {
        NoopCard {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: "sparkles")
                    .font(.system(size: 18))
                    .foregroundStyle(StrandPalette.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("New here?")
                        .font(StrandFont.headline)
                        .foregroundStyle(StrandPalette.textPrimary)
                    Text("See how Recovery, Strain and Sleep are calculated.")
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        scoringGuideCardSeen = true
                        showGuideTop = true
                    } label: {
                        Label("How your scores work", systemImage: "arrow.right")
                            .font(StrandFont.subhead)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StrandPalette.accent)
                    .padding(.top, 2)
                }
                Spacer(minLength: 0)
                Button {
                    // Dismiss INTO the Updates inbox (restorable), rather than permanently hiding.
                    withAnimation(StrandMotion.interactive) {
                        dismissTodayCard(
                            id: "newHere",
                            title: String(localized: "New here?"),
                            message: String(localized: "How Recovery, Strain and Sleep are calculated.")
                        )
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(StrandPalette.textTertiary)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            // The whole card is tappable as the primary action; the ✕ stops the tap from also firing.
            .contentShape(Rectangle())
            .onTapGesture {
                #if os(iOS)
                StrandHaptic.selection.play()
                #endif
                scoringGuideCardSeen = true
                showGuideTop = true
            }
        }
        // Press-down feedback for the tappable card surface.
        .strandPressable()
    }

    // MARK: Readiness, on-device training-readiness synthesis (HRV / resting-HR / load).

    /// S4: Readiness now lives behind the Charge-ring tap (in `chargeBreakdownSheet`), not as a standalone
    /// home-screen card. This wrapper is retained for the sheet's use: a titled header + the card body. A
    /// one-word readiness read (Push / Maintain / Sleep, #205) stays on the hero so the home screen keeps a
    /// glanceable verdict. Hidden when there isn't enough history (the `.insufficient` level).
    @ViewBuilder
    private func readinessCard(_ r: ReadinessEngine.Readiness) -> some View {
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            // When Readiness is anchored on the carried last-scored day (#543), the overline stamps its
            // date so the prior read isn't passed off as today's; otherwise the usual prompt.
            SectionHeader("Readiness",
                          overline: lastScoredRecoveryDay.map { "\(carriedCaption($0))" } ?? "Should you push today?",
                          infoAction: { readinessInfo = .readiness },
                          infoAccessibilityLabel: MetricInfo.readiness.accessibilityLabel)
            NoopCard {
                    VStack(alignment: .leading, spacing: 12) {
                        // The ratio badge sits beside the headline while it fits and drops under it at large text
                        // sizes, so neither is ever squeezed.
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                readinessHeadline(r)
                                Spacer()
                                if let acwr = r.acwr { workloadRatioBadge(acwr) }
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                readinessHeadline(r)
                                if let acwr = r.acwr { workloadRatioBadge(acwr) }
                            }
                        }
                        Text(r.summary).font(StrandFont.subhead)
                            .foregroundStyle(StrandPalette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if !r.signals.isEmpty {
                            Divider().overlay(StrandPalette.hairline)
                            ForEach(r.signals, id: \.key) { s in
                                HStack(alignment: .top, spacing: 8) {
                                    // Glyph + colour (not colour alone) so the flag reads
                                    // for colour-blind users; hidden from VoiceOver since the
                                    // flag word is folded into the row's combined label below.
                                    Image(systemName: flagSymbol(s.flag))
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(flagColor(s.flag))
                                        .padding(.top, 4)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(s.label).font(StrandFont.caption)
                                            .foregroundStyle(StrandPalette.textSecondary)
                                        if let evidence = s.evidence {
                                            Text(evidence).font(StrandFont.captionNumber)
                                                .foregroundStyle(StrandPalette.textTertiary)
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                        }
                                    }
                                        .frame(width: 104, alignment: .leading)
                                    Text(s.detail).font(StrandFont.caption)
                                        .foregroundStyle(StrandPalette.textTertiary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Spacer(minLength: 0)
                                }
                                .accessibilityElement(children: .ignore)
                                .accessibilityLabel("\(s.label), \(flagWord(s.flag)): \(s.detail)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }

    // Word + glyph equivalents so the colour-coded severity isn't carried by hue
    // alone, read by VoiceOver and visible to colour-blind users.
    private func levelWord(_ l: ReadinessEngine.Level) -> String {
        switch l {
        case .primed:       return String(localized: "Primed")
        case .balanced:     return String(localized: "Balanced")
        case .strained:     return String(localized: "Strained")
        case .rundown:      return String(localized: "Run down")
        case .insufficient: return String(localized: "Not enough data")
        }
    }

    private func flagWord(_ f: ReadinessEngine.Flag) -> String {
        switch f {
        case .good:    return String(localized: "Good")
        case .neutral: return String(localized: "Neutral")
        case .watch:   return String(localized: "Watch")
        case .bad:     return String(localized: "Alert")
        }
    }

    /// Colour-independent glyph so severity isn't conveyed by hue alone.
    private func flagSymbol(_ f: ReadinessEngine.Flag) -> String {
        switch f {
        case .good:    return "checkmark.circle.fill"
        case .neutral: return "minus.circle.fill"
        case .watch:   return "exclamationmark.circle.fill"
        case .bad:     return "exclamationmark.triangle.fill"
        }
    }

    private func readinessColor(_ l: ReadinessEngine.Level) -> Color {
        switch l {
        case .primed:       return StrandPalette.accent
        case .balanced:     return StrandPalette.statusPositive
        case .strained:     return StrandPalette.statusWarning
        case .rundown:      return StrandPalette.metricRose
        case .insufficient: return StrandPalette.textTertiary
        }
    }

    private func flagColor(_ f: ReadinessEngine.Flag) -> Color {
        switch f {
        case .good:    return StrandPalette.accent
        case .neutral: return StrandPalette.textTertiary
        case .watch:   return StrandPalette.statusWarning
        case .bad:     return StrandPalette.metricRose
        }
    }

    // MARK: (a) HERO, three ring scores (Charge / Strain / Sleep) over a scenic backdrop,
    // then the green-tinted Synthesis coaching card. Bevel layout.

    @ViewBuilder
    private var heroSection: some View {
        let d = displayDay
        let score = d?.recovery
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            // Recording status now lives as a colour-coded light in the header icon row, not a full-width
            // banner sandwiched above the rings. The three clean rings lead the screen directly.
            scoreHeroRow(d: d, score: score)

            // Component 2, when Charge has no real today value, an explained state with its detail +
            // next step replaces a bare blank, sitting directly under the rings. The CALIBRATING case is
            // already richly explained by the data-confidence pill + calibration Synthesis card + the ring
            // overlay below, so the note shows for the two states the existing UI doesn't spell out a next
            // step for, "Last night · <date>" (carry-over) and "Needs the strap", keeping the hero from
            // saying "calibrating" twice in two phrasings. `.scored` renders nothing (the ring has the
            // value). TODAY-only: the "No data for today" copy would be wrong on a navigated past day, and
            // a past day with no score is missing data the user can't act on now, so it keeps a bare ring.
            if usesCurrentDayResolution && !chargeScoreState.isCalibrating {
                explainedScoreNote(chargeScoreState)
            }

            // A4 , while the Charge baseline is still building, a clear "N nights to go" countdown +
            // "more overnight wear to unlock your Recovery baseline" sits under the rings, in place of an
            // empty/zero Charge. Uses the EXISTING calibrating-nights value (no recompute) and only on
            // TODAY (a past day with no Charge is missing data, not mid-calibration).
            // #827: this repeats nightly through the calibration window, so it's dismissible into the inbox
            // (restorable) instead of nagging a returning user every day. Hidden once dismissed.
            if usesCurrentDayResolution, !calibratingDismissed, let banked = recoveryCalibration {
                chargeCalibrationCountdown(banked: banked)
                    // A small × tucks the calibration note into the Updates inbox (restorable from there).
                    .overlay(alignment: .topTrailing) {
                        todayCardDismissButton {
                            dismissTodayCard(
                                id: "calibratingBaseline",
                                title: String(localized: "Building your baseline"),
                                message: String(localized: "Recovery, Strain and Sleep become personal after a few nights of wear.")
                            )
                        }
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.97)))
            }
        }
    }

    /// A4 , the Charge calibrating countdown callout. `banked` is the existing `recoveryCalibration`
    /// (nights gathered so far); the nights-to-go and progress copy come from the pure
    /// `ChargeBreakdownFormat` helpers so they read identically here and in tests. Near-black Charge card,
    /// slate confidence tier, no fabricated number.
    @ViewBuilder
    private func chargeCalibrationCountdown(banked: Int) -> some View {
        let remaining = max(1, Baselines.minNightsSeed - banked)
        let countdown = ChargeBreakdownFormat.calibrationCountdown(nightsRemaining: remaining)
        let unlock = ChargeBreakdownFormat.calibrationUnlockCopy(scoreName: String(localized: "Recovery"))
        let progress = ChargeBreakdownFormat.calibrationProgress(banked: banked, seed: Baselines.minNightsSeed)
        NoopCard(padding: 14, tint: StrandPalette.recoveryData) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "gauge.with.dots.needle.bottom.50percent")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(StrandPalette.recoveryData)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(countdown)
                            .font(StrandFont.headline)
                            .foregroundStyle(StrandPalette.textPrimary)
                        Spacer(minLength: 0)
                        ScoreStatePill(
                            ChargeBreakdownFormat.tierState(.calibrating),
                            text: "\(ChargeBreakdownFormat.tierTag(.calibrating))"
                        )
                        .accessibilityLabel(ChargeBreakdownFormat.confidenceAccessibilityLabel(.calibrating))
                    }
                    Text(unlock)
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(progress)
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recovery baseline calibrating. \(countdown), \(unlock). \(progress).")
    }

    // MARK: A1/S4 Charge breakdown sheet (the Charge-ring tap target)

    /// The sheet opened by tapping the Today hero Charge ring (A1). Its body builds LAZILY here (#819 lag),
    /// reading the drivers/confidence DERIVED from the same `displayDay` the ring shows (never a second
    /// store read). A scored night shows the existing `ChargeBreakdownSection` (the A3 confidence dot + tier
    /// ride in its header) plus the folded Readiness card (S4); a calibrating night (empty drivers) shows
    /// the EXISTING `chargeCalibrationCountdown` instead, so it never opens to a blank breakdown.
    @ViewBuilder
    private var chargeBreakdownSheet: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: NoopMetrics.sectionGap) {
                    let drivers = chargeDrivers
                    if chargeBreakdownLoadedKey != chargeBreakdownKey {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                    } else if drivers.isEmpty, chargeBreakdownRow?.recovery != nil {
                        // A scored day the engine stored no breakdown for (a WHOOP import's own Charge, or one
                        // scored before breakdowns were stored): say so plainly rather than recompute one.
                        chargeBreakdownUnavailableNote
                    } else if drivers.isEmpty {
                        // A calibrating / cold-start night has no contributions to attribute: tap through to
                        // the honest countdown rather than an empty breakdown.
                        if let banked = recoveryCalibration {
                            chargeCalibrationCountdown(banked: banked)
                        } else {
                            chargeBreakdownEmptyNote
                        }
                    } else {
                        NoopCard(padding: 18, tint: StrandPalette.recoveryData) {
                            ChargeBreakdownSection(drivers: drivers,
                                                   confidence: chargeBreakdownConfidence,
                                                   skinTempRel: chargeSkinTempRel)
                        }
                    }
                    // S4: the SEPARATE Readiness block now lives here, behind the Charge-ring tap, instead of
                    // a full-width card on the home screen (a one-word read stays on the hero, #205).
                    readinessSheetBody

                    // UX differentiation: everything above is what shaped YOUR Charge today; this opens the
                    // general METHOD behind the score, so the two are clearly separated, not conflated. It
                    // pushes within this sheet's own NavigationStack, so there is no second modal to manage.
                    NavigationLink {
                        // Pushed, so its back chip and "Got it" pop back to this breakdown (the guide's own header
                        // replaces the system bar), not out of the whole sheet. It has no X: nothing here to close.
                        ScoringGuideView(initialSection: .recovery)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "function")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(StrandPalette.recoveryData)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("How Recovery is calculated")
                                    .font(StrandFont.subhead).foregroundStyle(StrandPalette.textPrimary)
                                Text("The method behind the score, not today's values.")
                                    .font(StrandFont.caption).foregroundStyle(StrandPalette.textTertiary)
                            }
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(StrandPalette.textTertiary)
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: 14).fill(StrandPalette.surfaceInset))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("How Recovery is calculated. The method behind the score.")
                }
                .padding(NoopMetrics.screenPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(StrandPalette.surfaceBase.ignoresSafeArea())
            .task(id: chargeBreakdownKey) {
                let key = chargeBreakdownKey
                let loaded: IntelligenceEngine.StoredChargeBreakdown?
                if let row = chargeBreakdownRow, let score = row.recovery {
                    loaded = await repo.chargeBreakdown(day: row.day, matching: score)
                } else {
                    loaded = nil
                }
                guard !Task.isCancelled, key == chargeBreakdownKey else { return }
                chargeBreakdown = loaded
                chargeBreakdownLoadedKey = key
            }
            .navigationTitle("What shaped your Recovery")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { showChargeBreakdown = false }
                        .foregroundStyle(StrandPalette.accent)
                }
                #else
                ToolbarItem {
                    Button("Done") { showChargeBreakdown = false }
                        .foregroundStyle(StrandPalette.accent)
                }
                #endif
            }
        }
    }

    /// A scored Charge with no stored breakdown (review round 4, 3): the plain statement, without the strap
    /// caption, since the day has a Charge.
    private var chargeBreakdownUnavailableNote: some View {
        NoopCard(padding: 18, tint: StrandPalette.recoveryData) {
            Text("No Recovery breakdown yet")
                .font(StrandFont.headline)
                .foregroundStyle(StrandPalette.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The honest fallback when the Charge ring is tapped but there is no value AND no running calibration
    /// (a navigated past day with no score, or a fresh strap with nothing banked), never a blank sheet.
    private var chargeBreakdownEmptyNote: some View {
        NoopCard(padding: 18, tint: StrandPalette.recoveryData) {
            VStack(alignment: .leading, spacing: NoopMetrics.space2) {
                Text("No Recovery breakdown yet")
                    .font(StrandFont.headline)
                    .foregroundStyle(StrandPalette.textPrimary)
                Text(Self.needsStrapCaption)
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The status dot and one-word read at the top of the Readiness card.
    private func readinessHeadline(_ r: ReadinessEngine.Readiness) -> some View {
        HStack(spacing: 10) {
            MicroStatusDot(color: readinessColor(r.level))
            Text(r.headline).font(StrandFont.headline)
                .foregroundStyle(StrandPalette.textPrimary)
                .accessibilityLabel("Readiness: \(levelWord(r.level)). \(r.headline)")
        }
    }

    /// The Readiness engine's 7-day against 28-day workload ratio. It is its own figure, separate from the Training
    /// load page (which weights recent days with its own averages), so it carries its own name and says so.
    private func workloadRatioBadge(_ ratio: Double) -> some View {
        let tooltip: LocalizedStringKey = "Compares your 7-day and 28-day average workload. Around 0.8 to 1.3 is the usual range. This is separate from the Training load page, which weights recent days differently."
        return Text("Workload ratio \(String(format: "%.2f", ratio))")
            .font(StrandFont.captionNumber)
            .foregroundStyle(StrandPalette.textTertiary)
            .fixedSize(horizontal: false, vertical: true)
            .help(tooltip)
            .accessibilityHint(Text(tooltip))
    }

    /// S4: the Readiness card folded into the breakdown sheet. Same content as the old standalone
    /// `readinessSection`, just hosted here behind the Charge-ring tap. Hidden when there isn't enough
    /// history (the `.insufficient` level), matching the old card's own hide.
    @ViewBuilder
    private var readinessSheetBody: some View {
        let r = readiness
        if r.level != .insufficient {
            // The ⓘ sheet is attached here, inside the Recovery sheet that hosts this card.
            readinessCard(r)
                .metricInfoSheet($readinessInfo)
        }
    }

    /// Design Reset: the greeting + gold Synthesis read-out + vitals, lifted OUT of the hero so Today
    /// reads rings -> Heart rate -> Your cards (the flat mockup order). Same content + behaviour, it just
    /// sits below the HR card and the pinned cards now instead of crowding directly under the rings.
    @ViewBuilder
    private var synthesisSection: some View {
        let d = displayDay
        let score = d?.recovery
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(greetingWord)
                    .font(StrandFont.subhead)
                    .foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                // S4 (#205): the one-word readiness read kept on the hero now the full Readiness card folded
                // into the Charge-ring tap. Push / Maintain / Sleep, derived from the existing Readiness
                // level; hidden when there isn't enough history (nil word). Sits beside the confidence pill.
                if let word = Self.readinessWord(readiness.level) {
                    readinessHeroPill(word)
                }
                recoveryStatePill(score: score)
                    .layoutPriority(1)
            }
            .accessibilityElement(children: .combine)

            // S4: the Synthesis card collapses to a single one-liner that EXPANDS on tap. Default collapsed
            // so the home screen stays tight; the live content (#506) is unchanged, only the chrome folds.
            // The headline (synthesisCardStatus / the calibration status / the DEBUG frame) stays visible in
            // both states, so a glance still reads today's verdict; the detail body reveals on tap.
            synthesisCollapsible(d: d, score: score)

            if let note = effortZeroNote {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.effortColor)
                    Text(note)
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 2)
                .accessibilityElement(children: .combine)
            }

            // HRV / Resting HR / Respiratory, the vitals that drive recovery.
            recoveryVitalsCard(d)
        }
    }

    /// S4: the Synthesis card, collapsed to a one-liner that expands on tap. Collapsed: the category +
    /// status headline + a chevron. Expanded: the FULL `InsightCard` (status + detail), the existing locked
    /// component, unchanged. The headline is the SAME `synthesisCardStatus` / calibration / DEBUG-frame copy
    /// in both states (#506 content untouched), so only the chrome folds, never the read.
    /// Plain (non-ViewBuilder) resolver for the Synthesis headline + detail. Kept OUT of the @ViewBuilder
    /// body below because an if/else of assignments inside a ViewBuilder is read as a Void "view" and fails
    /// to compile. The copy is identical in the collapsed and expanded states (#506 content untouched).
    private func synthesisCopy(d: DailyMetric?, score: Double?) -> (status: LocalizedStringKey, detail: LocalizedStringKey) {
        #if DEBUG
        if let f = DemoDayHarness.active {
            return ("\(f.synthHeadline)", "\(f.synthBody)")
        }
        #endif
        return (calibrationStatus ?? "\(synthesisCardStatus(d, score: score))",
                calibrationDetail ?? "\(synthesisCardDetail(d, score: score))")
    }

    @ViewBuilder
    private func synthesisCollapsible(d: DailyMetric?, score: Double?) -> some View {
        // Resolve the headline + detail once so the collapsed line and the expanded card never disagree.
        let copy = synthesisCopy(d: d, score: score)
        let status = copy.status
        let detail = copy.detail

        if synthesisExpanded {
            // Expanded: the full locked InsightCard, then a tap target to collapse it again.
            Button {
                withAnimation(StrandMotion.interactive) { synthesisExpanded = false }
            } label: {
                InsightCard(
                    category: "Synthesis",
                    status: status,
                    detail: detail,
                    statusColor: StrandPalette.textPrimary,
                    tint: synthesisCardColor(score: score)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Synthesis. ") + Text(status))
            .accessibilityHint("Collapse")
        } else {
            // Collapsed: a one-liner with the category overline, the status headline and a down-chevron.
            Button {
                withAnimation(StrandMotion.interactive) { synthesisExpanded = true }
            } label: {
                NoopCard(tint: synthesisCardColor(score: score)) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Synthesis").strandOverline()
                            Text(status)
                                .font(StrandFont.headline)
                                .foregroundStyle(StrandPalette.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Synthesis. ") + Text(status))
            .accessibilityHint("Expand for the full read")
        }
    }

    /// S4 (#205): the one-word readiness pill on the hero (Push / Maintain / Sleep). A small tinted capsule
    /// matching the score-pill chrome, coloured by the readiness level. Tapping it opens the Charge
    /// breakdown sheet, where the FULL Readiness card now lives, so the glanceable word still leads to the
    /// detail it summarises.
    private func readinessHeroPill(_ word: String) -> some View {
        Button {
            showChargeBreakdown = true
        } label: {
            MicroBadge("\(word)", tint: readinessColor(readiness.level))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Readiness: \(word)")
        .accessibilityHint("See your full readiness")
    }

    // MARK: - Your cards (#582 / Design Reset)

    /// The user-customisable "Your cards" dashboard (WHOOP "My Dashboard"). Surfaces a persisted, reorderable
    /// selection of metric cards on the home screen as flat WHOOP metric rows, each opens its detail screen,
    /// the original three (Stress / Fitness age / Vitality) keep their destinations. A blue "CUSTOMISE" link on
    /// the header opens a local toggle/reorder sheet. TODAY only. A card with no value yet renders ", " rather
    /// than vanishing, so the section is stable; it's hidden only when the user has no cards selected at all.
    @ViewBuilder
    private var yourCardsSection: some View {
        if usesCurrentDayResolution && !enabledDashboardCards.isEmpty {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                // Section header: the "Your cards" label + a right-aligned BLUE "CUSTOMISE" action link (the
                // WHOOP "My Dashboard" ✎ affordance). Opens a local sheet, no new nav destination.
                HStack(alignment: .firstTextBaseline) {
                    Text("Your cards").strandOverline()
                    Spacer(minLength: 8)
                    Button {
                        showingDashboardEditor = true
                    } label: {
                        Label("CUSTOMISE", systemImage: "slider.horizontal.3")
                            .font(StrandFont.overline)
                            .tracking(StrandFont.overlineTracking)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(StrandPalette.accent)
                    .accessibilityLabel("Customise your cards")
                    .help("Choose which cards show and reorder them")
                }
                ForEach(enabledDashboardCards) { card in
                    dashboardCardRow(card)
                }
            }
            .sheet(isPresented: $showingDashboardEditor) {
                DashboardCardsEditorSheet(selectionRaw: $dashboardCardsRaw)
            }
        }
    }

    /// One "Your cards" dashboard row: resolves the card's CURRENT value from the values Today already loads
    /// (a card with no value yet shows ", "), then renders it as a WHOOP metric row that navigates to the
    /// card's detail screen. Branching keeps the destination type concrete (no AnyView) so navigation is
    /// exact and the original three cards reach the SAME screens as before.
    @ViewBuilder
    private func dashboardCardRow(_ card: DashboardCard) -> some View {
        let tint = dashboardTint(card)
        switch card {
        case .stress:
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { stressDetail }
        case .fitnessAge:
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { FitnessAgeDetailView() }
        case .vitality:
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { HealthView() }
        case .hrv, .restingHr, .respiratory, .bloodOxygen, .skinTemp:
            // The overnight vitals share the Health detail screen (the vital-signs surface).
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { HealthView() }
        case .sleep:
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { SleepView() }
        case .steps:
            // Steps and Calories have no section on the Health Monitor, so they open their own trend page.
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { HealthMetricTrendView(metric: .steps) }
        case .calories:
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { HealthMetricTrendView(metric: .calories) }
        case .hydration:
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { HydrationView() }
        case .coupled:
            // The Coupled view row (#43) carries NO metric value, it is a tap-through to the full
            // coupled day screen. An empty value renders just the icon + title + subtitle + chevron.
            pinnedCardRow(icon: card.icon, tint: tint, title: card.title, subtitle: card.subtitle,
                          value: dashboardValue(card)) { CoupledView() }
        }
    }

    /// A dashboard card's WHOOP-token tint (icon + accent). Score cards take their domain colour; vitals
    /// take their biometric hue; everything else takes the blue accent. No gold (WHOOP), tokens only.
    /// Cards that have a `DomainTint` (stress, HRV, resting HR, sleep) read it from there, so a metric keeps
    /// one colour across Today, the Coach cards and the catalog.
    private func dashboardTint(_ card: DashboardCard) -> Color {
        switch card {
        case .stress:      return DomainTint.stress.accent
        case .fitnessAge:  return StrandPalette.recoveryData
        case .vitality:    return StrandPalette.restColor
        case .hrv:         return DomainTint.hrv.accent
        case .restingHr:   return DomainTint.heart.accent
        case .respiratory: return StrandPalette.accent
        case .bloodOxygen: return StrandPalette.metricCyan
        case .skinTemp:    return StrandPalette.metricAmber
        case .sleep:       return DomainTint.sleep.accent
        case .steps:       return StrandPalette.metricCyan
        case .calories:    return StrandPalette.metricAmber
        case .hydration:   return StrandPalette.metricCyan
        case .coupled:     return StrandPalette.recoveryData
        }
    }

    private func resolvedSkinTemperaturePresentation(
        for day: DailyMetric?
    ) -> DatedHealthMetricPresentation? {
        DatedHealthMetricResolver.skinTemperaturePresentation(
            rows: repo.vitalMetricRows,
            targetDay: day?.day ?? selectedDayKey
        )
    }

    nonisolated static func skinTemperatureAgeLabel(ageDays: Int) -> String? {
        guard ageDays > 0 else { return nil }
        return String(localized: "\(ageDays)d ago")
    }

    /// Resolve a dashboard card's CURRENT display value from the values Today already loads, with its unit
    /// suffix appended. Returns ", " when the value isn't available yet, never a fabricated number. Reuses
    /// the same reads the Key-Metrics tiles use (displayDay vitals, restScore / sleep duration, the pinned
    /// Stress / Fitness age / Vitality, steps, calories).
    private func dashboardValue(
        _ card: DashboardCard,
        day: DailyMetric? = nil,
        skinTemperature: DatedHealthMetricValue? = nil,
        calories: HealthDailyPick.CaloriesCard? = nil
    ) -> String {
        let d = day ?? displayDay
        func withUnit(_ s: String) -> String {
            guard s != "—" else { return "—" }
            return card.unit.isEmpty ? s : "\(s) \(card.unit)"
        }
        switch card {
        case .hrv:
            #if DEBUG
            if let f = DemoDayHarness.active { return withUnit("\(f.hrvMs)") }
            #endif
            return withUnit(d?.avgHrv.map { "\(Int($0.rounded()))" } ?? "—")
        case .restingHr:
            #if DEBUG
            if let f = DemoDayHarness.active { return withUnit("\(f.rhrBpm)") }
            #endif
            return withUnit(d?.restingHr.map { "\($0)" } ?? "—")
        case .respiratory:
            return withUnit(d?.respRateBpm.map { String(format: "%.1f", $0) }
                            ?? sparks["resp_rate"]?.last.map { String(format: "%.1f", $0) } ?? "—")
        case .bloodOxygen:
            return d?.spo2Pct.map { String(format: "%.0f%%", $0) } ?? "—"
        case .skinTemp:
            // Stored as a deviation from baseline (°C); show it signed so +/- reads honestly.
            return skinTemperature.map { String(format: "%+.1f°", $0.value) } ?? "—"
        case .sleep:
            return sleepValue(d)
        case .steps:
            // #843/#813, same-day real count only (strap @57 or same-day phone import); never the latest
            // imported row or the sparkline tail (both went stale). Else fall through to the estimate.
            let dayKey = selectedDayKey
            let appleStepsForDay = Self.phoneSteps(on: dayKey, in: appleDays)
            return TodaySteps(daily: d?.steps, apple: appleStepsForDay, estimate: stepsEstByDay[dayKey])
                .value.map { intString(Double($0)) } ?? "—"
        case .calories:
            return withUnit(calories.map(caloriesString) ?? caloriesText)
        case .stress:
            #if DEBUG
            // DEBUG promo harness: pin the Stress card (0–3) to the active frame's value. No-op otherwise.
            if let f = DemoDayHarness.active { return "\(f.stress0to3)" }
            #endif
            // #706/#684: Stress is baseline-relative, until the strap has banked enough worn nights to seed
            // the 30-day RHR/HRV baseline StressView reads, there's no number to show. A bare ", " read like a
            // broken card; show the honest calibrating state instead, matching StressView's empty/calibrating
            // copy and the owner's reply on #706.
            return stressToday.map { "\(Int($0.rounded()))" } ?? Self.calibratingPlaceholder
        case .fitnessAge:
            return withUnit(fitnessAgeToday.map { "\(Int($0.rounded()))" } ?? "—")
        case .vitality:
            return vitalityToday.map { "\(Int($0.rounded()))" } ?? "—"
        case .hydration:
            // "<total> / <goal> L" in litres to 1 dp (the string bakes in the " L" itself). Always shows a
            // value (a fresh day reads "0.0 / 3.2 L"); the goal is always derivable from the profile.
            guard let goal = hydrationGoalML else { return "—" }
            return HydrationGoal.cardValueString(totalML: hydrationTotalML ?? 0, goalML: goal)
        case .coupled:
            // A tap-through row with no metric value of its own, the row shows just the chevron. Returning
            // an empty string (not "—") renders no number and leaves it un-dimmed (it isn't a missing value).
            return ""
        }
    }

    /// One WHOOP "My Dashboard" metric row: a thin-line tinted icon, an UPPERCASE tracked label over a grey
    /// baseline caption, the big white value, and a chevron, the whole row navigates to `destination`. Flat
    /// WHOOP styling (FrostedCardSurface, no glow), tokens only.
    @ViewBuilder
    private func pinnedCardRow<Dest: View>(icon: String, tint: Color, title: String, subtitle: String,
                                           value: String, @ViewBuilder destination: @escaping () -> Dest) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tint.opacity(0.14))
                    .frame(width: 34, height: 34)
                    .overlay(Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(tint))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title.uppercased())
                        .font(StrandFont.overline)
                        .tracking(StrandFont.overlineTracking)
                        .foregroundStyle(StrandPalette.textPrimary)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                // A real number reads white; a placeholder (, / Calibrating) reads dimmed so it doesn't
                // masquerade as a value.
                let isPlaceholder = (value == "—" || value == Self.calibratingPlaceholder)
                Text(value).font(StrandFont.rounded(18, weight: .semibold))
                    .foregroundStyle(isPlaceholder ? StrandPalette.textTertiary : StrandPalette.textPrimary)
                Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(StrandPalette.textTertiary)
            }
            .contentRowSurface(boundedPadding: 13, flatVerticalPadding: 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Component 2, explained score note (calibrating / carried / needs-strap)

    /// A small explained-state note for a score whose value isn't a real today number: the state title
    /// (Calibrating / Last night · <date> / Needs the strap), its detail line, and the implicit next step
    /// the detail copy carries. Renders NOTHING for `.scored` (the ring/tile shows the number itself), so
    /// a score never shows a bare blank without a state, a reason and a next step. (spec 2026-06-20)
    @ViewBuilder
    private func explainedScoreNote(_ state: MetricTileState) -> some View {
        if let title = state.title, let detail = state.detail {
            let symbol: String = {
                switch state {
                case .calibrating:      return "gauge.with.dots.needle.bottom.50percent"
                case .carriedLastNight: return "clock.arrow.circlepath"
                case .needsStrap:       return "exclamationmark.circle"
                case .scored:           return "info.circle"
                }
            }()
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: symbol)
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(StrandFont.footnote.weight(.semibold))
                        .foregroundStyle(StrandPalette.textSecondary)
                    Text(detail)
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            // Inset to the card's content margin so the "Last night · <date>" clock-icon footnote sits a
            // proper distance from the hero's left edge rather than hugging it (it previously used a bare
            // 2pt). Matches NoopMetrics.cardPadding, the standard card content inset.
            .padding(.horizontal, NoopMetrics.cardPadding)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(state.accessibilityText ?? "")
        }
    }

    // MARK: Screen-4, data-confidence pill, vitals metric card, HRV-baseline insight

    /// The SOLID / CALIBRATING data-confidence chip beside the hero title (README screen 4).
    /// SOLID (gold) once today carries a settled recovery score; CALIBRATING (slate) while the
    /// HRV baseline is still forming (it shows the running "N of 4" count); for a navigated past
    /// day with no score it falls back to CALIBRATING without a count. Drives off the SAME
    /// recovery / calibration bindings the rings use, presentation only.
    @ViewBuilder
    private func recoveryStatePill(score: Double?) -> some View {
        #if DEBUG
        // DEBUG promo harness: pin the readiness badge to the active frame's word. "Solid" reads green
        // (.solid); anything else (e.g. "Moderate") uses the slate state so it's visibly distinct without
        // inventing a new hue. No-op when no `--demo-hour` frame is active.
        if let f = DemoDayHarness.active {
            ScoreStatePill(f.readiness == "Solid" ? .solid : .calibrating, text: "\(f.readiness)")
        } else if score != nil {
            ScoreStatePill(.solid)
        } else if let n = recoveryCalibration {
            ScoreStatePill(.calibrating, text: "Calibrating, \(n) of \(Baselines.minNightsSeed)")
        } else {
            ScoreStatePill(.calibrating)
        }
        #else
        if score != nil {
            ScoreStatePill(.solid)
        } else if let n = recoveryCalibration {
            ScoreStatePill(.calibrating, text: "Calibrating, \(n) of \(Baselines.minNightsSeed)")
        } else {
            ScoreStatePill(.calibrating)
        }
        #endif
    }

    /// Screen-4 "metric card": HRV / Resting HR / Respiratory as a stack of labelled metric rows
    /// inside one frosted card, the three vitals that feed recovery. HRV reads teal (its biometric
    /// hue), Resting HR burnt-orange, Respiratory gold. Values come straight from the selected day's
    /// `DailyMetric` (respiratory falls back to the loaded sparkline tail, as the tile does).
    ///
    /// When today isn't scored yet (the post-rollover state, #543), the recovery side carries over the
    /// last scored day's vitals, labelled with ONE card-level "Last night · <date>" footnote so the
    /// whole recovery side reads consistently with the carried Charge ring, never blanking to ", " while
    /// live HR ticks. Each row still falls through to ", " for a metric the carried row genuinely lacks
    /// (e.g. a BLE-only night with no SpO₂), and today's own value always wins the instant it lands.
    @ViewBuilder
    private func recoveryVitalsCard(_ d: DailyMetric?) -> some View {
        // PER-FIELD, today-first carry (not a whole-row swap): each vital reads today's own value, else
        // falls back to the last night that recorded THAT vital (`lastVitalsDay`, recovery-INDEPENDENT — a
        // night with real HRV/RHR but a null recovery is a valid source, which the old `lastScoredRecoveryDay`
        // row-swap skipped). Today's own value always wins the instant it lands.
        let vd = lastVitalsDay
        let hrv = d?.avgHrv ?? vd?.avgHrv
        let rhr = d?.restingHr ?? vd?.restingHr
        let resp = d?.respRateBpm ?? vd?.respRateBpm
        // The provenance row a shown vital fell back to (nil when every shown vital is today's own): stamps
        // that row's own date, so the footnote can't claim "Last night" for a value that IS today's.
        let carriedFromHrv = d?.avgHrv == nil && vd?.avgHrv != nil
        let carriedFromRhr = d?.restingHr == nil && vd?.restingHr != nil
        let carriedFromResp = d?.respRateBpm == nil && vd?.respRateBpm != nil
        let provenance: DailyMetric? = (carriedFromHrv || carriedFromRhr || carriedFromResp) ? vd : nil
        NoopCard(tint: StrandPalette.recoveryData) {
            VStack(spacing: 0) {
                // DEBUG promo harness: pin HRV / Resting HR to the active frame's values. No-op otherwise.
                #if DEBUG
                let demoHrv = DemoDayHarness.active.map { "\($0.hrvMs)" }
                let demoRhr = DemoDayHarness.active.map { "\($0.rhrBpm)" }
                #else
                let demoHrv: String? = nil
                let demoRhr: String? = nil
                #endif
                metricRow(icon: "waveform.path.ecg", label: "HRV",
                          value: demoHrv ?? (hrv.map { "\(Int($0.rounded()))" } ?? "—"), unit: "ms",
                          tint: StrandPalette.metricCyan)
                Divider().overlay(StrandPalette.hairline)
                metricRow(icon: "heart.fill", label: "Resting HR",
                          value: demoRhr ?? (rhr.map { "\($0)" } ?? "—"), unit: "bpm",
                          tint: StrandPalette.metricRose)
                Divider().overlay(StrandPalette.hairline)
                metricRow(icon: "lungs.fill", label: "Respiratory",
                          // Today's own respiratory, else the carried night's; a non-carrying today keeps the
                          // sparkline-tail fallback so a sparse-but-recent value still reads.
                          value: resp.map { String(format: "%.1f", $0) }
                              ?? (vd == nil ? latestString("resp_rate", decimals: 1) : "—"),
                          unit: "rpm",
                          tint: StrandPalette.accent)
                // ONE provenance footnote when a shown vital is a carried prior-day read (not today's),
                // stamped with THAT row's date via the shared caption (which relabels a weeks-old carry to
                // "Latest sleep", #779), so a prior read is never silently passed off as today.
                if let prior = provenance {
                    HStack(spacing: 4) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(StrandPalette.textTertiary)
                            .accessibilityHidden(true)
                        Text(carriedCaption(prior))
                            .font(StrandFont.footnote)
                            .foregroundStyle(StrandPalette.textTertiary)
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 10)
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("These vitals are from \(carriedCaption(prior))")
                }
            }
        }
    }

    /// One README "metric row": a metric-hue line icon, a secondary label, and a right-aligned bold
    /// value with a small unit. Rows are divided by a hairline. Shared by the Today vitals card.
    @ViewBuilder
    private func metricRow(icon: String, label: LocalizedStringKey, value: String, unit: String, tint: Color) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 22)
                .accessibilityHidden(true)
            // LocalizedStringKey so the vitals labels read from the catalog; `.textCase` uppercases the
            // translated word in the current locale rather than baking an English "HRV"/"RESTING HR" in.
            Text(label)
                .font(StrandFont.footnote.weight(.semibold))
                .textCase(.uppercase)
                .tracking(0.6)
                .foregroundStyle(StrandPalette.textSecondary)
            Spacer(minLength: 8)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value)
                    .font(StrandFont.number(24))
                    .foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7)
                Text(unit)
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.textTertiary)
            }
        }
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(label) + Text(": \(value) \(unit)"))
    }

    // MARK: Synthesis card, today's read, or the carried last-scored read (#543)

    /// The Synthesis status word, carrying the LAST scored day's read when today isn't scored yet (the
    /// post-rollover state), so the card mirrors the carried Charge ring instead of reading "No Data".
    /// When today IS scored (or there's nothing to carry) it's today's own `hrvInsightStatus`.
    private func synthesisCardStatus(_ d: DailyMetric?, score: Double?) -> String {
        if let prior = lastScoredRecoveryDay {
            return hrvInsightStatus(prior, score: prior.recovery)
        }
        return hrvInsightStatus(d, score: score)
    }

    /// The Synthesis detail line. When carrying a prior scored day it summarises THAT day and appends a
    /// "Last night · <date>" provenance, so the prior read is never silently passed off as today's.
    private func synthesisCardDetail(_ d: DailyMetric?, score: Double?) -> String {
        if let prior = lastScoredRecoveryDay {
            return hrvInsightDetail(prior, score: prior.recovery) + " " + carriedCaption(prior) + "."
        }
        return hrvInsightDetail(d, score: score)
    }

    /// The Synthesis status colour, keyed on the carried prior recovery when carrying, else today's.
    private func synthesisCardColor(score: Double?) -> Color {
        if let rec = lastScoredRecoveryDay?.recovery {
            return RecoveryBands.color(for: rec)
        }
        return score.map { RecoveryBands.color(for: $0) } ?? StrandPalette.textTertiary
    }

    /// Screen-4 insight headline, when the HRV baseline is established, the gold "primed" read
    /// keyed on how far today's HRV sits above/below the learned baseline ("HRV 12% over baseline");
    /// otherwise the recovery-state word. Purely a re-presentation of the existing recovery + HRV
    /// bindings (no new computation beyond the baseline mean already available on `repo.days`).
    private func hrvInsightStatus(_ d: DailyMetric?, score: Double?) -> String {
        guard let pct = hrvBaselineDeltaPct(d) else { return synthesisWord(score) }
        return pct >= 0
            ? String(localized: "HRV \(abs(pct))% over baseline")
            : String(localized: "HRV \(abs(pct))% under baseline")
    }

    /// The supporting line for the screen-4 insight: the primed/steady read tied to the HRV delta,
    /// folding in the recovery-state synthesis so the card still reads as a coaching summary.
    private func hrvInsightDetail(_ d: DailyMetric?, score: Double?) -> String {
        guard let pct = hrvBaselineDeltaPct(d) else { return synthesisDetail(d) }
        let lead: String
        if pct >= 8 { lead = String(localized: "Your nervous system is well-recovered, so you're primed to push") }
        else if pct >= -8 { lead = String(localized: "You're in balance with your baseline, so moderate strain is well-judged") }
        else { lead = String(localized: "HRV is below your baseline, so ease into the day") }
        return lead + ". " + synthesisDetail(d)
    }

    /// Today's HRV as a percentage above/below the learned baseline (mean of prior nights' avgHrv),
    /// rounded to a whole percent. nil until there are enough banked HRV nights to form a stable
    /// baseline (mirrors the recovery seed gate), the insight then falls back to the state word.
    private func hrvBaselineDeltaPct(_ d: DailyMetric?) -> Int? {
        guard let today = d?.avgHrv, today > 0 else { return nil }
        // Baseline = mean of the prior nights' HRV, excluding the row being read so "vs baseline"
        // compares it against the rest of history. Excludes the row's OWN day (not always the selected
        // day) so a carried prior-day synthesis (#543) isn't compared against a baseline that includes
        // itself. Needs the same seed depth recovery uses to be honest.
        let excludeDay = d?.day ?? selectedDayKey
        let prior = repo.days
            .filter { $0.day != excludeDay }
            .compactMap(\.avgHrv)
            .filter { $0 > 0 }
        return Self.hrvBaselineDeltaPct(today: today, priorHrvs: prior)
    }

    /// Pure core of the HRV-vs-baseline delta: today's HRV against the mean of the prior nights' HRV,
    /// rounded to a whole percent. nil until there are enough banked HRV nights to form a stable
    /// baseline (mirrors the recovery seed gate), the insight then falls back to the state word.
    ///
    /// STOPGAP (#696): NOOP mixes HRV measurement methods on the shared `avgHrv` field,     /// strap/WHOOP-CSV HRV is RMSSD (~20-100 ms) while Apple-Health-imported HRV is SDNN
    /// (~100-200 ms). With no method awareness, an SDNN reading (e.g. an Oura ring's 176 ms)
    /// compared against an RMSSD baseline (~57 ms) yields a physiologically-impossible delta
    /// (+209%) and renders the alarming "210% over baseline" headline. Genuine night-to-night
    /// HRV variation essentially never exceeds ~±80-100%, so a magnitude beyond that is almost
    /// always a units/method artifact rather than a real swing. We suppress the misleading
    /// percentage comparison (return nil → callers fall back to the qualitative recovery-state
    /// word) when the delta is implausibly large. The raw HRV tile value stays honest; only the
    /// "X% over baseline" comparison is hidden. Proper fix = tag HRV provenance/method per row
    /// and isolate baselines (separate follow-up).
    static func hrvBaselineDeltaPct(today: Double, priorHrvs prior: [Double]) -> Int? {
        guard today > 0 else { return nil }
        guard prior.count >= Baselines.minNightsSeed else { return nil }
        let baseline = prior.reduce(0, +) / Double(prior.count)
        guard baseline > 0 else { return nil }
        let pct = ((today - baseline) / baseline * 100).rounded()
        // Stopgap method-mismatch guard (#696): a real night-to-night HRV move never doubles or halves
        // the value, so a reading outside [0.5x, 2x] of the baseline is almost always a units/method
        // artifact (SDNN reads ~2-3x RMSSD) rather than a genuine swing. Drop the comparison in that case
        // so the alarming "X% over/under baseline" headline never renders (the insight falls back to the
        // qualitative recovery word). Gated on the RATIO, not abs(pct): the percentage is bounded at -100%
        // on the low side but unbounded high, so a symmetric abs() threshold can't catch a near-zero
        // reading. Proper fix tags HRV provenance/method per row and isolates baselines (follow-up).
        guard today <= 2.0 * baseline, today >= 0.5 * baseline else { return nil }
        return Int(pct)
    }

    /// The three score rings over a scenic hero background, WHOOP-style, with the Charge (recovery)
    /// ring centred and enlarged as the hero and smaller Sleep / Strain rings flanking it. Each ring
    /// floats cleanly on the scenic field (no per-ring card); a tappable label + chevron sits beneath
    /// each and opens that score's section in the scoring guide. Rings are sized off the available
    /// width so the trio never crushes on a narrow phone nor bloats on iPad.
    /// #762: the hero ring diameter for a given row width. Clamped to [82, 98] so the trio never crushes on
    /// a narrow phone nor bloats on iPad; the linear middle term divides the usable width (less the two 22pt
    /// gaps and a small margin) across the three columns. Pure + static so the clamp can be unit-tested
    /// without a live view, and so the value feeding the SELF-SIZING row (no fixed 150pt clip) is the same
    /// one the test asserts. Mirror on Android if the hero ever moves to a measured-width sizing there.
    static func heroRingDiameter(rowWidth: CGFloat) -> CGFloat {
        min(98, max(82, (rowWidth - 56) / 3.4))
    }

    @ViewBuilder
    private func scoreHeroRow(d: DailyMetric?, score: Double?) -> some View {
        // #762: size the three rings off the row's MEASURED width (read via a background preference reader,
        // not a height-clamped GeometryReader), then let the HStack SELF-SIZE its height. The old layout
        // wrapped the row in `GeometryReader { … }.frame(height: 150)`; that hard 150pt height clipped the
        // column once a Charge/Sleep ring also rendered its provenance badge (ring + label + the two-line
        // SourceBadge/ScoreStatePill block exceeds 150), so the Sleep badge overlapped the content beneath
        // (the reported overlap/clipping). With a self-sizing HStack the row grows to fit its tallest column
        // and never clips. Until the first layout measures width, fall back to a sensible phone width so the
        // rings render at a reasonable size on the very first frame rather than collapsing.
        let measured = heroRingRowWidth > 1 ? heroRingRowWidth : 345
        // Design Reset: three EQUAL clean rings (no glow, faint track) in Charge / Strain / Sleep order with
        // generous spacing, mirroring the flat mockup. Sized off width so they stay equal on any phone.
        let ring = Self.heroRingDiameter(rowWidth: measured)
        HStack(alignment: .top, spacing: 22) {
            // Component 4: Charge/Sleep badge their real per-day merge winner; Strain has no badge.
            // A1 (#514/#706): the Charge ring is TAPPABLE (a small chevron cue overlays the ring's bottom
            // edge, INSIDE the ring frame so it adds no stacked height, keeping the #762 self-sizing row
            // untouched). It opens the Charge breakdown sheet (the existing ChargeBreakdownSection), built
            // lazily on tap. No new badge/dot/tier sits under the ring (that would re-load the #762 stack).
            heroRingColumn(section: .recovery, domain: .charge, provenanceKey: "recovery",
                           onRingTap: { showChargeBreakdown = true }) {
                chargeRing(score: score, d: d, diameter: ring)
            }
            heroRingColumn(section: .strain, domain: .effort) { effortRing(d: d, diameter: ring) }
            heroRingColumn(section: .sleep, domain: .rest, provenanceKey: "sleep_performance") { restRing(diameter: ring) }
        }
        .frame(maxWidth: .infinity, alignment: .center)
        // Zero-impact width reader: a clear background that publishes the row's width up via preference. It
        // adds no visual and no intrinsic size, so the HStack's own (self-sizing) height is what lays out.
        .background(
            GeometryReader { geo in
                Color.clear.preference(key: HeroRingRowWidthKey.self, value: geo.size.width)
            }
        )
        .onPreferenceChange(HeroRingRowWidthKey.self) { w in
            if w > 1 && abs(w - heroRingRowWidth) > 0.5 { heroRingRowWidth = w }
        }
    }

    /// The localized natural-case display word for a score domain (Charge / Strain / Sleep / Stress). The
    /// hero label uppercases this via `.textCase(.uppercase)`, so the catalog only needs the title-case key.
    /// `domain.rawValue` stays the stable styling/lookup id; this is purely the user-facing word. Mirror in
    /// Kotlin (the Android hero already reads its label from a localized resource, not the enum name).
    private static func domainLabel(_ domain: DomainTheme) -> LocalizedStringKey {
        switch domain {
        case .charge: return "Recovery"
        case .effort: return "Strain"
        case .rest:   return "Sleep"
        case .stress: return "Stress"
        }
    }

    /// The VoiceOver label for a hero ring's "how this score is calculated" button, with the domain word
    /// interpolated from a localized literal (so the spoken sentence is translated, not half-English).
    private static func domainGuideAccessibilityLabel(_ domain: DomainTheme) -> LocalizedStringKey {
        switch domain {
        case .charge: return "How Recovery is calculated"
        case .effort: return "How Strain is calculated"
        case .rest:   return "How Sleep is calculated"
        case .stress: return "How Stress is calculated"
        }
    }

    /// One hero ring column: the ring centred, with a tappable UPPERCASE domain label + chevron
    /// beneath it (the WHOOP affordance) that opens the matching scoring-guide section. The ring is
    /// intrinsically diameter×diameter, so the column just centres it and stretches to an equal share
    /// of the row width.
    @ViewBuilder
    private func heroRingColumn<RingBody: View>(
        section: ScoreSection, domain: DomainTheme, provenanceKey: String? = nil,
        onRingTap: (() -> Void)? = nil,
        @ViewBuilder ring: () -> RingBody
    ) -> some View {
        VStack(spacing: 8) {
            // A1: when the column is tappable (Charge), wrap the ring in a button (the body is just the ring
            // with a contentShape so the whole disc is hittable). The tappable ring carries NO in-ring cue:
            // the single affordance is the label chevron below it (see the comment near the Button below).
            // The non-tappable rings render unchanged.
            if let onRingTap {
                Button(action: onRingTap) {
                    ring().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.domainLabel(domain))
                .accessibilityHint("See what shaped your Recovery")
                .accessibilityAddTraits(.isButton)
            } else {
                ring()
            }
            // ONE chevron affordance under every ring, so the row reads uniformly (no second cue on the
            // Charge ring). Charge's chevron opens the "what shaped it" breakdown (its richest explanation);
            // Strain / Sleep open their scoring-guide section.
            Button { if let onRingTap { onRingTap() } else { guideSection = section } } label: {
                HStack(spacing: 3) {
                    // #937: an invisible LEADING twin of the trailing chevron. The word + chevron used to
                    // centre as ONE block, which pushed the word visibly off the ring's axis (worst on short
                    // labels like REST). Balancing the row with a same-sized clear chevron re-centres the
                    // WORD itself under the ring while the real chevron stays visible on the trailing side.
                    // opacity(0) keeps its layout slot (a conditional would remove it), and the HStack stays
                    // plain leading-to-trailing content with no alignment-guide math, so LTR and RTL mirror
                    // identically. Hidden from VoiceOver: it is a spacer, not content.
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .opacity(0)
                        .accessibilityHidden(true)
                    // The CHARGE/EFFORT/REST hero label is localized: the catalog key is the natural-case
                    // domain word (Charge/Strain/Sleep) and `.textCase(.uppercase)` does the uppercasing in
                    // the current locale, so a de/es/ru build shows the translated word, not the English id.
                    Text(Self.domainLabel(domain))
                        .textCase(.uppercase)
                        .font(StrandFont.overline)
                        .tracking(StrandFont.overlineTracking)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .opacity(0.6)
                }
                .foregroundStyle(StrandPalette.textSecondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(onRingTap == nil ? Self.domainGuideAccessibilityLabel(domain)
                                                  : "See what shaped your Recovery")
            if domain == .rest, let source = displayedSleepScorePoint?.source {
                switch source {
                case .whoopImport:
                    SourceBadge("WHOOP import", tint: StrandPalette.accent)
                        .accessibilityLabel("Sleep score source: WHOOP import")
                case .noopMeasured, .noopEdited:
                    SourceBadge("NOOP V2", tint: StrandPalette.statusPositive)
                        .accessibilityLabel("Sleep score source: NOOP V2")
                case .appleHealthImport, .otherImport:
                    EmptyView()
                }
            }
        }
    }

    /// Whether the score behind a provenance key has a real value for the selected day, gates the ring's
    /// provenance badge so it only appears alongside an actual number (Charge = recovery, Sleep = restScore).
    private func ringHasValue(_ metricKey: String) -> Bool {
        switch metricKey {
        case "recovery":          return displayDay?.recovery != nil
        case "sleep_performance": return displayedRestScore != nil
        default:                  return false
        }
    }

    /// Charge (recovery 0–100) hero ring, the premium animated GlowRing, with a calibrating / no-data
    /// track when nil.
    @ViewBuilder
    private func chargeRing(score: Double?, d: DailyMetric?, diameter: CGFloat) -> some View {
        if let s = score {
            ScoreRing(value: s, range: 0...100, accent: RecoveryBands.color(for: s),
                      size: diameter, format: { "\(Int($0.rounded()))" })
        } else if recoveryCalibration == nil, let carried = lastScoredCharge {
            // #802: a CARRIED last-night Charge draws as a real (dimmed) ring, matching the Sleep ring, rather
            // than a bare number on a faint track, which read as broken next to Sleep's filled ring. Same
            // diameter, so the #762 self-sizing hero row is untouched; the dim + the row-level "Last night"
            // caption already beneath the rings mark it as carried, not today's fresh score.
            ScoreRing(value: carried.value, range: 0...100,
                      accent: RecoveryBands.color(for: carried.value),
                      size: diameter, format: { "\(Int($0.rounded()))" })
                .opacity(0.8)
        } else {
            emptyHeroRing(diameter: diameter) { ringEmptyOverlay(d: d, diameter: diameter) }
        }
    }

    /// Strain (strain) hero ring, honouring the 0–100 / WHOOP-0–21 toggle (#313). Integer on the 0–100
    /// axis so it matches Charge/Sleep; one decimal on the WHOOP 0–21 axis where the tenth matters.
    @ViewBuilder
    private func effortRing(d: DailyMetric?, diameter: CGFloat) -> some View {
        if effortStrain(d) != nil, let gv = effortGaugeValue(d) {
            ScoreRing(value: gv, range: 0...effortGaugeMax, accent: StrandPalette.effortAccent,
                      size: diameter,
                      format: { String(format: "%.1f", $0) })
        } else {
            emptyHeroRing(diameter: diameter) { ringNoData(diameter: diameter) }
        }
    }

    /// Sleep (sleep composite 0–100) hero ring.
    @ViewBuilder
    private func restRing(diameter: CGFloat) -> some View {
        if let s = displayedRestScore {
            ScoreRing(value: s, range: 0...100, accent: StrandPalette.restAccent,
                      size: diameter, format: { "\(Int($0.rounded()))" })
        } else if displayDay?.recovery != nil {
            // #898: an aggregate-import user (a daily HRV/RHR import, no in-bed session) gets a Charge from
            // WatchRecovery but NO sleep_performance, so Sleep read a bare "No data" next to a lit Charge ,
            // reading as broken. When a Charge IS present for the day but Sleep is absent, say WHY honestly
            // instead. We do NOT fabricate a Sleep number , an aggregate genuinely has no scored night. A day
            // with no Charge either (truly empty) still falls through to "No data". Mirrors Android.
            emptyHeroRing(diameter: diameter) { ringNeedsTrackedNight() }
        } else {
            emptyHeroRing(diameter: diameter) { ringNoData(diameter: diameter) }
        }
    }

    /// #898: the Sleep ring's overlay when a Charge exists for the day but there's no scored sleep (the
    /// aggregate-import case). Says why Sleep is blank instead of a bare "No data", without fabricating a
    /// number. Mirrors Android's RingNeedsTrackedNight.
    @ViewBuilder
    private func ringNeedsTrackedNight() -> some View {
        VStack(spacing: 3) {
            Text("Calibrating").font(StrandFont.headline).foregroundStyle(StrandPalette.textTertiary)
                .lineLimit(1).minimumScaleFactor(0.7).fixedSize()
            Text("needs a tracked night").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                .lineLimit(1).minimumScaleFactor(0.6).fixedSize()
        }
    }

    /// The faint full-circle track with a centred overlay, shown when a score is still calibrating/absent.
    @ViewBuilder
    private func emptyHeroRing<Overlay: View>(diameter: CGFloat, @ViewBuilder overlay: () -> Overlay) -> some View {
        ZStack {
            Circle().stroke(StrandPalette.textPrimary.opacity(0.10),
                            style: StrokeStyle(lineWidth: diameter * 0.10, lineCap: .round))
            overlay()
        }
        .frame(width: diameter, height: diameter)
    }

    /// The effective canonical Strain (stored 0–100 axis). Today, detail, Trends and
    /// external publishers all resolve through Repository's freshness-aware V2 source.
    private func effortStrain(_ d: DailyMetric?) -> Double? {
        #if DEBUG
        // DEBUG promo harness: pin Strain (NOOP 0–100 axis) to the active frame's value. This single
        // point feeds the hero ring AND every Strain read-out, so they stay consistent. No-op when no
        // `--demo-hour` frame is active. Charge/Sleep are intentionally left at their seeded values.
        if let f = DemoDayHarness.active { return f.effort }
        #endif
        return repo.canonicalStrain(for: selectedDayKey)?.storedValue
    }

    /// When TODAY's Strain scores a genuine near-zero, there's enough HR to score, but it never
    /// crossed the cardiovascular "effort zone" (~50% of heart-rate reserve), explain the 0 instead
    /// of leaving a bare number that reads as a fault (#482/#480). A low-HR day honestly earns ~0, the
    /// same as a WHOOP low-strain day; the 5/MG just hits it more often (sparser HR, lower daytime
    /// peaks). Only for today, only when the score is ~0 and a score exists (a no-data ring shows its
    /// own overlay, a past day isn't annotated).
    private var effortZeroNote: String? {
        guard usesCurrentDayResolution, let s = effortStrain(displayDay), s < 1.0 else { return nil }
        return String(localized: "No cardio load yet. Strain builds once your heart rate climbs into your training zone (around 50% of your heart-rate reserve). A calm day honestly reads near zero.")
    }

    /// Strain value to feed the Strain gauge, on the SELECTED display scale (#313). The effective
    /// `strain` is on NOOP's 0–100 Strain axis; `UnitFormatter.effortValue` converts it to the
    /// user's chosen scale (0–100 native, or ×21/100 down to WHOOP's 0–21) so the arc + number
    /// match the rest of the app's Strain read-outs. Pairs with `effortGaugeMax` for the "of N".
    private func effortGaugeValue(_ d: DailyMetric?) -> Double? {
        effortStrain(d).map { UnitFormatter.effortValue($0, scale: effortScale) }
    }

    /// The Strain gauge's scale maximum, 100 on NOOP's native axis, 21 on the WHOOP axis. Drives
    /// the arc fraction and the gauge's "of N" caption so both follow the toggle (#313).
    private var effortGaugeMax: Double { 21 }

    /// Honest overlay shown over the Charge ring when today's recovery is nil: either the calibrating
    /// count or No data. The carried last-scored Charge case is NOT handled here anymore: chargeRing now
    /// intercepts it and draws a dimmed FILLED ring (so it reads like the Sleep ring, not a bare number on
    /// an empty track, #802). This overlay therefore only covers the calibrating and no-data cases.
    @ViewBuilder
    private func ringEmptyOverlay(d: DailyMetric?, diameter: CGFloat) -> some View {
        VStack(spacing: 3) {
            if let n = recoveryCalibration {
                // "Calibrating" is a long word for the ring's interior, it reads as the centre label, with
                // the same lineLimit/scaleFactor guard so it never wraps, then its "N of 4" subtitle below.
                Text("Calibrating").font(StrandFont.headline).foregroundStyle(StrandPalette.textPrimary)
                    .lineLimit(1).minimumScaleFactor(0.7).fixedSize()
                Text("\(n) of \(Baselines.minNightsSeed)").font(StrandFont.footnote).foregroundStyle(StrandPalette.textSecondary)
                    .lineLimit(1)
            } else {
                ringNoData(diameter: diameter)
            }
        }
    }

    @ViewBuilder
    private func ringNoData(diameter: CGFloat) -> some View {
        // "No data" reads as the centre label at the same weight family as the ring numbers. lineLimit +
        // fixedSize so a small flanking ring (Sleep/Strain) never wraps it mid-word inside the ring's narrow
        // interior (#495/#549).
        Text("No data").font(StrandFont.headline).foregroundStyle(StrandPalette.textSecondary)
            .lineLimit(1).minimumScaleFactor(0.7).fixedSize()
    }

    // MARK: HEART RATE, today's continuous HR, off the strap's own ~1Hz history.

    /// A full-width 24-hour heart-rate trend, plotted from 5-minute bucket means of the strap's
    /// `hrSample` history (offloaded even while the app was closed, so the day reads continuously).
    /// When there are fewer than two buckets it shows an explicit calibrating/empty card rather than
    /// vanishing , a sparse day used to render NOTHING, which read as a frozen graph (#863). Mirrored on
    /// Android (TodayScreen.kt HeartRateTrendCard).
    @ViewBuilder
    private var heartRateTrendSection: some View {
        if hrPoints.count > 1 {
            let v = hrPoints.map(\.value)
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Heart Rate", overline: "\(selectedDayOverline)")
                ChartCard(
                    title: "Beats per minute",
                    subtitle: usesCurrentDayResolution ? String(localized: "5-minute average · since midnight") : String(localized: "5-minute average · selected day"),
                    trailing: v.last.map { String(localized: "\(Int($0.rounded())) bpm") },
                    tint: StrandPalette.metricRose
                ) {
                    OverviewHRChart(
                        points: hrPoints,
                        sleep: sleepSpan,
                        workouts: workoutSpans,
                        recovery: recoveryMarker,
                        effort: effortMarker,
                        gradient: Gradient(colors: [StrandPalette.metricRose.opacity(0.55), StrandPalette.metricRose]),
                        valueRange: hrRange(v),
                        xRange: hrAxis,
                        height: NoopMetrics.chartHeight,
                        // #829 - pinch/drag zoom over the loaded day. The bound window narrows the visible
                        // x-domain only (no DB re-read); zoomBounds clamps it to the loaded day and keeps the
                        // points at full resolution while zoomed.
                        zoomDomain: $hrZoomDomain,
                        zoomBounds: hrAxis,
                        valueFormat: { String(localized: "\(Int($0.rounded())) bpm") },
                        dateFormat: { Self.hrTimeFmt.string(from: $0) }
                    )
                    // #829 follow-up: publish the chart's frame (in the shared day-swipe space) so the
                    // page-level day-swipe can mask itself over the chart, giving the pinch/pan/double-tap
                    // exclusive ownership of touches that start here. Zero-impact reader: a clear
                    // background adds no visual and no intrinsic size, and the frame is content-relative,
                    // so scrolling never re-publishes it (mirrors the HeroRingRowWidthKey pattern).
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: HRChartFrameKey.self,
                                                   value: geo.frame(in: .named(Self.daySwipeSpace)))
                        }
                    )
                } footer: {
                    ChartFooter([
                        ("Min", "\(Int((v.min() ?? 0).rounded()))"),
                        ("Avg", "\(Int((v.reduce(0, +) / Double(v.count)).rounded()))"),
                        ("Max", "\(Int((v.max() ?? 0).rounded()))"),
                    ])
                }
                // #829 - pinch/drag hint + Reset, OUTSIDE the card (the card force-fits its chart() closure
                // to chartHeight, so an in-card hint would be squashed; the Deep Timeline places its hint
                // outside the card for the same reason).
                hrZoomHint
            }
        } else {
            // #863: an empty / single-bucket day. A calibrating 4.0 banks HR slowly, so an empty curve early
            // on isn't a fault , say so explicitly instead of leaving a blank where the chart was (which read
            // as the graph freezing). We don't silently swap in another day's curve here; the honest empty
            // state is the parity-matched fix. Mirrors the Android HeartRateTrendCard empty branch.
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Heart Rate", overline: "\(selectedDayOverline)")
                ChartCard(
                    title: "Beats per minute",
                    subtitle: usesCurrentDayResolution
                        ? String(localized: "Calibrating, no heart rate banked yet today")
                        : String(localized: "No heart rate for this day"),
                    trailing: nil,
                    tint: StrandPalette.metricRose
                ) {
                    Text(usesCurrentDayResolution
                        ? "Your curve fills in as the strap offloads its history."
                        : "Step back to a day the strap was worn.")
                        .font(StrandFont.footnote)
                        .foregroundStyle(StrandPalette.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                }
            }
        }
    }

    /// #829 - the affordance row under the Today HR chart: teaches pinch/drag, and (once zoomed) shows a
    /// Reset link beside it that mirrors the chart's own double-tap reset. Decorative icon hidden from
    /// VoiceOver; the Reset button stays a real focusable control. Only the wording differs by platform
    /// (macOS has drag-pan + double-tap here, no pinch).
    @ViewBuilder private var hrZoomHint: some View {
        HStack(spacing: NoopMetrics.space2) {
            Image(systemName: hrZoomDomain == nil
                  ? "arrow.up.left.and.arrow.down.right"
                  : "arrow.down.right.and.arrow.up.left")
                .font(StrandFont.footnote.weight(.semibold))
                .accessibilityHidden(true)
            #if os(macOS)
            Text(hrZoomDomain == nil ? "Drag to pan · double-tap to reset" : "Zoomed in · drag to pan")
            #else
            Text(hrZoomDomain == nil ? "Pinch to zoom · drag to pan" : "Zoomed in · drag to pan")
            #endif
            Spacer()
            if hrZoomDomain != nil {
                Button("Reset") { resetHrZoom() }
                    .font(StrandFont.footnote)
                    .foregroundStyle(StrandPalette.accent)
                    .buttonStyle(.plain)
            }
        }
        .font(StrandFont.footnote)
        .foregroundStyle(StrandPalette.textTertiary)
        .padding(.top, NoopMetrics.space1 / 2)
    }

    /// Drop the Today HR zoom back to the full day, snapping when Reduce Motion is on (#829).
    private func resetHrZoom() {
        withAnimation(NoopMotion.gated(StrandMotion.interactive, reduced: reduceMotion)) {
            hrZoomDomain = nil
        }
    }

    /// #829 - keep a Today HR zoom window valid as the loaded axis changes across reloads. Pure +
    /// unit-testable so the rule can't drift. nil zoom stays nil. When the day's START moves (a day step =
    /// a genuinely different day), the zoom is dropped (nil) so the new day opens at full scale. When only
    /// the END extended on the SAME day (today's window growing toward `now`), the existing zoom is kept but
    /// re-clamped into the grown bounds preserving its span, so a live refresh never yanks the user out of
    /// their zoom and the window can never sit outside the day. `oldAxis == nil` (first load) keeps the zoom
    /// re-clamped into the new bounds. Reuses `OverviewHRChart.panned(deltaSeconds: 0)` as the pure clamp.
    static func reclampHrZoom(_ zoom: ClosedRange<Date>?,
                              oldAxis: ClosedRange<Date>?,
                              newAxis: ClosedRange<Date>) -> ClosedRange<Date>? {
        guard let zoom else { return nil }
        // A moved start means we stepped to a different day, so open it un-zoomed.
        if let oldAxis, oldAxis.lowerBound != newAxis.lowerBound { return nil }
        // Same day (or first load): re-clamp the kept window into the current bounds, span preserved.
        return OverviewHRChart.panned(zoom, deltaSeconds: 0, bounds: newAxis)
    }

    /// Padded HR axis range so the line never sits flush against an edge (mirrors MetricExplorer.valueRange).
    private func hrRange(_ v: [Double]) -> ClosedRange<Double> {
        guard let lo = v.min(), let hi = v.max() else { return 40...120 }
        if hi <= lo { return (lo - 5)...(hi + 5) }
        let span = hi - lo
        return (lo - span * 0.12)...(hi + span * 0.12)
    }

    // MARK: Overview HR markers (sleep band · workout glyphs · Charge / Strain)

    /// The HR chart's x-window, derived from the loaded points (used to scope workout glyphs).
    private var hrWindow: ClosedRange<Date>? {
        guard let lo = hrPoints.first?.date, let hi = hrPoints.last?.date, lo < hi else { return nil }
        return lo...hi
    }

    /// "H:MM" for a duration in seconds (e.g. a 6h06m night → "6:06").
    private func hoursMinutes(_ seconds: Int) -> String {
        let h = max(0, seconds) / 3600, m = (max(0, seconds) % 3600) / 60
        return "\(h):\(String(format: "%02d", m))"
    }

    /// Last night's sleep as a shaded band, labelled with its duration.
    private var sleepSpan: OverviewHRChart.SleepSpan? {
        guard let s = sleepToday else { return nil }
        // Use the EFFECTIVE onset so a hand-corrected bedtime shows the same band/duration here as on
        // the Sleep tab (not the detected onset). (#318)
        return .init(
            start: Date(timeIntervalSince1970: TimeInterval(s.effectiveStartTs)),
            end: Date(timeIntervalSince1970: TimeInterval(s.endTs)),
            label: hoursMinutes(s.endTs - s.effectiveStartTs)
        )
    }

    /// Each workout overlapping the HR window, as a sport glyph anchored at its HR peak.
    private var workoutSpans: [OverviewHRChart.WorkoutSpan] {
        guard let win = hrWindow else { return [] }
        return workouts.compactMap { w in
            let start = Date(timeIntervalSince1970: TimeInterval(w.startTs))
            let end = Date(timeIntervalSince1970: TimeInterval(w.endTs))
            guard end >= win.lowerBound, start <= win.upperBound else { return nil }
            return .init(start: start, end: end, symbol: sportSymbol(w.sport))
        }
    }

    /// "Recovery" marker at wake time (sleep end), else at the window start.
    /// Hidden while calibrating.
    private var recoveryMarker: OverviewHRChart.EdgeMarker? {
        guard let rec = displayDay?.recovery else { return nil }
        let at = sleepToday.map { Date(timeIntervalSince1970: TimeInterval($0.endTs)) }
            ?? hrPoints.first?.date
        guard let date = at else { return nil }
        return .init(date: date, label: String(localized: "\(Int(rec.rounded()))% Recovery"),
                     color: RecoveryBands.color(for: rec), alignment: .leading)
    }

    /// "Strain" marker pinned to the right edge (latest HR sample). Routed through the SAME formatter
    /// as the Strain tile (`UnitFormatter.effortDisplay`) so it honours the 0–100 / WHOOP-0–21 scale
    /// preference (#268) and reads identically, the stored strain is on the 0–100 axis, so a morning
    /// "21.2" is 21.2-of-100, not WHOOP's near-max 21-of-21.
    private var effortMarker: OverviewHRChart.EdgeMarker? {
        guard let strain = effortStrain(displayDay), let date = hrPoints.last?.date else { return nil }
        return .init(date: date,
                     label: String(localized: "\(StrainScale.formatted(strain)) Strain"),
                     color: StrandPalette.strainAccent, alignment: .trailing)
    }

    // MARK: (b) METRICS, one uniform grid of 104pt StatTiles, every cell filled.

    @ViewBuilder
    private var metricsSection: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            // The section header keeps its "14-day trend" trailing label; an Edit control sits beside it
            // to open the local layout editor (#251). No new nav destination, a sheet over Today.
            HStack(alignment: .firstTextBaseline) {
                SectionHeader("Key Metrics", overline: "\(selectedDayOverline)", trailing: String(localized: "14-day trend"))
                Button {
                    showingMetricsEditor = true
                } label: {
                    Label("Edit", systemImage: "slider.horizontal.3")
                        .font(StrandFont.footnote)
                }
                .buttonStyle(.plain)
                .foregroundStyle(StrandPalette.accent)
                .accessibilityLabel("Edit Key Metrics")
                .help("Choose which Key Metrics show and reorder them")
            }
            // Render the enabled tiles in the saved order; an empty layout still shows the default set.
            // S5: cap the grid to the first `metricsCollapsedCap` tiles behind a "Show all metrics" expander.
            // This collapses OVERFLOW ONLY (the visible tiles stay in the user's saved order), and no
            // pinned/selected tile is dropped or reordered (#251); the rest just fold until the expander.
            LazyVGrid(columns: grid, alignment: .leading, spacing: NoopMetrics.gap) {
                ForEach(visibleKeyMetrics) { metric in
                    // Pin every tile to one height so the grid reads as an even matrix. A LazyVGrid only
                    // offers a cell its own content height, so maxHeight: .infinity never stretched a
                    // shorter tile up to its row-mate: a tile carrying a sparkline (e.g. Sleep) sat taller
                    // than a plain-value one and the row looked ragged. A single fixed height fixes that,
                    // and holds up as text scales because it clears the tallest tile layout.
                    keyMetricTile(metric)
                        .frame(maxWidth: .infinity)
                        .frame(height: NoopMetrics.keyMetricTileHeight)
                }
            }
            if metricsHasOverflow {
                metricsExpander
            }
        }
        .sheet(isPresented: $showingMetricsEditor) {
            KeyMetricsEditorSheet(layoutRaw: $keyMetricsRaw)
        }
    }

    /// S5: the Key-Metric tiles actually rendered: all of them when expanded, else the first
    /// `metricsCollapsedCap` (overflow folds behind the expander). Order is the user's saved order, sliced
    /// from the front, so a pinned tile is never dropped or reordered (#251); only the tail collapses.
    private var visibleKeyMetrics: [KeyMetric] {
        let all = enabledKeyMetrics
        if metricsExpanded || all.count <= Self.metricsCollapsedCap { return all }
        return Array(all.prefix(Self.metricsCollapsedCap))
    }

    /// True when there are more enabled tiles than the collapsed cap, so the expander is worth showing.
    private var metricsHasOverflow: Bool { enabledKeyMetrics.count > Self.metricsCollapsedCap }

    /// S5: the "Show all metrics" / "Show fewer" expander under the capped grid. Toggles `metricsExpanded`
    /// only; it never changes WHICH tiles are enabled or their order (that stays the #251 editor's job).
    private var metricsExpander: some View {
        let hidden = max(0, enabledKeyMetrics.count - Self.metricsCollapsedCap)
        return Button {
            withAnimation(StrandMotion.interactive) { metricsExpanded.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(metricsExpanded ? "Show fewer" : "Show all metrics")
                    .font(StrandFont.footnote)
                if !metricsExpanded {
                    Text("\(hidden)")
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                Image(systemName: metricsExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(StrandPalette.accent)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(metricsExpanded ? "Show fewer metrics" : "Show all metrics, \(hidden) more")
    }

    /// A carried recovery-vital tile's (value, caption): today's own value wins (with the metric's
    /// static unit caption); otherwise, when we're carrying the last scored day (#543), the PRIOR row's
    /// value with a "Last night · <date>" caption so the whole recovery side stays consistent rather than
    /// blanking to ", " at the rollover. A metric the carried row genuinely lacks (e.g. SpO₂ on a BLE-only
    /// night) still falls through to ", " with its unit caption, we never fabricate the new day's value.
    /// `format` renders the stored Double; `today`/`prior` pull the metric off a row (Int metrics map up).
    private func carriedVital(
        unit: String,
        today: Double?,
        prior: (DailyMetric) -> Double?,
        format: (Double) -> String
    ) -> (value: String, caption: String?) {
        if let v = today { return (format(v), unit) }
        if let p = lastScoredRecoveryDay, let v = prior(p) {
            return (format(v), carriedCaption(p))
        }
        // H10, an empty vital on TODAY reads honestly ("After tonight's sleep") instead of a lone unit
        // beside a bare ", ", which looked like a fault; a navigated PAST day keeps the plain unit (it's
        // genuinely missing data the user can't act on now). Pure copy via `emptyVitalCaption`.
        if let honest = Self.emptyVitalCaption(unit: unit, isToday: usesCurrentDayResolution) {
            return ("—", honest)
        }
        return ("—", unit)
    }

    /// One Key-Metric tile, keyed so the grid can be filtered + reordered per the saved layout (#251).
    /// Each case is byte-for-byte the tile that used to be hard-coded in the grid, the refactor only
    /// changes WHICH tiles render and in WHAT order, never how an individual tile looks.
    @ViewBuilder
    private func keyMetricTile(_ metric: KeyMetric) -> some View {
        let d = displayDay
        let aLatest = appleDays.last
        switch metric {
        case .charge:
            // Order of precedence: today's own scored recovery → mid-calibration "N of 4" → the last
            // scored day carried over ("Last night · <date>", #543) so a post-rollover today that
            // isn't scored yet keeps a real Charge instead of a bare "No Data" while live HR ticks →
            // ", " only when there is genuinely nothing banked anywhere. The carry-over shows the PRIOR
            // value labelled as prior, it never fabricates a number for the new day.
            let carried = lastScoredCharge
            StatTile(
                label: "Recovery",
                value: d?.recovery.map { "\(Int($0.rounded()))%" }
                    ?? recoveryCalibration.map { "\($0)/\(Baselines.minNightsSeed)" }
                    ?? carried.map { "\(Int($0.value.rounded()))%" } ?? "—",
                // Component 2: never a bare blank, when there's no number, no calibration count and
                // nothing to carry, the caption states the honest "Needs the strap" rather than nothing.
                caption: d?.recovery.map { RecoveryBands.word(for: $0) }
                    ?? recoveryCalibration.map { _ in String(localized: "Calibrating") }
                    ?? carried.map { $0.caption }
                    ?? Self.needsStrapCaption,
                accent: d?.recovery.map { RecoveryBands.color(for: $0) }
                    ?? carried.map { RecoveryBands.color(for: $0.value) } ?? StrandPalette.textPrimary,
                sparkline: sparks["recovery"],
                sparkColor: StrandPalette.recoveryData,
                // Inline ⓘ in the tile header, like Strain and Sleep (#495).
                accessory: { scoreInfoButton(.recovery) }
            )
        case .effort:
            // Unscored TODAY → a short "building" hint instead of the "of N" axis caption, so a
            // fresh user reads "coming" not "broken" (#527); a scored day keeps "of N".
            let storedStrain = effortStrain(d)
            StatTile(
                label: "Strain",
                value: storedStrain.map { UnitFormatter.effortDisplay($0, scale: effortScale) } ?? "—",
                caption: storedStrain.map {
                    StrainScale.band(StrainScale.displayValue(fromStored: $0)).title
                } ?? (buildingHint(.effort) ?? String(localized: "Calibrating")),
                accent: storedStrain.map { _ in StrandPalette.strainAccent } ?? StrandPalette.textPrimary,
                sparkline: sparks["strain"],
                sparkColor: StrandPalette.strain066,
                // Inline ⓘ in the tile header (not a corner overlay) so it never sits over the value (#495).
                accessory: { scoreInfoButton(.strain) }
            )
        case .rest:
            // Unscored TODAY → "building, wear it tonight" instead of a lone ", " caption (#527);
            // a scored day keeps its sleep-duration / efficiency caption.
            StatTile(
                label: "Sleep",
                value: displayedRestScore.map { "\(Int($0.rounded()))%" } ?? "—",
                // Component 2: a scored day shows its duration/efficiency caption; an unscored TODAY shows
                // the "building" hint; a past day with no Sleep falls to the honest "Needs the strap" rather
                // than a bare blank, so the tile always carries a state.
                caption: displayedRestScore != nil ? restCaption(d)
                    : (buildingHint(.rest) ?? restCaption(d) ?? Self.needsStrapCaption),
                accent: displayedRestScore.map { _ in StrandPalette.sleepAccent } ?? StrandPalette.textPrimary,
                // The Sleep composite (0–100) trend, not raw sleep minutes, tracks the score above (#614).
                sparkline: sparks["sleep_performance"],
                sparkColor: StrandPalette.metricPurple,
                // Inline ⓘ in the tile header (not a corner overlay) so it never sits over the value (#495).
                accessory: { scoreInfoButton(.sleep) }
            )
        case .hrv:
            // Carry the last scored night's HRV at the rollover (#543), today's wins, the carried value
            // is stamped "Last night · <date>", and a never-scored metric still shows ", ".
            let hrv = carriedVital(unit: "ms", today: d?.avgHrv,
                                   prior: { $0.avgHrv }, format: { "\(Int($0.rounded()))" })
            StatTile(
                label: "HRV",
                value: hrv.value,
                caption: hrv.caption,
                accent: hrv.value == "—" ? StrandPalette.textPrimary : StrandPalette.metricPurple,
                sparkline: sparks["hrv"],
                sparkColor: StrandPalette.metricPurple,
                // Inline ⓘ in the tile header, like the score tiles (#495): what HRV means and what a good value is.
                accessory: {
                    InfoGlyphButton(accessibilityLabel: MetricInfo.hrv.accessibilityLabel) { metricInfo = .hrv }
                }
            )
        case .restingHr:
            let rhr = carriedVital(unit: "bpm", today: d?.restingHr.map(Double.init),
                                   prior: { $0.restingHr.map(Double.init) }, format: { "\(Int($0.rounded()))" })
            StatTile(
                label: "Resting HR",
                value: rhr.value,
                caption: rhr.caption,
                accent: rhr.value == "—" ? StrandPalette.textPrimary : StrandPalette.metricRose,
                sparkline: sparks["rhr"],
                sparkColor: StrandPalette.metricRose
            )
        case .bloodOxygen:
            let spo2 = carriedVital(unit: "SpO₂", today: d?.spo2Pct,
                                    prior: { $0.spo2Pct }, format: { String(format: "%.0f%%", $0) })
            StatTile(
                label: "Blood Oxygen",
                value: spo2.value,
                caption: spo2.caption,
                accent: spo2.value == "—" ? StrandPalette.textPrimary : StrandPalette.metricCyan,
                sparkline: sparks["spo2"],
                sparkColor: StrandPalette.metricCyan
            )
        case .respiratory:
            // Respiratory keeps its sparkline-tail fallback for a NON-carrying today (a sparse-but-recent
            // value still reads); when carrying, the prior scored night's respiratory is shown + stamped.
            let respCarry = carriedVital(unit: "rpm", today: d?.respRateBpm,
                                         prior: { $0.respRateBpm }, format: { String(format: "%.1f", $0) })
            let respValue = respCarry.value == "—" && lastScoredRecoveryDay == nil
                ? latestString("resp_rate", decimals: 1) : respCarry.value
            StatTile(
                label: "Respiratory",
                value: respValue,
                // When the sparkline-tail fallback surfaces a real value (respValue ≠ ", " while respCarry
                // was empty), use the plain "rpm" caption, not carriedVital's empty "After tonight's sleep"
                // state, so the caption matches the shown number (H10 mustn't mislabel a real value).
                caption: (respValue != "—" && respCarry.value == "—") ? "rpm" : respCarry.caption,
                accent: respValue == "—" ? StrandPalette.textPrimary : StrandPalette.accent,
                sparkline: sparks["resp_rate"],
                sparkColor: StrandPalette.accent
            )
        case .steps:
            // Prefer a REAL step count: the strap's own @57 counter (DailyMetric.steps, WHOOP 5/MG),
            // then Apple Health FOR THE SELECTED DAY (#589, when the user imported phone steps for this
            // day, show THAT number directly, not the strap estimate), then the loaded Apple-Health steps
            // sparkline tail as a last-resort recent value. Only when a day has NONE of those real sources
            // do we fall back to the on-device ESTIMATE (steps_est) a WHOOP 4.0 user gets, flagged "est."
            // so it's never mistaken for a measured count. Mirrors Android (#276/#150).
            // #843/#813, a day shows a REAL count only from the strap (@57) or a SAME-DAY phone import.
            // Never the latest imported Apple-Health row (it can be days stale) or the sparkline tail (that
            // is the most-recent value, not this day's): both froze the tile on an old import. Otherwise
            // fall through to the on-device estimate ("est."). Mirrors Android stepsForDay (#276/#150).
            let dayKey = selectedDayKey
            let appleStepsForDay = Self.phoneSteps(on: dayKey, in: appleDays)
            let todaySteps = TodaySteps(daily: d?.steps, apple: appleStepsForDay,
                                        estimate: stepsEstByDay[dayKey])
            let realSteps: String? = todaySteps.recorded.map { intString(Double($0)) }
            let estSteps = todaySteps.estimate
            // H6, only an ESTIMATED day (no real strap/phone count, so the on-device estimate filled in)
            // gets the calibration entry; a real measured count needs no calibration.
            let isEstimated = realSteps == nil && estSteps != nil
            // #589, when the tile would be BLANK on a strap that estimates steps (WHOOP 4.0: the steps
            // pipeline has run, so there's calibration state recorded) explain WHY rather than a bare ", ",
            // and still expose the ⚙︎ so the user can reach the sheet to set a manual coefficient.
            let needsCalibration = realSteps == nil && estSteps == nil && stepsPipelineActive
            StatTile(
                label: "Steps",
                value: realSteps ?? estSteps.map { intString(Double($0)) } ?? "—",
                // An estimated day reads "est." plus the calibration STATUS (k / days / confidence) so a
                // frozen-looking estimate self-explains (#760/#792); a not-yet-calibrated day says how many
                // more phone-counted days are needed (so a blank tile is never silently unexplained, #589).
                caption: realSteps != nil ? String(localized: "today")
                    : (estSteps != nil ? stepsEstimateCaption
                       : (needsCalibration ? stepsCalibrationCaption : String(localized: "today"))),
                accent: (realSteps != nil || estSteps != nil) ? StrandPalette.metricCyan : StrandPalette.textPrimary,
                sparkline: sparks["steps"],
                sparkColor: StrandPalette.metricCyan,
                // H6, an estimated (or awaiting-calibration) steps tile carries a small ⚙︎ that opens the
                // steps-calibration sheet (the SAME one Settings hosts), so a WHOOP 4.0 user can tune or
                // hand-set the estimate from here even before enough auto-fit days exist (#589).
                // #316, a day with a REAL measured count (not an estimate) and a known @63 activity class
                // instead shows a small still/walk/run glyph, so the tile quietly says what the wrist was
                // doing. The two are mutually exclusive (the gear is only for estimated/blank days), so they
                // never collide in the single accessory slot.
                accessory: {
                    if isEstimated || needsCalibration {
                        stepsCalibrationButton
                    } else if realSteps != nil, let cls = stepActivityClassToday {
                        stepActivityIcon(cls)
                    }
                }
            )
        case .weight:
            StatTile(
                label: "Weight",
                value: weightTile(aLatest?.weightKg).value,
                caption: weightTile(aLatest?.weightKg).caption,
                accent: StrandPalette.accent,
                sparkline: sparks["weight"],
                sparkColor: StrandPalette.accent
            )
        case .calories:
            StatTile(
                label: "Calories",
                value: caloriesText,
                caption: String(localized: "total"),
                accent: StrandPalette.metricAmber,
                sparkline: caloriesCard.sparkline,
                sparkColor: StrandPalette.metricAmber
            )
        }
    }

    // MARK: (c) LAST WORKOUTS, SAME grid, uniform 104pt workout tiles.

    @ViewBuilder
    private var workoutsSection: some View {
        if !workouts.isEmpty {
            VStack(alignment: .leading, spacing: NoopMetrics.gap) {
                SectionHeader("Last Workouts", overline: "Activity",
                              trailing: String(localized: "\(workouts.count) total"))
                LazyVGrid(columns: grid, alignment: .leading, spacing: NoopMetrics.gap) {
                    ForEach(Array(workouts.prefix(6).enumerated()), id: \.offset) { _, w in
                        StatTile(
                            label: "\(WorkoutSource.displaySport(w.sport))",
                            value: workoutDuration(w),
                            caption: workoutCaption(w),
                            accent: StrandPalette.effortTint(
                                fraction: (StrainResolver.canonicalWorkout(w)?.storedValue ?? 0)
                                    / StrainScorer.maxStrain),
                            delta: w.energyKcal.map { "\(Int($0.rounded())) kcal" },
                            deltaColor: StrandPalette.metricAmber
                        )
                    }
                }
            }
        }
    }

    // MARK: (d) DATA SOURCES, one full-width footer card.

    @ViewBuilder
    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: NoopMetrics.gap) {
            SectionHeader("Data Sources", overline: "Provenance")
            // S5: collapsed to a single "Synced from: …" summary line by default; tapping expands the full
            // per-source rows + strap battery/sync inline. Nothing is removed, the detail is one tap away.
            if sourcesExpanded {
                NoopCard {
                    VStack(alignment: .leading, spacing: 12) {
                        // A header row to collapse it back, so the expanded card has an obvious "less" cue.
                        Button {
                            withAnimation(StrandMotion.interactive) { sourcesExpanded = false }
                        } label: {
                            HStack {
                                Text("Synced from").strandOverline()
                                Spacer()
                                Image(systemName: "chevron.up")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(StrandPalette.textTertiary)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Hide data source detail")
                        Divider().overlay(StrandPalette.hairline)
                        sourceRow(
                            badge: "Whoop",
                            tint: StrandPalette.accent,
                            present: !repo.days.isEmpty,
                            detail: String(localized: "\(repo.days.count) days · \(repo.sleeps.count) sleeps")
                        )
                        Divider().overlay(StrandPalette.hairline)
                        sourceRow(
                            badge: "Apple Health",
                            tint: StrandPalette.metricCyan,
                            present: !appleDays.isEmpty,
                            detail: String(localized: "\(appleDays.count) days · \(workouts.filter { WorkoutSource.isAppleHealth($0.source) }.count) workouts")
                        )
                        if xiaomiDays > 0 {
                            Divider().overlay(StrandPalette.hairline)
                            sourceRow(
                                badge: "Mi Band",
                                tint: StrandPalette.metricAmber,
                                present: true,
                                detail: String(localized: "\(xiaomiDays) days · \(xiaomiSleeps) sleeps")
                            )
                        }
                        strapBatteryRow
                        Divider().overlay(StrandPalette.hairline)
                        strapSyncRow
                    }
                }
            } else {
                sourcesSummaryRow
            }
        }
    }

    /// S5: the collapsed Data Sources footer: a single "Synced from: WHOOP, Apple Watch >" line that taps
    /// to expand the full per-source rows. Lists only the sources that actually have data (so a strap-only
    /// user doesn't read "Apple Health"), and falls back to an honest "No sources yet" when nothing's banked.
    private var sourcesSummaryRow: some View {
        Button {
            withAnimation(StrandMotion.interactive) { sourcesExpanded = true }
        } label: {
            NoopCard {
                HStack(spacing: 8) {
                    Text(Self.syncedFromSummary(
                        hasWhoop: !repo.days.isEmpty,
                        hasApple: !appleDays.isEmpty,
                        hasXiaomi: xiaomiDays > 0))
                        .font(StrandFont.subhead)
                        .foregroundStyle(StrandPalette.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(StrandPalette.textTertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Data sources")
        .accessibilityHint("Show what NOOP is synced from")
    }

    /// PURE: the "Synced from: …" summary string for the collapsed footer (S5). Names the sources with
    /// data using the audience-facing words ("WHOOP", "Apple Watch" for Apple Health, "Mi Band"); "No
    /// sources yet" when nothing is banked. Unit-testable so the collapsed copy can't drift. The expanded
    /// card still uses the existing per-source rows, so the Apple-Health provenance footer is unchanged.
    static func syncedFromSummary(hasWhoop: Bool, hasApple: Bool, hasXiaomi: Bool) -> String {
        var names: [String] = []
        if hasWhoop { names.append("WHOOP") }
        if hasApple { names.append("Apple Watch") }
        if hasXiaomi { names.append("Mi Band") }
        guard !names.isEmpty else { return String(localized: "No sources yet") }
        return String(localized: "Synced from: \(names.joined(separator: ", "))")
    }

    @ViewBuilder
    private func sourceRow(badge: String, tint: Color, present: Bool, detail: String) -> some View {
        HStack(spacing: 10) {
            SourceBadge("\(badge)", tint: present ? tint : StrandPalette.textTertiary)
            Spacer()
            Text(present ? detail : String(localized: "Not connected"))
                .font(StrandFont.captionNumber)
                .foregroundStyle(present ? StrandPalette.textSecondary : StrandPalette.textTertiary)
        }
    }

    /// Honest strap-sync outcome, the live-observing subview (StrapSyncRow) renders it. Kept as a
    /// property so `sourcesSection`'s call site is unchanged; the subview owns the `LiveState` observation
    /// so a 1 Hz HR tick refreshes only this row, not the whole dashboard (scroll-stutter fix).
    private var strapSyncRow: some View { StrapSyncRow() }

    /// Strap battery on the dashboard (#159), the live-observing subview (StrapBatteryRow) renders it,
    /// including its own leading divider when shown. Property wrapper keeps the call site unchanged.
    private var strapBatteryRow: some View { StrapBatteryRow() }

    // MARK: - Scoring-guide info affordance

    /// A small ⓘ that opens the scoring guide at the given score's section. Sized + tinted as
    /// unobtrusive chrome so it sits in a tile/card corner without competing with the value.
    private func scoreInfoButton(_ section: ScoreSection) -> some View {
        InfoGlyphButton(accessibilityLabel: "How \(section.displayName) is calculated") {
            guideSection = section
        }
        .help("How this score is calculated")
    }

    /// H6, the small ⚙︎ on an ESTIMATED Steps tile that opens the steps-calibration sheet. A WHOOP 4.0
    /// strap doesn't transmit steps, so NOOP estimates them from motion calibrated to the phone's count;
    /// this puts the "tune that estimate" entry right where the user reads the "est." caption.
    private var stepsCalibrationButton: some View {
        Button {
            showStepsCalibration = true
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(StrandPalette.textTertiary)
                .padding(8)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Calibrate steps estimate")
        .help("Calibrate the steps estimate")
    }

    /// #316 / @63, the small still/walk/run glyph on a REAL (measured) Steps tile. Maps the decoded
    /// activity-class enum (0=still, 1=walk, 2=run) to an SF Symbol, tinted with the tile's own metric
    /// colour so it reads as part of the tile rather than an alert. Mirrors the Android DirectionsWalk/Run
    /// + AccessibilityNew icon set + semantics exactly (cross-platform parity). Subtle and optional-feeling:
    /// a day with no known class shows nothing (the caller only invokes this for a non-nil 0/1/2).
    private func stepActivityIcon(_ activityClass: Int) -> some View {
        let symbol: String
        let label: String
        switch activityClass {
        case 1:  symbol = "figure.walk"; label = String(localized: "Walking")
        case 2:  symbol = "figure.run";  label = String(localized: "Running")
        default: symbol = "figure.stand"; label = String(localized: "Still")   // 0 = still
        }
        return Image(systemName: symbol)
            .font(.system(size: 12, weight: .regular))
            .foregroundStyle(StrandPalette.metricCyan)
            .accessibilityLabel(label)
            .help(label)
    }

    /// #589, true once the WHOOP-4.0 steps-ESTIMATE pipeline has run for this user, i.e. the
    /// IntelligenceEngine has mirrored some calibration state into the profile (a fitted/manual
    /// coefficient, OR a recorded count of overlapping phone-counted days while still gathering).
    /// Gates the "needs calibration" affordance so a user whose strap reports real steps (5/MG) or who
    /// has no strap at all never sees a steps-calibration prompt on a blank tile.
    private var stepsPipelineActive: Bool {
        profile.stepsCalibrationCoefficient > 0
            || profile.stepsManualCoefficient > 0
            || profile.stepsCalibrationSampleDays > 0
    }

    /// #589, the honest one-liner for a blank, not-yet-calibrated Steps tile: how many more days the
    /// phone also has to count steps before an estimate appears. Built from the SAME engine descriptor
    /// Settings uses (`StepsEstimateEngine.CalibrationStatus`) so the wording matches across surfaces.
    private var stepsCalibrationCaption: String {
        let status = StepsEstimateEngine.CalibrationStatus.needsMoreDays(
            have: profile.stepsCalibrationSampleDays,
            need: StepsEstimateEngine.minCalibrationDays)
        return status.headline
    }

    /// #760/#792: the caption under an ESTIMATED Steps tile: "est. · <status detail>", where the detail is
    /// the engine's own STATUS line (manual k, or k=… from N days + confidence tier) built from the SAME
    /// persisted calibration the estimate used. So a WHOOP 4.0 user can see WHY the number reads as it does
    /// (and why it may look frozen at low confidence) right where they notice the "est." flag, matching
    /// Android. Falls back to a bare "est." if no coefficient is recorded yet.
    private var stepsEstimateCaption: String {
        let status: StepsEstimateEngine.CalibrationStatus = profile.stepsCalibrationManual
            ? .manual(coefficient: profile.stepsCalibrationCoefficient,
                      sampleDays: profile.stepsCalibrationSampleDays)
            : .calibrated(coefficient: profile.stepsCalibrationCoefficient,
                          sampleDays: profile.stepsCalibrationSampleDays,
                          confidence: profile.stepsCalibrationConfidence)
        guard profile.stepsCalibrationCoefficient > 0 else { return String(localized: "est.") }
        return String(localized: "est. · \(status.detail)")
    }

    // MARK: - Loading

    /// #755: the dashboard load is split into a DAY-SCOPED set (the selected day's HR window, Sleep score,
    /// sleep band, live Strain, provenance, axis, everything that must re-resolve when the user chevrons
    /// to another day) and a HISTORY-WIDE set (the 10 sparklines, workouts, the cross-source bundles, the
    /// "your cards" series, all independent of which day is selected). The day-scoped reads are a handful
    /// of queries and ALWAYS run, so a day-switch or a tab-return repaints the screen immediately. The
    /// history-wide reads are the bulk (~40 reads) and are DEFERRED while a multi-chunk backfill is actively
    /// writing to the single-connection store (`live.backfilling`), because running them then both stutters
    /// the screen and contends with the bulk writes. They are never permanently skipped: the coalesced
    /// trailing refresh after the backfill quiesces (AppModel's debounced `backfillDataAvailableAt` sink) bumps
    /// `refreshSeq`, which re-fires this task with `live.backfilling` false, and the deferred set runs then.
    /// Values + provenance are byte-identical to the old single-pass `loadAll` whenever each part runs.
    private func loadAll() async {
        let trace = PerformanceTrace.begin("today_load")
        defer { PerformanceTrace.end(trace) }
        // Always refresh the selected day (cheap, and it's what a day-switch / return-to-tab needs). Since
        // #860 retired the launch auto-land, this pass no longer changes `selectedDayOffset`, so there's no
        // re-fire to bail for: the history-wide set + the new-day announce run straight through below.
        guard await loadDayScoped() else { return }
        // One immutable, UI-shaped commit after every current load path, including cache restores. An obsolete
        // day load returns above without publishing any screen state; its replacement owns the next commit.
        defer { refreshScreenSnapshot() }
        // #849: a bare Today RE-MOUNT (tab-away + return, or an Apple-Health import that recreates the view)
        // re-fires this task with TodayView's `@State` reset, so the heavy history-wide pass re-ran in full
        // every time even when NOTHING in the data had changed: hundreds of redundant reads (incl. the
        // per-day raw-HR queries) that lag the screen on return. Guard on `refreshSeq`, which only advances
        // when a refresh() actually published new data: if we already loaded the history-wide set for the
        // CURRENT seq, the data on screen is correct and we skip the reload. The marker lives on the
        // long-lived `repo` (not @State), so it survives the re-mount that resets `loadedHistoryWideOnce`.
        // The day-scoped reads above ALWAYS run, so a day-switch / return still repaints instantly.
        let currentSeq = repo.refreshSeq
        // #849 no-op guard: have we ALREADY run the history-wide pass for this exact data state? If so the
        // dashboard data is unchanged, so a bare re-mount must NOT re-run the ~40 reads + per-workout strap-HR
        // pass. A TabView/module switch (and the post-import re-mount) tears down TodayView's `@State`, so we
        // RESTORE the history-wide outputs from the cache on `repo` (a handful of in-memory assignments)
        // rather than re-querying, otherwise the dashboard would flash empty. This wins over the
        // first-load-this-mount path below, which would otherwise treat the re-mount as a cold launch and
        // reload identical data. If the cache is somehow absent (defensive), fall through and reload.
        if repo.todayHistoryWideLoadedSeq == currentSeq, let cached = repo.todayHistoryWideCache {
            restoreHistoryWide(cached)
            // #989: hydration is excluded from the snapshot (a drink logged since would be stale), so a
            // restore re-reads it live, one cheap row.
            await reloadHydration()
            loadedHistoryWideOnce = true
            announceNewDaysIfNeeded()
            return
        }
        // Defer the heavy history-wide reads ONLY on a re-load while a backfill is actively writing, so they
        // don't contend with the offload's bulk writes on the single-connection store. But ALWAYS run them on
        // the FIRST load (even mid-offload): otherwise a cold launch during a sync would show a blank
        // dashboard (no sparklines / workouts / your-cards) until the offload ends (#755). Loading on the
        // first pass also makes the mount-during-sync flag race harmless: with no data yet we load regardless
        // of the flag. The deferred set is guaranteed to run later via the coalesced refresh (see .task note).
        if !backfillActivelyWriting || !loadedHistoryWideOnce {
            await loadHistoryWide()
            loadedHistoryWideOnce = true
            // Record the seq we just loaded so a later re-mount with unchanged data short-circuits above.
            repo.todayHistoryWideLoadedSeq = currentSeq
        }
        announceNewDaysIfNeeded()
    }

    /// True while the strap is mid history-offload, the SAME signal the "Syncing strap history…" note
    /// reads (`LiveState.backfilling`, set across BLEManager.startBackfilling/exitBackfilling). Used to
    /// defer the bulk history-wide reads so they don't contend with the offload's bulk writes (#755).
    private var backfillActivelyWriting: Bool { liveBackfillingFlag }

    /// 14-day sparklines + the cross-source bundles + the "your cards" series + workouts, everything that
    /// does NOT depend on `selectedDayOffset`. The bulk of the dashboard's reads; deferred during an active
    /// backfill (see `loadAll`). Same reads, same derivations, same assignment order as before.
    private func loadHistoryWide() async {
        // 14-day sparklines, Whoop + Apple Health. These reads are mutually independent (distinct
        // metric keys/sources), so kick them all off concurrently with `async let` and await the
        // results below. Each hits the @MainActor Repository, fires its `await store.*` on the
        // WhoopStore actor and suspends, releasing the main actor so the next read can start,         // instead of fully round-tripping one at a time. The assignments below stay on the main
        // actor and the final values are byte-identical to the sequential version.
        async let recoverySpark      = sparkValues("recovery", source: "my-whoop", window: 14)
        async let strainSpark        = sparkValues("strain", source: "my-whoop", window: 14)
        async let sleepTotalSpark    = sparkValues("sleep_total_min", source: "my-whoop", window: 14)
        async let hrvSpark           = sparkValues("hrv", source: "my-whoop", window: 14)
        async let rhrSpark           = sparkValues("rhr", source: "my-whoop", window: 14)
        async let spo2Spark          = sparkValues("spo2", source: "my-whoop", window: 14)
        async let respRateSpark      = sparkValues("resp_rate", source: "apple-health", window: 14)
        async let stepsAppleSpark    = sparkValues("steps", source: "apple-health", window: 14)
        async let weightSpark        = sparkValues("weight", source: "apple-health", window: 90)

        sparks["recovery"]        = await recoverySpark
        sparks["strain"]          = await strainSpark
        sparks["sleep_total_min"] = await sleepTotalSpark
        sparks["hrv"]             = await hrvSpark
        sparks["rhr"]             = await rhrSpark
        sparks["spo2"]            = await spo2Spark
        sparks["resp_rate"]   = await respRateSpark
        sparks["steps"]       = await stepsAppleSpark
        // Steps prefer the strap's own @57 daily total (no metricSeries, it lives on the daily row),
        // so a strap-only WHOOP 5/MG user gets a steps trend without Apple Health. Falls back to the
        // Apple Health series above when the strap supplied no steps (#276). This synchronous overwrite
        // must run AFTER sparks["steps"] is assigned from the Apple-Health read above (unchanged order).
        let strapSteps = repo.days.suffix(14).compactMap { $0.steps.map(Double.init) }
        if !strapSteps.isEmpty {
            sparks["steps"] = strapSteps
            stepsSparkLastDay = repo.days.suffix(14).last(where: { $0.steps != nil })?.day
        } else {
            stepsSparkLastDay = nil
        }
        sparks["weight"]      = await weightSpark

        // Steps ESTIMATE per day (WHOOP 4.0 motion → calibrated steps), the Mi-Band series, workout +
        // Apple-daily rows, and the three "your cards" series, all history-wide (none depends on the
        // selected day) and mutually independent (distinct keys/sources). Fire them concurrently with
        // `async let`, then await each where its result is first used, same data, same derivations, same
        // assignment order as before. (The Sleep score + provenance resolves moved to loadDayScoped, #755.)
        async let stepsEstSeriesA    = repo.exploreSeries(key: "steps_est", source: "my-whoop")
        // Only the six newest workout tiles read reconciled HR/Effort; the count, source filter, day filter and
        // spans never touch those fields, so reconcile just the head instead of up to 300 HR range reads.
        async let workoutsA          = repo.workoutRows(reconcileLimit: 6)
        async let appleDaysA         = repo.appleDailyRows()
        async let xStepsA            = repo.series(key: "steps", source: "xiaomi-band")
        async let xSleepA            = repo.series(key: "sleep_total_min", source: "xiaomi-band")
        // #753: the pinned Stress card must read its number the SAME way StressView (the detail page) does,
        // not off the merged stress series' last row. StressView builds `StressModel(days: repo.days,
        // stored:)` and shows `model.score`, which PREFERS today's stored stress row but otherwise DERIVES
        // today's score from the live `repo.days` RHR/HRV baseline. The old pinned read
        // (`exploreSeries("stress").last`) returned the latest *banked* day instead, so when today had no
        // stored stress row yet the pinned card sat on yesterday's number (e.g. "2") while the detail page
        // moved to today's freshly-derived value. They diverged because they computed from different sources
        // AND the pinned card never re-derived. Reading the SAME `repo.series` the detail uses, and building
        // the SAME StressModel below, ties the pinned card to today's score; both then refresh on the shared
        // `repo.refreshSeq` task key (loadAll's TodayLoadKey) and stay in sync.
        async let stressStoredA      = repo.series(key: "stress", source: "my-whoop")
        async let fitnessAgeSeriesA  = repo.exploreSeries(key: "fitness_age", source: "my-whoop")
        async let vitalitySeriesA    = repo.exploreSeries(key: "vitality", source: "my-whoop")

        // Steps ESTIMATE per day (WHOOP 4.0 motion → calibrated steps). exploreSeries reads the computed
        // "-noop" metricSeries the IntelligenceEngine writes, exactly like the Explore "steps_est" metric.
        // Only consulted when a day has no REAL step count (see the .steps tile), so it never overrides a
        // measured value, it just fills the gap a 4.0 user would otherwise see as ", ".
        let stepsEstSeries = await stepsEstSeriesA
        stepsEstByDay = Dictionary(stepsEstSeries.map { ($0.day, Int($0.value.rounded())) },
                                   uniquingKeysWith: { _, last in last })

        workouts = await workoutsA
        appleDays = await appleDaysA
        // Mi Band (Mi Fitness import), distinct days across its representative metric keys.
        let xSteps = await xStepsA
        let xSleep = await xSleepA
        xiaomiDays = Set(xSteps.map(\.day) + xSleep.map(\.day)).count
        // Your cards (#582 / Design Reset): Stress / Fitness age / Vitality for the pinned home cards.
        // #753: Stress mirrors StressView. `StressModel(days:stored:).score` is TODAY's score (stored row
        // preferred, else derived off the live RHR/HRV baseline), so the pinned card never lags the detail
        // page on a day with no banked stress row. Cached history evidence distinguishes a first baseline
        // from an established baseline with no usable signal today. Fitness age / Vitality keep their merged reads.
        let storedStress = await stressStoredA
        stressStored = storedStress
        stressHistoryAvailable = StressPresentation.historyAvailable(
            days: repo.days,
            stored: storedStress
        )
        stressToday = StressModel(days: repo.days, stored: storedStress)?.score
        // The independent foreground Stress task owns the real hourly curve and its selected lens.
        let fitnessAgeSeries = await fitnessAgeSeriesA
        let vitalitySeries = await vitalitySeriesA
        fitnessAgeToday = fitnessAgeSeries.last?.value
        vitalityToday = vitalitySeries.last?.value
        // Last ~month of each slow score, for the tiles' "change this month" line.
        sparks["fitness_age"] = trailingWindow(fitnessAgeSeries.map { ($0.day, $0.value) }, days: 31).map(\.value)
        sparks["vitality"] = trailingWindow(vitalitySeries.map { ($0.day, $0.value) }, days: 31).map(\.value)
        // Hydration card (opt-in): today's stored total + the sex/Strain goal. Only loaded when the
        // feature is on, so a disabled feature does zero work and the card stays hidden.
        await reloadHydration()
        if let store = await repo.storeHandle() {
            let farFuture = Int(Date.distantFuture.timeIntervalSince1970)
            xiaomiSleeps = ((try? await store.sleepSessions(deviceId: "xiaomi-band", from: 0, to: farFuture, limit: 4000))?.count) ?? 0
        }
        // #849: snapshot everything just computed onto the long-lived `repo`, keyed by the seq we loaded for,
        // so a later re-mount with unchanged data restores it in-memory instead of re-running this pass.
        // Note the Sleep-tile spark (`sparks["sleep_performance"]`) is written by loadDayScoped, which always
        // runs after a restore, so it is intentionally NOT part of this history-wide snapshot.
        // Exclude the day-scoped Sleep-tile spark from the snapshot: loadDayScoped owns it and rewrites it for
        // the selected day on every pass, so caching it here (then merging it back on a same-seq day-switch)
        // would clobber the new day's value with a stale one. Every other spark key is history-wide.
        var historyWideSparks = sparks
        historyWideSparks["sleep_performance"] = nil
        repo.todayHistoryWideCache = TodayHistoryWideCache(
            sparks: historyWideSparks,
            stepsEstByDay: stepsEstByDay,
            workouts: workouts,
            appleDays: appleDays,
            xiaomiDays: xiaomiDays,
            xiaomiSleeps: xiaomiSleeps,
            stressToday: stressToday,
            stressStored: stressStored,
            stressHistoryAvailable: stressHistoryAvailable,
            fitnessAgeToday: fitnessAgeToday,
            vitalityToday: vitalityToday
        )
    }

    /// #849: restore the history-wide outputs from a same-seq cache on a re-mount, so the dashboard repaints
    /// from memory without re-running the heavy reload (which is the lag returning to Today after an import).
    /// `sparks` is MERGED, not replaced: loadDayScoped writes `sparks["sleep_performance"]` (the Sleep-tile
    /// spark) and runs before this in the same pass, so overwriting the whole dict would drop that day-scoped
    /// entry. Every other history-wide spark key is restored.
    private func restoreHistoryWide(_ c: TodayHistoryWideCache) {
        sparks.merge(c.sparks) { _, cached in cached }
        stepsEstByDay = c.stepsEstByDay
        workouts = c.workouts
        appleDays = c.appleDays
        xiaomiDays = c.xiaomiDays
        xiaomiSleeps = c.xiaomiSleeps
        stressToday = c.stressToday
        stressStored = c.stressStored
        stressHistoryAvailable = c.stressHistoryAvailable
        fitnessAgeToday = c.fitnessAgeToday
        vitalityToday = c.vitalityToday
        // Hydration is deliberately NOT part of the snapshot (#989): logging a drink never bumps
        // refreshSeq, so a restored total could be stale. It is re-read live instead (see loadAll).
    }

    /// #989: today's hydration total + goal, re-read wherever staleness could show: the history-wide load,
    /// the same-seq cache restore, a hydration mutation (`repo.hydrationSeq`), and the feature toggle.
    /// One metricSeries row + a UserDefaults read, cheap enough to run on every pass.
    private func reloadHydration() async {
        if hydrationEnabled {
            hydrationTotalML = await repo.hydrationTotal(day: Repository.localDayKey(Date()))
            hydrationGoalML = repo.hydrationGoalML(profileSex: profile.sex)
        } else {
            hydrationTotalML = nil
            hydrationGoalML = nil
        }
        refreshScreenSnapshot()
    }

    /// #932: restore the day-scoped outputs from a same-(seq, day) cache on a re-mount, so the selected day
    /// repaints from memory without re-running the heavy HR reads. The Sleep-tile spark is restored here
    /// (this pass owns `sparks["sleep_performance"]`, see loadDayScoped) BEFORE any history-wide restore
    /// merges the other keys around it, same ordering as a genuine load. The zoom is NOT cached (it is the
    /// user's transient gesture state): it is re-clamped against the restored axis exactly like a genuine
    /// load, which on the fresh-mount hit path is the nil → nil no-op (a re-mount resets `@State`).
    private func restoreDayScoped(_ c: TodayDayScopedCache, loadKey: String) {
        sparks["sleep_performance"] = c.restSpark
        restScore = c.restScore
        restScoreLoadKey = loadKey
        displayedSleepScorePoint = c.displayedSleepScorePoint
        provenanceByMetric = c.provenanceByMetric
        hrPoints = c.hrPoints
        stepActivityClassToday = c.stepActivityClassToday
        hrZoomDomain = Self.reclampHrZoom(hrZoomDomain, oldAxis: hrAxis, newAxis: c.hrAxis)
        hrAxis = c.hrAxis
        sleepToday = c.sleepToday
    }

    /// The reads that follow `selectedDayOffset`: the selected day's Sleep score + provenance, its HR
    /// window + axis, the overlapping sleep band, today's in-progress Strain, and the one-shot auto-land.
    /// A handful of queries, so this ALWAYS runs on a refresh / day-switch / tab-return, the screen stays
    /// responsive even while the heavy history-wide set is deferred during a backfill (#755). The Sleep tile
    /// sparkline (`sparks["sleep_performance"]`) is derived from the SAME `restSeries` read here so the
    /// tile's number and its mini-graph stay consistent and day-fresh. Byte-identical to the old inline
    /// values; only the read's location moved.
    ///
    /// #860 item 1: the launch "land on the most recent data day" (#605/#739) is RETIRED. A fresh launch now
    /// always shows today (offset 0, decided by `launchDayOffset` on the plain `@State selectedDayOffset`),
    /// so a calibrating user whose newest data is days back is no longer stranded on that old day after an
    /// app update. This pass therefore no longer mutates `selectedDayOffset`. It returns `false` only when a
    /// replacement load made its captured identity obsolete before any state could be published.
    ///
    /// #932: how long a TODAY snapshot may be served before a re-mount pays a genuine reload. Live banking
    /// does not bump `refreshSeq` (see the fast-path comment below), so this bounds the staleness of the
    /// restored HR curve / live Strain against the 1Hz stream. Rapid sidebar switching (the measured #932
    /// hitch) sits comfortably inside it, and even a genuine load runs up to ~30s behind live anyway (the
    /// Collector flush cadence), so two minutes of cache is the same order of freshness the screen had.
    private static let todayCacheMaxAge: TimeInterval = 120

    private func loadDayScoped() async -> Bool {
        // #932: same-state re-mount → restore the prior day-scoped snapshot (no store queries). The exact
        // twin of the #849 history-wide short-circuit in loadAll, for the reads that follow the SELECTED
        // day: on a big library the day's hrBuckets + hrSamples reads cover 170k+ HR rows, and macOS
        // cold-mounts this screen on every sidebar switch, so re-running them for byte-identical data is
        // the measured #849/#932 frame degradation. The key pairs the seq with the VIEWED day's key, so
        // swiping to another day misses (another day's snapshot is never served) and a day rollover misses
        // even at an unchanged seq. FRESHNESS, stated honestly: continuous live banking does NOT bump
        // `refreshSeq` (Collector flushes insert hrSample rows without a refresh(), and refresh() diffs
        // only the day-level merged caches, never raw rows), so a TODAY snapshot goes quietly stale against
        // the live stream. Today hits are therefore AGE-GATED (`todayCacheMaxAge`): rapid sidebar switching,
        // the measured #932 pain, stays cached, while an older re-mount pays one genuine reload. A navigated
        // PAST day is immutable at a given seq, so past-day hits carry no age limit. On a today hit the
        // restored axis end is also re-extended to the current now (the cached end is the PREVIOUS load's
        // now), the reclamp's designed same-day end-extension, so the in-progress framing stays honest
        // without a query. Both key halves are captured HERE, before any await, so the snapshot at the tail
        // is keyed by the state this pass actually loaded for.
        let loadSeq = repo.refreshSeq
        let loadDayKey = selectedDayKey
        let loadRestScoreKey = restScorePresentationKey
        let loadSelectedDayOffset = selectedDayOffset
        let loadUsesCurrentDayResolution = usesCurrentDayResolution
        let loadSelectedLogicalDay = selectedLogicalDay
        if notificationSelectedDayKey == nil, repo.todayDayScopedLoadedSeq == loadSeq,
           repo.todayDayScopedLoadedDayKey == loadDayKey,
           let cached = repo.todayDayScopedCache,
           !loadUsesCurrentDayResolution || Date().timeIntervalSince(cached.bankedAt) < Self.todayCacheMaxAge {
            guard Self.shouldCommitDayScopedLoad(
                loadSeq: loadSeq,
                currentSeq: repo.refreshSeq,
                loadDayKey: loadDayKey,
                currentDayKey: selectedDayKey,
                loadRestScoreKey: loadRestScoreKey,
                currentRestScoreKey: restScorePresentationKey,
                isCancelled: Task.isCancelled
            ) else { return false }
            restoreDayScoped(cached, loadKey: loadRestScoreKey)
            if loadUsesCurrentDayResolution, let axis = hrAxis {
                let nowEnd = Date()
                if nowEnd > axis.upperBound {
                    let extended = axis.lowerBound ... nowEnd
                    hrZoomDomain = Self.reclampHrZoom(hrZoomDomain, oldAxis: axis, newAxis: extended)
                    hrAxis = extended
                }
            }
            return true
        }
        #if DEBUG
        // v7.7.2 regression guard: count only genuine day-scoped loads (the cache restore above returned
        // BEFORE this and must not increment it), so a test can assert one fire per (seq, day).
        repo.loadFireCounts["todayDayScoped", default: 0] += 1
        #endif

        // Capture the canonical auxiliary model once. Today, Sleep, and Trends must not select production
        // Sleep precedence through separate async queries that can observe different WAL generations.
        let canonical = repo.canonicalHealth
        async let recoveryResolvedA = repo.resolvedSeries(key: "recovery", source: Repository.whoopSource)

        // Sleep SCORE for the logical day. The captured canonical model applies imported, V2, and legacy
        // precedence once for every surface in this generation.
        let restSeries = canonical.sleepSeries(from: "0000-01-01", through: "9999-12-31")
            .map { (day: $0.day, value: $0.value) }
        let restByDay = Dictionary(restSeries.map { ($0.day, $0.value) }, uniquingKeysWith: { _, last in last })
        // The Sleep TILE's sparkline (#614 follow-up). The tile's number is `restScore` (the Sleep composite,
        // 0–100) but its mini-graph used to plot raw sleep MINUTES (`sparks["sleep_total_min"]`), so the
        // trend didn't track the score it sat under. Plot the SAME merged `sleep_performance` 0–100 series
        // the score reads instead, windowed to the trailing 14 calendar days like every other spark.
        let restSparkLocal = trailingWindow(restSeries, days: 14).map { $0.value }
        // The selected day's Sleep, falling back to the series tail only when today itself is selected (a
        // navigated past day with no Sleep row shows ", " rather than borrowing the newest value) AND that
        // tail night is still fresh. #977: a live 5.0 whose sleep never scores used to pin Sleep to the
        // weeks-old series tail forever; gate the tail-fallback on freshness so a stale tail falls through
        // to the No-Data state instead of freezing.
        let restScoreLocal = Self.freshRestScore(
            todayValue: restByDay[loadDayKey], lastDay: restSeries.last?.day,
            lastValue: restSeries.last?.value, isTodaySelected: loadUsesCurrentDayResolution,
            todayKey: loadDayKey)

        // Component 4, resolve the REAL per-day merge winner for the selected day's derived scores. The
        // cross-source resolver applies the SAME imported-WHOOP > NOOP-computed > Apple-Health precedence
        // the dashboard merge uses, returning the source that actually supplied each day's value, so the
        // provenance badge reflects the truth (computed vs imported), never a blanket "on-device". Keyed by
        // metric so the Charge ring and Sleep tile each badge their own winner.
        var provenance: [String: String] = [:]
        let recoveryResolved = await recoveryResolvedA
        if let win = recoveryResolved.points.last(where: { $0.day == loadDayKey })?.source {
            provenance["recovery"] = win
        }
        let canonicalSleepPoint = canonical.sleepScore(day: loadDayKey)
        if let win = canonicalSleepPoint?.sourceId {
            provenance["sleep_performance"] = win
        }
        let sleepSourcePointLocal = canonicalSleepPoint.map {
            SleepScorePoint(
                day: $0.day,
                value: $0.value,
                source: $0.isImported ? .whoopImport : .noopMeasured,
                modelVersion: $0.modelVersion
            )
        }

        // HR trend for the SELECTED day, 5-minute bucket means from that logical day's local midnight.
        // For today the window runs to now (an in-progress curve); for a navigated past day it runs the
        // full 24h to the next midnight. The logical day rolls at 04:00 (Repository.logicalDayStart), so
        // in the small hours after midnight today still starts at yesterday's midnight rather than
        // blanking to an empty new-calendar-day axis (#144).
        let dayStart = Calendar.current.startOfDay(for: loadSelectedLogicalDay)
        let windowStart = Int(dayStart.timeIntervalSince1970)
        let windowEnd: Int = loadUsesCurrentDayResolution
            ? Int(Date().timeIntervalSince1970)
            : Int((Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart).timeIntervalSince1970)
        let hrPointsLocal = await repo.hrBuckets(from: windowStart, to: windowEnd, bucketSeconds: 300)
            .map { TrendPoint(date: Date(timeIntervalSince1970: TimeInterval($0.ts)), value: $0.bpm) }

        // #316 / @63, the selected day's representative activity class for the Steps tile icon. Reads the
        // day's step samples (now carrying `activityClass` after the v19 column) and takes the LAST non-nil
        // class in the window as "what the wrist was doing most recently today". Reads the active strap +
        // canonical UNION (like the HR curve / Strain above): a re-added strap banks its live step samples
        // under its OWN fresh id, so a read pinned to the canonical "my-whoop" would drop the icon for a
        // re-added strap (the #904/#908 family). nil (no classed sample) hides the icon.
        let stepClassLocal = await repo.stepActivityClassLatest(from: windowStart, to: windowEnd)

        // Resolve the main sleep before live Strain so both Today's continuation and the historical
        // engine start the physiological day at the same tracked-night boundary. This is also reused by
        // the chart's sleep band below; one query, one canonical context.
        let sleepTodayLocal = await repo.allSleepSessions(days: loadSelectedDayOffset + 2)
            .filter { $0.endTs > windowStart && $0.startTs < windowEnd }
            .max(by: { ($0.endTs - $0.startTs) < ($1.endTs - $1.startTs) })

        // #860 item 1: the launch auto-land (#605/#739 "snap to the most recent data day when today is
        // empty") is RETIRED here. A fresh launch lands on today via `launchDayOffset` against the plain
        // `@State selectedDayOffset` (which re-inits to 0 every process), so a calibrating user whose newest
        // banked day is days back opens on TODAY, not on that old day. In-session day memory (#739/#614) is
        // untouched: a tab-away + return keeps the navigated offset because this pass no longer rewrites it.

        // Pin the chart axis to the loaded window, today midnight→now, a past day the full 24h, so
        // a gap (e.g. a morning the strap wasn't banking) shows as empty space, not a late start.
        let newAxis = Date(timeIntervalSince1970: TimeInterval(windowStart))
            ... Date(timeIntervalSince1970: TimeInterval(windowEnd))
        // #829 - keep the HR zoom VALID across reloads. The window changes on a day step (a whole new day)
        // and, on today, each refresh nudges the end to a fresh `now`. A day step clears the zoom so the new
        // day opens at full scale; a same-day end-extension keeps the user's zoom but RE-CLAMPS it into the
        // grown bounds (preserving its span) so a live sync never yanks them out of their zoom yet the window
        // can never sit outside the day. `panned(deltaSeconds: 0)` is the pure re-clamp.
        // Sleep session overlapping the window. Uses `allSleepSessions` (BOTH the imported and the
        // on-device COMPUTED source), a Bluetooth-only user's sleep lives under the computed source,
        // so the imported-only `sleepSessions` returns nothing. Keep blocks that actually overlap the
        // displayed window, then pick the LONGEST, the main night, not an afternoon nap. Drives the
        // HR sleep band + the recovery marker's wake anchor.
        // #932: snapshot everything just computed onto the long-lived `repo`, keyed by the (seq, day) this
        // pass loaded FOR (both captured at entry), so a later re-mount with the same (seq, day) restores it
        // in-memory instead of re-running the heavy reads. Skip the store when the pass was overtaken
        // mid-await: a day swipe moves `selectedDayKey` (and `.task(id:)` cancels this pass) while the body
        // runs to completion, so its outputs can straddle two days; caching that mix under the ENTRY key
        // would serve it again later. The re-fired pass for the new key reloads + snapshots genuinely, so
        // skipping here costs nothing but a cache miss. The snapshot is built from the LOCALS captured at
        // each computation point, never from `@State` at tail time. Do not publish ANY state before the
        // identity check: a cancelled sibling pass can finish after its replacement and must not repaint the
        // new day, even briefly.
        guard Self.shouldCommitDayScopedLoad(
            loadSeq: loadSeq,
            currentSeq: repo.refreshSeq,
            loadDayKey: loadDayKey,
            currentDayKey: selectedDayKey,
            loadRestScoreKey: loadRestScoreKey,
            currentRestScoreKey: restScorePresentationKey,
            isCancelled: Task.isCancelled
        ) else { return false }
        sparks["sleep_performance"] = restSparkLocal
        restScore = restScoreLocal
        restScoreLoadKey = loadRestScoreKey
        provenanceByMetric = provenance
        displayedSleepScorePoint = sleepSourcePointLocal
        hrPoints = hrPointsLocal
        stepActivityClassToday = stepClassLocal
        hrZoomDomain = Self.reclampHrZoom(hrZoomDomain, oldAxis: hrAxis, newAxis: newAxis)
        hrAxis = newAxis
        sleepToday = sleepTodayLocal
        if notificationSelectedDayKey == nil {
        repo.todayDayScopedCache = TodayDayScopedCache(
            restSpark: restSparkLocal,
            restScore: restScoreLocal,
            displayedSleepScorePoint: sleepSourcePointLocal,
            provenanceByMetric: provenance,
            hrPoints: hrPointsLocal,
            stepActivityClassToday: stepClassLocal,
            hrAxis: newAxis,
            sleepToday: sleepTodayLocal,
            bankedAt: Date())
        repo.todayDayScopedLoadedSeq = loadSeq
        repo.todayDayScopedLoadedDayKey = loadDayKey
        }
        return true
    }

    /// Post a single honest `.reading` update to the inbox when a refresh brought in genuinely NEWER
    /// history (a WHOOP import or an overnight backfill that pushed the newest day forward). We compare
    /// the MAX day-key in `repo.days`, not the count (#521): a background recompute rebuilds the window
    /// via delete-then-reinsert, so the count momentarily dips and recovers, but the newest key is
    /// unchanged, so churn never fires this. The very first load (empty baseline) records the key
    /// silently; a navigated past day is ignored; the persisted key means a relaunch over the same
    /// history never re-announces. The count of newly-forward days is real (keys strictly above the
    /// previous max), never fabricated. Links to Trends.
    private func announceNewDaysIfNeeded() {
        guard usesCurrentDayResolution else { return }
        guard let newestKey = repo.days.map(\.day).max() else { return }   // no history yet
        let previousKey = lastAnnouncedDayKey
        defer { lastAnnouncedDayKey = newestKey }
        // No baseline yet → record silently, never announce historical data on first sight.
        guard !previousKey.isEmpty else { return }
        // Only a STRICTLY newer day-key counts as new history (yyyy-MM-dd sorts chronologically).
        guard newestKey > previousKey else { return }
        // Honest count of how many distinct days arrived ABOVE the old watermark.
        let added = Set(repo.days.map(\.day)).filter { $0 > previousKey }.count
        guard added > 0 else { return }
        updateStore.post(UpdateItem(
            kind: .reading,
            title: String(localized: "New data added"),
            message: added == 1 ? String(localized: "1 new day of history landed. Open Trends to see it.")
                                : String(localized: "\(added) new days of history landed. Open Trends to see them."),
            deepLink: NavRouter.Destination.trends.rawValue
        ))
    }

    /// Trailing-window values for a metric, NO fall back to all history. The section is labelled a
    /// current trend ("14-day trend"), so a stale import must not render months-old points as if they
    /// were recent (same spirit as the #23 trailing-window fix). The window is generous enough that a
    /// genuinely sparse-but-recent series still renders, weight uses 90 days, and the Sparkline view
    /// already handles 0/1 points (empty / a single head dot), so no fallback is needed for layout.
    /// `latestString` reads `.last` of this windowed series, so a value older than the window shows
    /// ", " rather than a stale number under a Today tile (#49).
    private func sparkValues(_ key: String, source: String, window: Int) async -> [Double] {
        let all = await repo.series(key: key, source: source)   // full history, asc
        guard !all.isEmpty else { return [] }
        return trailingWindow(all, days: window).map { $0.value }
    }

    /// Keep only points within the trailing `days` CALENDAR days ending TODAY (the phone's local date).
    /// Was anchored to the most-recent point, which on a stale import pinned the window to months-old
    /// data shown as a current trend (issue #23). ISO yyyy-MM-dd compares chronologically.
    private func trailingWindow(_ points: [(day: String, value: Double)], days: Int) -> [(day: String, value: Double)] {
        let cutoffKey = Repository.localDayKey(Calendar.current.date(byAdding: .day, value: -(days - 1), to: Date()) ?? Date())
        return points.filter { $0.day >= cutoffKey }
    }

    /// Latest value of a loaded sparkline series, formatted, for tiles whose hero
    /// can't be read off `appleDailyRows` (e.g. respiratory from apple-health).
    private func latestString(_ key: String, decimals: Int, unit: String = "") -> String {
        guard let last = sparks[key]?.last else { return "—" }
        let n = decimals == 0 ? intString(last) : String(format: "%.\(decimals)f", last)
        return unit.isEmpty ? n : "\(n) \(unit)"
    }

    /// The Weight tile's display string + an honest caption ("from profile" only on the fallback).
    /// Prefers a real Apple-Health reading (today's daily, else the "weight" series' newest point so a
    /// sparse-but-recent value still renders); when neither carries a weight, falls back to the user's
    /// self-reported profile weight instead of ", " (#204). Always formatted through the shared
    /// `UnitFormatter` so the Imperial/Metric toggle reaches this tile. Mirrors Android's `weightTile`.
    private func weightTile(_ appleWeightKg: Double?) -> (value: String, caption: String) {
        if let kg = appleWeightKg ?? sparks["weight"]?.last {
            return (UnitFormatter.massFromKilograms(kg, system: unitSystem), String(localized: "latest"))
        }
        return (UnitFormatter.massFromKilograms(profile.weightKg, system: unitSystem), String(localized: "from profile"))
    }

    // MARK: - Derived text

    /// Greeting word used as the section's trailing label (no lone text block).
    private var greetingWord: String {
        #if DEBUG
        // DEBUG promo harness: pin the greeting to the active frame's wording. No-op otherwise.
        if let f = DemoDayHarness.active { return f.greeting }
        #endif
        let h = Calendar.current.component(.hour, from: Date())
        switch h {
        case ..<12:   return String(localized: "Good morning")
        case 12..<17: return String(localized: "Good afternoon")
        default:      return String(localized: "Good evening")
        }
    }

    private var dateLine: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEEE, d MMMM"
        // The selected day's date when navigated; today's banked-row date (or today) at offset 0.
        if usesCurrentDayResolution, let day = repo.today?.day, let date = Self.dayParser.date(from: day) {
            return f.string(from: date)
        }
        return f.string(from: selectedLogicalDay)
    }

    /// Hero title that names the selected day, "Today's"/"Yesterday's"/"Day's" Synthesis.
    private var synthesisTitle: LocalizedStringKey {
        if notificationSelectedDayKey != nil { return "Synthesis" }
        switch selectedDayOffset {
        case 0:  return "Today’s Synthesis"
        case 1:  return "Yesterday’s Synthesis"
        default: return "Synthesis"
        }
    }

    /// Section overline naming the selected day, "Today"/"Yesterday"/"EEE d MMM".
    private var selectedDayOverline: String {
        if notificationSelectedDayKey != nil { return selectedLogicalDay.formatted(date: .abbreviated, time: .omitted) }
        switch selectedDayOffset {
        case 0:  return String(localized: "Today")
        case 1:  return String(localized: "Yesterday")
        default:
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "EEE d MMM"
            return f.string(from: selectedLogicalDay)
        }
    }

    /// A short recovery state word for the synthesis hero.
    private func synthesisWord(_ score: Double?) -> String {
        guard let s = score else { return String(localized: "No Data") }
        return RecoveryBands.word(for: s)
    }

    /// Plain-English synthesis of recovery + sleep. Whole-phrase variants per (charge band × sleep
    /// state), never a stitched tail fragment, so every combination is one clean catalog key.
    private func synthesisDetail(_ d: DailyMetric?) -> String {
        guard let d, let rec = d.recovery else {
            return String(localized: "No metrics yet. Import your Whoop export or wear the strap to begin.")
        }
        // true = slept 7h+; false = short; nil = no banked duration.
        let sleptWell: Bool? = d.totalSleepMin.map { $0 / 60.0 >= 7 }
        // The same bands as the recovery word and colour beside this line: a "Moderate" never reads "low".
        switch RecoveryBands.band(for: rec) {
        case .low:
            switch sleptWell {
            case true?:  return String(localized: "Recovery is low and sleep was consistent.")
            case false?: return String(localized: "Recovery is low but sleep ran short.")
            case nil:    return String(localized: "Recovery is low.")
            }
        case .medium:
            switch sleptWell {
            case true?:  return String(localized: "Recovery is steady and sleep was consistent.")
            case false?: return String(localized: "Recovery is steady but sleep ran short.")
            case nil:    return String(localized: "Recovery is steady.")
            }
        case .high:
            switch sleptWell {
            case true?:  return String(localized: "Recovery is strong and sleep was consistent.")
            case false?: return String(localized: "Recovery is strong but sleep ran short.")
            case nil:    return String(localized: "Recovery is strong.")
            }
        }
    }

    private func ringSupporting(_ d: DailyMetric?) -> String {
        let hrv = d?.avgHrv.map { String(localized: "\(Int($0.rounded())) ms") } ?? " - ms"
        let rhr = d?.restingHr.map { "\($0)" } ?? "—"
        return String(localized: "HRV \(hrv) · RHR \(rhr)")
    }

    private func sleepValue(_ d: DailyMetric?) -> String {
        guard let m = d?.totalSleepMin else { return "—" }
        return Self.sleepDurationText(minutes: m)
    }

    /// "6h 46m": the Sleep tile's duration text. Heads-Up's "Elsewhere today" reads it from here, so the two
    /// cannot round differently.
    nonisolated static func sleepDurationText(minutes: Double) -> String {
        let h = Int(minutes) / 60, mm = Int(minutes) % 60
        return String(localized: "\(h)h \(mm)m")
    }

    /// The Sleep tile's caption, hours-in-bed for the day, the figure that used to be the tile's
    /// VALUE before #248 moved the Sleep score there. Falls back to the efficiency read-out when no
    /// duration is banked, and to nil so the tile shows no caption line at all when neither exists.
    private func restCaption(_ d: DailyMetric?) -> String? {
        if d?.totalSleepMin != nil { return sleepValue(d) }
        return d?.efficiency.map { String(format: String(localized: "%.0f%% eff"), $0) }
    }

    /// Short "it's coming, not broken" caption for an unscored Strain/Sleep tile on TODAY only. The
    /// call sites only reach here when the score is genuinely absent; this adds the today-only gate so
    /// a navigated PAST day with no score honestly stays a bare ", " (missing data, not mid-calibration).
    /// Mirrors the recoveryCalibration today-only rule the Charge tile uses for its "N of 4" treatment.
    private func buildingHint(_ metric: KeyMetric) -> String? {
        Self.buildingHintCopy(metric, isToday: usesCurrentDayResolution)
    }

    /// The Component-2 "needs the strap" tile caption, the honest no-data state word a Charge/Sleep tile
    /// shows instead of a bare blank when there's no value, no calibration count and nothing to carry.
    /// Matches `MetricTileState.needsStrap.title` verbatim so the tile and the explained note say the same
    /// words, both resolve from the SAME catalog key, so they stay in lockstep in every locale.
    static let needsStrapCaption = String(localized: "Needs the strap")

    /// H10, the honest empty-state caption for a recovery-vital tile (HRV / Resting HR / SpO₂ / Respiratory)
    /// when TODAY has no value yet and there's nothing to carry over. Those vitals are measured overnight, so
    /// "After tonight's sleep" tells the user WHEN the tile fills rather than leaving a bare ", " beside a lone
    /// unit that read as broken. Returns nil off-today (a past day keeps the plain unit, it's missing data the
    /// user can't act on now). Pure copy/gate so it can be unit-tested without a live view. Mirror in Kotlin.
    static func emptyVitalCaption(unit: String, isToday: Bool) -> String? {
        guard isToday else { return nil }
        return String(localized: "After tonight's sleep")
    }

    /// Pure copy/gate behind `buildingHint`, extracted so it can be unit-tested without a live view.
    /// Sleep fills in after a night's sleep; Strain fills in once cardio load is logged. Em-dash-free
    /// house style. Returns nil off-today and for any metric other than Strain/Sleep (#527).
    static func buildingHintCopy(_ metric: KeyMetric, isToday: Bool) -> String? {
        guard isToday else { return nil }
        switch metric {
        case .rest:   return String(localized: "Building, wear it tonight")
        case .effort: return String(localized: "Building, moves as you do")
        default:      return nil
        }
    }

    /// The Calories card for the day on screen: that day's TOTAL energy and its sparkline, from the same function
    /// the Calories page reads (`HealthDailyPick`), so the card and the page it opens always agree.
    private var caloriesCard: HealthDailyPick.CaloriesCard {
        HealthDailyPick.caloriesCard(
            dayKey: selectedDayKey, strap: repo.days, phone: appleDays,
            context: HealthDailyPick.calorieContext(repo: repo))
    }

    private var caloriesText: String {
        caloriesString(caloriesCard)
    }

    private func caloriesString(_ card: HealthDailyPick.CaloriesCard) -> String {
        card.value.map { intString($0) } ?? "—"
    }

    private func workoutDuration(_ w: WorkoutRow) -> String {
        let secs = w.durationS ?? Double(max(w.endTs - w.startTs, 0))
        let mins = Int((secs / 60).rounded())
        if mins >= 60 { return String(localized: "\(mins / 60)h \(mins % 60)m") }
        return String(localized: "\(mins)m")
    }

    /// "d MMM · HH:mm–HH:mm", start-only when the row has no real end (#157). The "· N bpm"
    /// segment was dropped: the StatTile caption is lineLimit(1) and date + range + bpm clips,     /// avg HR remains on the Workouts screen.
    private func workoutCaption(_ w: WorkoutRow) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "d MMM"
        let start = Date(timeIntervalSince1970: TimeInterval(w.startTs))
        let date = f.string(from: start)
        guard w.endTs > w.startTs else { return "\(date) · \(Self.hrTimeFmt.string(from: start))" }
        let end = Date(timeIntervalSince1970: TimeInterval(w.endTs))
        return "\(date) · \(Self.hrTimeFmt.string(from: start))-\(Self.hrTimeFmt.string(from: end))"
    }

    /// Thousands-grouped integer string (steps / calories).
    private func intString(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v)) ?? "\(Int(v.rounded()))"
    }

    // MARK: - Date parsing (yyyy-MM-dd, en_US_POSIX, LOCAL zone)
    //
    // Parses a `DailyMetric.day` key, which is written in the device's LOCAL zone
    // (Repository.dayKeyFormatter sets no zone, the post-#277 local-day bucketing).
    // It MUST parse in that same local zone: parsing a local-day key like "2026-06-14"
    // as UTC yields 00:00Z, which is still June 13 in any negative-UTC zone, so the
    // header subtitle then printed the previous day for everyone west of UTC (#319/#320).
    // Matching dayKeyFormatter (no explicit zone) makes the parse→format round-trip an identity.

    static let dayParser: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Local wall-clock time for the HR trend's x-axis / tooltip, the chart spans one day, so it must
    /// show times, not the day-granularity default ("EEE d MMM"). Also formats the workout-tile caption's
    /// time range (#157). The "jmm" skeleton respects the device's 12-/24-hour setting (#337): "7:10 AM"
    /// where 12-hour is preferred, "19:10" where 24-hour is, instead of forcing one on everyone.
    static var hrTimeFmt: DateFormatter { AppClock.hourMinuteFormatter() }
}

/// `.task(id:)` key combining the data refresh sequence with the selected day so a reload runs on
/// either a data change or a day-navigation change (the HR trend + Sleep score are day-scoped).
struct TodayLoadKey: Equatable {
    let seq: Int
    let offset: Int
    /// This changes at both local midnight and the 04:00 logical-day rollover,
    /// even when Repository's durable rows do not. Keeping it in `.task(id:)`
    /// makes the day-scoped load and its cache key re-evaluate at the boundary.
    let presentationDay: String
}

/// #849: an in-memory snapshot of everything `loadHistoryWide()` computes: the ~40 history-wide reads +
/// the per-workout strap-HR derivation. Held on the long-lived `Repository` (NOT TodayView's `@State`),
/// keyed by the `refreshSeq` it was built at, so a Today RE-MOUNT (TabView/module switch, or an
/// Apple-Health import that recreates the view, both tear down `@State`) can RESTORE these values without
/// re-running the heavy query pass. Restoring is a handful of in-memory assignments; the old code instead
/// re-ran the full history-wide reload on every re-mount, which is the lag #849 reports returning to Today
/// after an import. Built only after a real `loadHistoryWide()`; consumed when the seq still matches.
struct TodayHistoryWideCache {
    let sparks: [String: [Double]]
    let stepsEstByDay: [String: Int]
    let workouts: [WorkoutRow]
    let appleDays: [AppleDaily]
    let xiaomiDays: Int
    let xiaomiSleeps: Int
    let stressToday: Double?
    let stressStored: [(day: String, value: Double)]
    let stressHistoryAvailable: Bool
    let fitnessAgeToday: Double?
    let vitalityToday: Double?
    // Hydration total/goal intentionally absent (#989): mutations don't bump refreshSeq, so a cached
    // value could restore stale. TodayView re-reads hydration live on restore instead.
}

/// #849/#932: an in-memory snapshot of everything `loadDayScoped()` computes for ONE viewed day: the Sleep
/// score + its tile spark, the provenance winners, the selected day's 5-minute HR buckets, the day's step
/// activity class, the pinned chart axis and the overlapping sleep band. Held on the
/// long-lived `Repository` (NOT TodayView's `@State`), keyed by the (`refreshSeq`, viewed-day key) it was
/// built at, so a Today RE-MOUNT with unchanged data (macOS cold-mounts the screen on every sidebar switch)
/// can RESTORE these values without re-running the heavy `hrBuckets`/`hrSamples` reads, 170k+ HR rows/day
/// on a big library, the measured #932 frame degradation. The day key half of the pair is what makes day
/// navigation safe: another day's snapshot can never be served because its key differs. Built only after a
/// real `loadDayScoped()`; consumed when BOTH the seq AND the day key still match (see
/// `Repository.todayDayScopedLoadedSeq` / `todayDayScopedLoadedDayKey`).
struct TodayDayScopedCache {
    let restSpark: [Double]
    let restScore: Double?
    let displayedSleepScorePoint: SleepScorePoint?
    let provenanceByMetric: [String: String]
    let hrPoints: [TrendPoint]
    let stepActivityClassToday: Int?
    let hrAxis: ClosedRange<Date>
    let sleepToday: CachedSleepSession?
    /// When the snapshot was banked. TODAY hits are age-gated on this (`todayCacheMaxAge`): live banking
    /// does not bump `refreshSeq`, so an unbounded today snapshot would drift behind the 1Hz stream.
    let bankedAt: Date
}

// MARK: - Live-observing leaf subviews (scroll-stutter isolation)
//
// TodayView itself does NOT observe `LiveState` (see the @EnvironmentObject note at the top of the
// type). These small leaves each hold their OWN `@EnvironmentObject var live`, so a connected strap's
// ~1 Hz publish re-renders only the affected dot / note / row, never the rings, scene, sparklines,
// HR chart or cards. They render byte-for-byte what the inline code did before the extraction.

/// The compact 36pt recording-status light in the iOS top bar, a colour-coded dot (green recording,
/// amber last-synced, red not recording, accent for experimental 5.0 history). Taps to Devices. Owns
/// the `LiveState` observation so a live-HR tick refreshes only this dot.
private struct RecordingStatusLight: View {
    @EnvironmentObject private var live: LiveState
    let selectedDayOffset: Int
    let onTap: () -> Void

    /// Colour for the light: green recording, amber last-synced, red not recording, accent for
    /// experimental history. Mirrors the prior `TodayView.recordingHue` semantics verbatim.
    private func hue(_ state: RecordingState) -> Color {
        switch state {
        case .recording:           return StrandPalette.statusPositive
        case .lastSynced:          return StrandPalette.statusWarning
        case .notRecording:        return Color(red: 0.98, green: 0.27, blue: 0.23)
        case .liveOnly:            return StrandPalette.statusWarning
        case .historyExperimental: return StrandPalette.accent
        }
    }

    var body: some View {
        // The 36pt chip ALWAYS renders so the top-bar icon row never jumps when you scrub to a past day.
        // A live recording state colours the dot (green / amber / red); a past day (no state) shows a muted
        // dot and the chip is non-actionable, recording status only means something for today.
        let state = TodayView.recordingState(live: live, selectedDayOffset: selectedDayOffset)
        Button(action: onTap) {
            Circle().fill(StrandPalette.surfaceInset)
                .frame(width: 36, height: 36)
                .overlay {
                    MicroStatusDot(
                        color: state.map(hue) ?? StrandPalette.textTertiary.opacity(0.4),
                        isActive: state == .recording
                    )
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(state == nil)
        .accessibilityLabel(state?.accessibilityText ?? String(localized: "Recording status, not shown for a past day"))
    }
}

/// The "Syncing strap history…" note, shown only while a historical offload is running (#77). Owns the
/// `LiveState` observation so the chunk count ticks without re-rendering the rest of Today.
private struct SyncingHistoryNoteIfBackfilling: View {
    @EnvironmentObject private var live: LiveState
    var body: some View {
        if live.backfilling { SyncingHistoryNote(chunks: live.syncChunksThisSession) }
    }
}

/// #755: a zero-size leaf that mirrors `LiveState.backfilling` into a parent `@Binding` so TodayView can
/// read the offload state to defer its heavy reads WITHOUT itself observing LiveState (which would re-flood
/// the whole dashboard `body` on every ~1 Hz live tick, the scroll-stutter the rest of this file avoids).
/// This leaf owns the observation but renders nothing and re-renders only itself; it pushes only the
/// boolean EDGE up (not the per-tick chunk count), and writes the binding from `.onAppear`/`.onChange`
/// (never during its own body evaluation). The parent's @State therefore flips ~twice per offload, not 1 Hz.
private struct BackfillFlagBridge: View {
    @EnvironmentObject private var live: LiveState
    @Binding var flag: Bool
    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onAppear { if flag != live.backfilling { flag = live.backfilling } }
            .onChangeCompat(of: live.backfilling) { now in if flag != now { flag = now } }
    }
}

/// Honest strap-sync outcome row for the Data Sources card (ports the Android Live line, ed6a31d): the
/// stalled-offload error when the last one died, else "History synced N ago". Hidden while an offload
/// runs, the SyncingHistoryNote already says so. The `TimelineView` re-renders the relative label each
/// minute. Owns the `LiveState` observation (scroll-stutter isolation).
private struct StrapSyncRow: View {
    @EnvironmentObject private var live: LiveState
    var body: some View {
        if live.historicalSyncSessionState != .syncing {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let status = HistoricalSyncStatusResolver.resolve(
                    connected: live.connected,
                    liveHeartRateAvailable: live.streamingLiveHR,
                    sessionState: live.historicalSyncSessionState,
                    lastSuccessfulBackfillAt: live.lastSyncedAt,
                    historicalDataFrontierAt: live.historicalDataFrontierAt,
                    lastSyncError: live.lastSyncError,
                    historySyncExperimental: live.historySyncExperimental,
                    chunks: live.syncChunksThisSession,
                    now: context.date.timeIntervalSince1970)
                HStack(alignment: .top, spacing: 10) {
                    SourceBadge("Strap sync",
                                tint: status.isFailure ? StrandPalette.statusWarning
                                    : status.isCurrentSuccess ? StrandPalette.accent
                                    : StrandPalette.textTertiary)
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(status.primary)
                            .font(StrandFont.captionNumber)
                            .foregroundStyle(status.isFailure ? StrandPalette.textPrimary : StrandPalette.textSecondary)
                            .multilineTextAlignment(.trailing)
                            .fixedSize(horizontal: false, vertical: true)
                        if !status.isCurrentSuccess, let saved = status.savedHistory {
                            Text(saved)
                                .font(StrandFont.micro)
                                .foregroundStyle(StrandPalette.textTertiary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                }
            }
        }
    }
}

/// Strap battery row for the Data Sources card (#159), shown ONLY while a strap is connected AND a
/// reading exists, with its own leading divider so the row + divider appear/vanish together (no empty
/// state). Owns the `LiveState` observation (scroll-stutter isolation).
private struct StrapBatteryRow: View {
    @EnvironmentObject private var live: LiveState

    /// Battery tint, same thresholds as the menu-bar stat (MenuBarContent.batteryTone).
    private func tint(_ pct: Double) -> Color {
        switch pct {
        case ..<15: return StrandPalette.statusCritical
        case ..<35: return StrandPalette.statusWarning
        default:    return StrandPalette.statusPositive
        }
    }

    /// Level-banded battery glyph; the bolt variant when the strap reports charging.
    private func symbol(_ pct: Double) -> String {
        if live.charging == true { return "battery.100.bolt" }
        switch pct {
        case ..<13: return "battery.0"
        case ..<38: return "battery.25"
        case ..<63: return "battery.50"
        case ..<88: return "battery.75"
        default:    return "battery.100"
        }
    }

    /// #713: "~X left" runtime from `live.batteryEstimate`. Under 48 hours we show hours so a nearly-flat
    /// strap reads honestly ("~6h left"); at two days or more we round to days ("~9 days left"). nil (no
    /// banked discharge yet, or charging) hides it, so the badge only ever shows an estimate we trust.
    private var estimateText: String? {
        guard live.charging != true, let est = live.batteryEstimate else { return nil }
        let hours = est.hoursRemaining
        guard hours.isFinite, hours > 0 else { return nil }
        if hours < 48 {
            return String(localized: "~\(Int(hours.rounded()))h left")
        }
        let days = Int((hours / 24).rounded())
        return days == 1
            ? String(localized: "~1 day left")
            : String(localized: "~\(days) days left")
    }

    var body: some View {
        if live.connected, let pct = live.batteryPct {
            Divider().overlay(StrandPalette.hairline)
            HStack(spacing: 10) {
                SourceBadge("Strap battery", tint: tint(pct))
                Spacer()
                HStack(spacing: 5) {
                    Image(systemName: symbol(pct))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(tint(pct))
                    Text("\(Int(pct.rounded()))%")
                        .font(StrandFont.captionNumber)
                        .foregroundStyle(StrandPalette.textSecondary)
                    // The runtime estimate sits beside the %, dimmer, only when we have a trusted one.
                    if let estimateText {
                        Text("·")
                            .font(StrandFont.captionNumber)
                            .foregroundStyle(StrandPalette.textTertiary)
                        Text(estimateText)
                            .font(StrandFont.captionNumber)
                            .foregroundStyle(StrandPalette.textTertiary)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Strap battery \(Int(pct.rounded())) percent\(live.charging == true ? ", charging" : "")\(estimateText.map { ", \($0)" } ?? "")")
            }
        }
    }
}

// MARK: - Explainability state models (Components 2 & 3 of the sleep-guidance spec)
//
// "No bare number without a STATE, a REASON, and a NEXT STEP." Each enum carries its own
// verbatim copy from the 2026-06-20 spec so a score/tile never renders a lone blank. These are
// pure value types with pure mappers so they unit-test off the live view, and they mirror 1:1
// with the Kotlin Today lane (com.noop.ui, same case names, same order, same words).

/// COMPONENT 2, the explained state of one score/tile on Today. `scored` carries the real value;
/// the other three NEVER carry a number (the honesty rule, calibrating / needsStrap show no value,
/// carried always stamped with its date). Each non-scored case yields a title, a detail line, and a
/// next step the UI renders instead of a bare blank.
enum MetricTileState: Equatable {
    /// Today's own value exists, the caller renders the number itself; this case is the "all good" gate.
    case scored
    /// Baselines still cold-start: `nightsRemaining` more nights until the score is personal. No number.
    case calibrating(nightsRemaining: Int)
    /// A prior scored day shown pre-tonight (#543 carry-over). `date` is that scored day's own date.
    /// `stale` is true when that day is older than the freshness cap (#779): the carry is still shown so the
    /// recovery side isn't a bare blank, but it's relabelled "Latest sleep" so a weeks-old import is never
    /// passed off as "Last night".
    case carriedLastNight(date: String, stale: Bool)
    /// No data for the period, strap not worn / not connected / not synced. No number.
    case needsStrap

    /// The state's short title. `scored` has no title (the value is the headline) so it returns nil.
    /// Verbatim spec copy; `\(...)` interpolation feeds the dynamic value into the LocalizedStringKey slot.
    var title: LocalizedStringKey? {
        switch self {
        case .scored:                       return nil
        case .calibrating:                  return "Calibrating"
        case .carriedLastNight(let date, let stale):
            // A LocalizedStringKey literal so the extractor catalogues the "Latest sleep · %@" /
            // "Last night · %@" format keys; the rendered English string is unchanged.
            return stale ? "Latest sleep · \(date)" : "Last night · \(date)"
        case .needsStrap:                   return "Needs the strap"
        }
    }

    /// The one-line detail + next step. Verbatim spec copy.
    var detail: LocalizedStringKey? {
        switch self {
        case .scored:
            return nil
        case .calibrating(let n):
            // Whole-phrase singular/plural variants, never a stitched "night(s)" fragment, so each
            // reads as one clean catalog key and still pluralises honestly.
            return n == 1
                ? "Building your baseline. About 1 more night until your scores are personal."
                : "Building your baseline. About \(n) more nights until your scores are personal."
        case .carriedLastNight(_, let stale):
            // A fresh post-rollover carry tells you tonight's score is on its way; a stale carry (an older
            // import, #779) instead explains the number is from that earlier session, not today.
            return stale
                ? "This is your last scored session. Wear the strap overnight for a fresh score."
                : "Tonight's lands after you sleep with the strap on."
        case .needsStrap:
            return "No data for today. Was your strap worn and connected overnight?"
        }
    }

    /// VoiceOver-friendly plain string of title + detail (no markdown interpolation surprises). nil when scored.
    var accessibilityText: String? {
        switch self {
        case .scored:
            return nil
        case .calibrating(let n):
            // Whole-string singular/plural variants, one key each, never a stitched tail fragment.
            return n == 1
                ? String(localized: "Calibrating. Building your baseline. About 1 more night until your scores are personal.")
                : String(localized: "Calibrating. Building your baseline. About \(n) more nights until your scores are personal.")
        case .carriedLastNight(let date, let stale):
            return stale
                ? String(localized: "Latest sleep, \(date). This is your last scored session. Wear the strap overnight for a fresh score.")
                : String(localized: "Last night, \(date). Tonight's lands after you sleep with the strap on.")
        case .needsStrap:
            return String(localized: "Needs the strap. No data for today. Was your strap worn and connected overnight?")
        }
    }

    /// Convenience for the hero, where calibration is already richly explained by the data-confidence
    /// pill + Synthesis card + ring overlay, so the explained note defers to those for that one case.
    var isCalibrating: Bool {
        if case .calibrating = self { return true }
        return false
    }

    /// PURE mapper (unit-testable), the honest precedence behind every Today score/tile state, given
    /// the engine outputs already computed on the view. Mirror EXACTLY in Kotlin (same order of checks):
    ///   1. today's own value exists            → `.scored`
    ///   2. still mid-calibration (today only)  → `.calibrating(nightsRemaining)`
    ///   3. a prior scored day to carry (#543)  → `.carriedLastNight(date, stale)`
    ///   4. nothing banked anywhere             → `.needsStrap`
    /// `nightsRemaining` is clamped to AT LEAST 1 so a boundary count never reads "0 more nights" while
    /// calibration is genuinely still on (the singular/plural rule then reads the clamped value). Mirror
    /// the Kotlin `coerceAtLeast(1)` exactly. `carriedStale` (#779) relabels an out-of-cap carry to
    /// "Latest sleep" so a weeks-old import is never passed off as "Last night".
    static func resolve(hasTodayValue: Bool,
                        calibratingNightsRemaining: Int?,
                        carriedDate: String?,
                        carriedStale: Bool = false) -> MetricTileState {
        if hasTodayValue { return .scored }
        if let remaining = calibratingNightsRemaining { return .calibrating(nightsRemaining: max(1, remaining)) }
        if let date = carriedDate { return .carriedLastNight(date: date, stale: carriedStale) }
        return .needsStrap
    }
}

/// COMPONENT 3, the strap's live recording status, mapped honestly from the BLE connection + last-sync.
/// One clear chip on Today so people know it's working, or know it isn't and why. Mirrors the Kotlin
/// Today lane 1:1 (same cases, same order, same words).
enum RecordingState: Equatable {
    /// Connected and saving data live.
    case recording
    /// Not connected now but synced `minutesAgo` minutes back, reconnect to pull the latest.
    case lastSynced(minutesAgo: Int)
    /// Strap not connected and nothing fresh to fall back on.
    case notRecording
    /// The standard HR characteristic is active, but this connection has not completed its secure link.
    case liveOnly
    /// #580, a connected WHOOP 5/MG streaming live HR fine, but its firmware hands over no history
    /// offload yet. NOT the WHOOP-4 "not recording" failure: the link is live, history sync is just
    /// experimental on 5.0. Surfaced from `LiveState.historySyncExperimental`, overriding the mapper.
    case historyExperimental

    /// The chip's short label. Verbatim spec copy; the dynamic "Xm" goes into the LocalizedStringKey slot.
    var label: LocalizedStringKey {
        switch self {
        case .recording:                 return "Recording"
        case .lastSynced(let mins):      return "Last synced \(mins)m ago"
        case .notRecording:              return "Not recording"
        case .liveOnly:                  return "Live HR only"
        case .historyExperimental:       return "Connected"
        }
    }

    /// The supporting detail line. Verbatim spec copy.
    var detail: LocalizedStringKey {
        switch self {
        case .recording:           return "Your strap is connected and saving data."
        case .lastSynced:          return "Reconnect to pull the latest."
        case .notRecording:        return "Strap not connected. Tap to connect."
        case .liveOnly:            return "History sync waiting for secure link."
        case .historyExperimental: return "History sync is experimental on 5.0."
        }
    }

    /// VoiceOver plain string (label + detail).
    var accessibilityText: String {
        switch self {
        case .recording:
            return String(localized: "Recording. Your strap is connected and saving data.")
        case .lastSynced(let mins):
            return String(localized: "Last synced \(mins) minutes ago. Reconnect to pull the latest.")
        case .notRecording:
            return String(localized: "Not recording. Strap not connected. Tap to connect.")
        case .liveOnly:
            return String(localized: "Live HR only. History sync waiting for secure link.")
        case .historyExperimental:
            return String(localized: "Connected. History sync is experimental on 5.0.")
        }
    }

    /// PURE mapper (unit-testable), `recording` IFF (connected AND a live heart-rate sample is currently
    /// present). A connection with no live HR yet (handshaking, no PPG, strap off the wrist) is honestly
    /// NOT recording. Otherwise, if a last-sync time is known, reads "Last synced Xm ago"; else "Not
    /// recording". `lastSyncedAt` / `now` are unix seconds; the minute count clamps at >= 0 (strap-clock
    /// skew can't read negative) and uses ceil so a 30-second-old sync reads "1m ago" rather than "0m ago".
    /// Mirror EXACTLY in Kotlin.
    static func resolve(connected: Bool,
                        heartRate: Int?,
                        lastSyncedAt: TimeInterval?,
                        now: TimeInterval = Date().timeIntervalSince1970) -> RecordingState {
        if connected && heartRate != nil { return .recording }
        if let at = lastSyncedAt {
            let secs = max(0, now - at)
            let mins = Int((secs / 60).rounded(.up))
            return .lastSynced(minutesAgo: mins)
        }
        return .notRecording
    }
}

// MARK: - Preview

#if DEBUG
#Preview("Control Center") {
    let repo = Repository(deviceId: "preview")
    let cal = Calendar(identifier: .gregorian)
    let today = cal.startOfDay(for: Date())
    var sample: [DailyMetric] = []
    for i in stride(from: 39, through: 0, by: -1) {
        let date = cal.date(byAdding: .day, value: -i, to: today)!
        let day = Repository.dayString(date)
        let phase = Double(i)
        let rec = 48 + 34 * sin(phase / 5.0) + Double((i * 7) % 11)
        let strain = 8 + 7 * abs(sin(phase / 4.0))
        let total = 380 + 70 * sin(phase / 6.0)
        sample.append(DailyMetric(
            day: day, totalSleepMin: total, efficiency: 88 + 6 * sin(phase / 3.0),
            deepMin: 95, remMin: 110, lightMin: total - 200, disturbances: 4,
            restingHr: 50 + (i % 6), avgHrv: 58 + 16 * sin(phase / 4.0),
            recovery: min(max(rec, 8), 99), strain: strain, exerciseCount: i % 3,
            spo2Pct: 96, skinTempDevC: 33.4, respRateBpm: 14.6
        ))
    }
    repo.days = sample
    repo.loaded = true

    return TodayView()
        .environmentObject(repo)
        .frame(width: 920, height: 940)
        .preferredColorScheme(.dark)
}
#endif
