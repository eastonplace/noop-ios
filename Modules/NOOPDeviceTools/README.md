# NOOPDeviceTools

A native iPhone device menu for an existing WHOOP connection. The module creates no central manager, runs no background job, starts no firmware stream, and sends no commands during a check.

## Integration

1. Retain one main-actor `DeviceTools(defaults:)` per wrist manager. Call `bind(client:session:)` before starting the existing client. Forward its events from the existing consumer via `receive(_:)` before filtering unchanged heart rate. Never add a competing iterator to the event stream. Call `stop()` on source teardown.
2. Push `DeviceToolsView(tools:)` in a NavigationStack from Device. The spot check also has a direct `HRVCheckView(tools:)` entry point. The app owns navigation and explicit broadcast actions.
3. Use `backgroundMinutes` for the earliest background history request. The verified client rechecks eligibility in `syncIfDue()`. A manual sync always bypasses cadence. The OS may delay background execution.

## Power policy

The app-wide policy reads and writes the prior `noopPowerSaving`, `noopPowerSavingBatteryPct` and Ryan’s `noopLowRefresh` defaults. Standard background polling is 15 minutes with 30 or 60 available. Saving mode defaults off. It uses a 20% threshold, selectable from 10 to 35 in five-point steps. Only a verified reading for this connection can trigger at least 45 minutes between background polls. Hourly mode applies at any charge when saving is enabled. New connections still attempt initial history. No measured battery-life gain is claimed.

The old `noopPowerSavingPauseHrvDisabled` key is left untouched. There is no separate always-on HRV capture stream in 3.0 to pause independently of live heart rate. The module does not change sampling firmware, claim standard broadcast visibility or provide ECG capture.

## Privacy and limits

- Signal coverage reads saved heart rate, beat intervals and gravity from the active source. It counts complete minutes with at least one stored observation over one, six or 24 hours, includes the longest empty span and lets you select one of twelve intervals. It uses storage chart filters, so flagged suspect timestamps are excluded. A blank minute can mean pending sync, limited sensor support or no recorded value. The view performs three bounded aggregate queries on demand and retains no samples or exports.
- The local log keeps the last 64 categorized events in memory. Clearing it or changing sources drops it. Review before sharing. The share sheet receives only family, cadence, saving mode and fixed connection labels with elapsed seconds. No readings, raw error strings, names, identifiers, absolute timestamps, alarms, taps or frame data are included.
- Checks run for 60 foreground seconds with a monotonic cutoff. One live RR transport owns each check. Source, family, freshness, timing, range and coverage guards reject incomplete windows. Gaps over three seconds break adjacent pairs. At least 30 in-range intervals, 80% in range, 45 seconds of observed span and 45–64 seconds of summed intervals are required. NOOPMetrics applies its own artifact and pair filters for RMSSD. Mean rate uses in-range intervals. No HRV is inferred from BPM alone.
- Only explicit Save commits a dated aggregate under `spot.hrv` in the active source. Saved measurements can be deleted and may appear in full database backups. Spot checks do not add raw records, update daily scores, sync to Apple Health or assess illness. The existing independent sensor ingestion remains active.
- Swift tests use an inert mock transport, generated intervals and disposable stores. Device signal coverage, actual iOS wake scheduling and rendered navigation require separate acceptance.
