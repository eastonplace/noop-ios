# NOOPHealth

Swift 6 Apple Health integration for the active iPhone WHOOP source. The macOS target runs mock tests only. No real HealthKit store is touched by the test suite.

## App integration

- Retain one `HealthBridge(session:onUpdate:)` per active `SourceSession`. Init is inert. Call `await start()` on launch after source selection. Stop before switching sources. Do not construct the bridge for preview, demonstration, or disconnected restored data. Pass the same instance into `HealthSettingsView(session:bridge:)`.
- The main-actor callback fires when the day's projected totals actually change. Schedule scoring there. On foreground call `checkAccess()` to refresh write status without opening a sheet. Also call `await refresh()` on manual sync and `await exportPending()` after publishing new scores.
- Call `await HealthBridge.exportEnabled(for: session, at: record.start)` before saving an eligible, locally recorded workout. Pass the result to `session.record(_:exportToHealth:)`, which stores the workout and retry job atomically. Then call `await exportPending()`. Never enqueue imported workouts.
- The host needs HealthKit, background delivery, and both Health privacy purpose strings. System execution depends on permissions, device unlock and background scheduling. Launch and manual sync also recover pending work.

## Privacy and durability

Nothing is selected initially. The 2.0.4 request-completed flag only offers a shortcut to reselect the previous import types. It proves neither access nor consent for a new export. Permissions are requested only by tapping Apply or Review permissions. iOS does not disclose read authorization. Write status is checked by type. Export opt-in instants are per field and per source in `settings/appleHealth.v3`. Stop syncing clears the selection but leaves previously shared samples in Health.

Read and write selections have distinct identities even when they refer to the same HealthKit type. Existing export settings cannot activate new reads. All additional fields start off. The host Health read purpose text should mention activity, body measurements, vitals, water and caffeine. The existing HealthKit entitlements and two purpose keys suffice.

| Read field | Reduction | Destination |
| --- | --- | --- |
| Steps, active and resting energy | Largest single-source daily total in steps or kcal | Today's projection and optional review |
| Weight | Latest kg in the previous 90 days for today, latest on the selected day for history | Today's projection and optional review |
| Body fat, lean mass, BMI, VO₂ max | Latest %, kg, index or mL/kg/min | Review only |
| Water, caffeine | Largest single-source daily total in mL or mg, with count and latest time | Health review and an optional single-day Journal comparison |
| Resting heart rate, HRV, oxygen, respiratory rate | Daily sample averages in bpm, SDNN ms, %, breaths/min from the source with most valid samples | Review only |
| Heart rate | Daily sample average and peak in bpm from the same source | On demand for the selected day only |

Samples belong to their local start day. Totals may differ from Health's cross-source merging. Ties between equally represented sources favor newer contributions, then the source label. The review shows the bundle and product reported by Health. It excludes NOOP and identified Watch products and accepts iPhone, WHOOP and otherwise untyped manual entries. Source metadata cannot establish the original sensor behind a third-party app. A blank can reflect unavailable data, limited access or an excluded source. Cached results do not establish current authorization.

The scope follows the iOS reads in the fork and Ryan's `StrandiOS/Health/HealthKitBridge.swift`. Unlike Ryan's intake workflow, the observer does not create individual caffeine entries or merge water into the Journal. The rolling view stores only reductions and anchors. No imported vitals enter WHOOP samples, replace scores or feed exports.

Only current aggregate inputs enter `health/<local day>`. The observer updates or clears only its own tagged rows using a conditional write. Existing file imports and untagged totals take precedence. Disabling imports explicitly removes the current observer-owned projection. A disabled bridge leaves restored data alone. Historical inputs and exports already in Health are retained.

The optional 14-day review is off by default. Today is a fresh read. The previous 13 days are read-only, bound to the current source in `health.observed/review`. HealthKit observers run hourly when permitted. Each quantity uses a separate securely archived cursor. Unchanged notifications skip historical day reads. Additions reread only changed fields on touched days. A deletion rechecks the affected field over the bounded window because removed samples lack reliable day context. Changing type selection, time zone, anchor horizon or manually tapping Sync now rebuilds the review. Disabling review clears this cache. A review persists aggregates and cursor bytes together only on success. For observed fields the query caps are 4,096 samples per field and day read (or latest-weight lookup), and 64 anchored pages of 512 changes per field. Excessive or interrupted scans leave the previous checkpoint intact. Pulse is excluded from these observers. The explicit day reader reduces up to 192 pages of 512 qualifying time-window samples with one page in memory at a time and rejects an incomplete scan. It cannot request a past day without the history choice.

Writes use sync identifiers derived from a hashed source ID and the sample's time or workout UUID. Unchanged signals skip writes through small receipts in `health.sent`. Partial batches retry with the same version. The most recent two days are rechecked for delayed strap data, expanding up to 14 days after a gap. New data only, after each selection's start. HR uses complete minutes and one transport per minute. Sleep and waking vitals require a current NOOP 3 summary. HRV is five-minute sample SDNN from a continuous beat interval window before wake, never a renamed RMSSD value. Insufficient evidence yields no sample. An edit revision triggers a 14-day check of eligible overnight summaries. An unchanged set of sample identifiers can be updated by sync version. A moved or removed night whose identifiers no longer match is held for review to avoid duplicates. Settings exposes the affected dates and measurements. No automatic cleanup of Health records occurs. Local workout jobs are checked again before delivery and between route segments.

A workout retry looks up NOOP's own sync identifier, then individually checks segmented GPS routes. Each pause or broken GPS segment stays separate. Route permission, workout energy and distance are independent choices. Missing permissions or failed writes leave `health.export/<UUID>` available for retry. Opting back in never releases older queued workouts. Source generation and stored preferences are checked before native saves and local acknowledgements. A write already submitted to HealthKit cannot be recalled on source change.

## Read-only workout review

Review shared workouts uses the pre-existing permission for NOOP's own workout lookups. It inspects the last 14 local days since workout opt-in, filtering by NOOP source and the selected WHOOP's exact sync prefix. It compares up to 256 own Health entries with up to 512 local workout headers. It flags missing local matches, duplicated identifiers and changed times. Times within one second match. The screen never reads routes, requests new access, alters local workouts, writes to Health, or deletes entries. A stored workout with different times or a duplicate ID blocks route retry. A missing local match does not establish a deletion. Pre-3.0 exports, routes, calories and unreturned Health records are outside this review.

## Verification

Run `swift test -j 2` for synthetic sessions against a temporary SQLite store. Build iPhone code with `swift build -j 2 --triple arm64-apple-ios17.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -Xswiftc -warnings-as-errors`. The native permission sheet, actual Health database acceptance, background delivery, and live route rendering still require an authorized iPhone check.


## Compare a day in Journal

Choose water or caffeine under Apple Health and tap Apply. In Journal, open Hydration or Caffeine and tap Compare with Apple Health. A fresh query reads only the chosen field for that local day. Yesterday and earlier days require the separate 14-day review setting. The result shows the largest eligible source total, its attribution and latest contribution. A denied or empty read has no amount. An error never falls back to an older value.

The app injects the comparison through `journalHealthComparison`. The callback verifies the active session, saved grant and library before and after the read. It cannot prompt, write Health data, merge Journal entries or affect the caffeine estimate. The displayed result clears when the app becomes inactive. An aggregate cannot reliably identify which individual drinks were also logged manually, so Journal does not add it to an existing log.
