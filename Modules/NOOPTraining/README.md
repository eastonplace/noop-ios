# NOOPTraining

A Swift 6 workout engine and iOS 17 SwiftUI tab. The host owns one TrainingModel for each active source. Configure it with source-bound closures before calling restore, attach trainingSession(model:) to the app shell and embed TrainView(model:date:onDateChange:onCoach:onBreathe:onChooseDate:) in the Train tab. Reset on disconnect from the source. The model accepts timestamped WHOOP samples and identified commands. It publishes Live Activity state, planned workouts and cue events. iOS controls background delivery and location authorization.

## Storage

- The active session, timeline, paged GPS blocks and workout records have separate keys. Records are loaded on demand. The host must serialize writes per source, reject stale tokens and upsert completions by workout UUID. A retry may deliver the same completion twice if the app is interrupted.
- The host enriches new records with scoring results. Legacy imports preserve recorded scores. Existing Lift routines, sets and schedules are decoded from the read-only 2.0.4 snapshot. The [offline exercise index](Sources/NOOPTraining/Resources/library.json) preserves the stable exercise identifiers used by earlier plans.
- Distances and load use metres and kilograms internally. Pauses break the GPS line and heart rate integration. No interpolated heartbeats are generated during sensor gaps.

Run `swift test -j 2` here for deterministic synthetic tests. Build the package for a generic iOS Simulator to check the SwiftUI and Core Location paths. Runtime background delivery, live strap and GPS accuracy require device testing.

## Exercise sources

The catalog and 1,324 exercise photographs came from Easton’s `eastonplace-ai/lift` at revision `2a5eba88e8bd4bb3daefafde26b60c8ffd04fa44` on September 24, 2026. They reached 3.0 through the [2.0.4 Lift integration](https://github.com/eastonplace/noop-ios/blob/7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf/Packages/ReceiptLiftFeature/PROVENANCE.md). Exercise detail and selection use the photographs. Plans and routines use the app’s activity drawings.

## Exchange and history

Use loadRecorded to load external GPS and heart-rate attachments on demand. Call refreshHistory after external imports while idle. The Coach integration uses reviewed exercise IDs from the local library. Train and Lift accept CSV and, when the host injects WorkbookZIP.xmlFiles, XLSX plans. The importer previews all rows before adding routines and never creates workout history. Spreadsheet import rejects invalid sets, conflicting units, formulas and unsupported XML. Existing plans are never replaced.

Workout detail can prepare GPX and FIT data in memory. Only explicit sharing passes these bytes to iOS. Files contain precise positions and times, altitude when available, and heart rates observed during the corresponding second. Distances and timer time do not bridge paused route segments. Source notes and custom titles stay private.

The synthetic history test compares 96 windows over 10,000 receipts, checks identical IDs in order, and prints elapsed time for a full linear scan and two bounds searches. This measures a single lookup implementation on the host. It cannot establish launch, battery, CPU or device-wide gains.

## Past workouts

reviewCandidate(sport:start:end:) returns false if the source is unavailable, a workout or presentation is active, or the dates or proposed sport are invalid. A successful call presents an editable form. Cancel writes nothing. The host manages suggestion discovery, duplicate suppression and dismissals.

openDetail(_:) supports native and past imported entries. Imported and legacy histories remain read-only. Only a native receipt can be deleted, and only after confirmation when the optional remove callback is installed. The host must delete that workout, apply all provided training blob changes (including nil deletions) and clear pending export or notification jobs in one transaction. It must then refresh the current source. Apple Health and previously shared copies are independent.

Shortcuts may call openSetup(lift:) for a review-only start. An existing session or presentation blocks the request. Lift requires a routine or at least one exercise and a separate Start tap. A caller handling an explicit route share may fetch the identified TrainingRecord with record(_:) and pass it to TrainingRouteExport.

## Live feedback and controls

The host supplies a profile before recording. The NOOPMetrics heart-rate meter keeps the original profile and observed effort through checkpoint restores. Pauses, process restarts and sensor gaps beyond eight seconds break integration. Live strain reflects heart-rate data only. The optional analyze callback supplies post-workout heart rate recovery for detail and pull-to-refresh. Historical scores stay unchanged.

Use perform(_:sessionID:expected:) with the current TrainingLive.controlToken for external controls. It verifies the session and phase and checkpoints before publishing. Control tokens rotate on edits, pause, resume and rest changes. The host issues feedback via onCue. The training screen keeps the display awake only if enabled while visible, active and running.

openIntervals() presents a standalone timer with explicit start. This timer uses elapsed wall time while suspended and skips missed feedback. It closes without logging or persisting a workout. To track the same plan with a resumable recording, choose Record as a HIIT workout before starting.

TrainingSet.imported validates third-party exercise rows and uses exact unambiguous catalog matches or stable namespaced identifiers. Pass isLift on external history rows so the progress index can pull set data once from loadRecorded, keeping the complete workout in its original source.

## Interrupted workouts from 2.0

Receipt Lift state is already source-bound. The global 2.0 endurance metadata carries no device ID, so it cannot safely resume. Only pass allowLegacyWorkoutReview on an eligible original upgrade. The app can then offer a recent, non-overlapping time window and its matching pause ledger. The user must confirm ownership and review the times. The original metadata, route and heart-rate journal are left alone. The host must suppress Health export for reviewedLegacyWorkout records. The new workout gets its own ID. The host skips sensor scoring and export for these reviewed time windows.

## Hot paths and recovery

Only explicit workout changes invalidate the entry fields and minimized timer. Independent readouts observe the sample stream at most once per heart-rate second, while the meter processes every accepted pulse. GPS can also refresh the live display. Background and flush calls share the queued checkpoint. A draft left untouched for over a day opens paused for review using the last observed set, heart rate, GPS fix or prior pause. Original 2.0 data remains untouched.

The StreamTests synthetic burst replays 7,200 readings over 900 sensor seconds without wall-clock sleeps. It verifies all readings survive, 900 host publications, zero editor invalidations, a single coalesced background checkpoint and correct recovery after a pause. A normal long workout still checkpoints periodically. This test does not measure battery or physical sensor delivery.

## Launch and recovery

The app calls `await model.prepareForLaunch()` once per bound source. A current draft or an active legacy Lift requires a complete restore before returning. Idle installs may return while `restoring` is true. The Train tab waits for the complete validated timeline, while Today can display. Call `await model.restore()` to join a pending load. That method returns immediately when ready and explicitly retries if the previous attempt failed. Check `isReady` and the source token before acting on plans or changing sources. Use `if model.restoring` before awaiting when automatic retries would be inappropriate. Source reset cancels the pending restore and drops its queued navigation.

The existing draft, page and index formats stay unchanged. Migration writes the timeline marker last and never republishes legacy results. If an active draft lacks its timeline and cannot be attributed to the legacy migration, Train fails closed and preserves the draft.

Run `bash Benchmarks/launch.sh` on macOS. It extracts Training and Metrics from `97542191` into a temporary directory and runs the same optimized host test with the frozen and current Training source. The fixture uses 10,000 synthetic totals in memory, no Lift blob and no active workout. Both variants validate the newest ID, record count, oldest detail and exactly 81 writes during migration with none added by reopening. The following medians are one local run of five measured trials per variant after one warmup, in milliseconds.

| Work | Before host wait | After host wait | Before full load | After full load | Before CPU | After CPU |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| First migration | 144.93 | 0.045 | 144.93 | 136.77 | 144.43 | 136.71 |
| Existing timeline | 51.94 | 0.044 | 51.94 | 49.95 | 51.83 | 49.96 |

The host wait measures when Training lets the caller continue. Most of the gain comes from moving work off the launch path. The full load still runs. These timings exclude SQLite, live devices, active draft recovery, app startup and UI rendering. Shared host activity can affect CPU time.
