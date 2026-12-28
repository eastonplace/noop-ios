# NOOP 3.0 qualification

Build 259 targets iPhone. The last public fork baseline is 2.0.4 build 256 at `7130e770`. The upstream comparison uses RyanBR `2a1de760`. See [current coverage and limits](Current-parity.md), [the design rationale](Interaction-design.md) and [the prior-baseline transition](../../Tools/ci/Module-transition.md).

## Repeatable local checks

Work in a disposable checkout with synthetic data, on an iPhone simulator separate from any interactive review. Compare the same day, locale, simulator and OS, with no concurrent builds during timings. Capture the exact Git commit and a clean status first.

```sh
git status --porcelain
git rev-parse HEAD
python3 -B Tools/qa/test_v3_bridge.py
python3 -B -m unittest discover -s Tools/qa -p 'test_ci_*.py'
python3 -B -m unittest discover -s Verification/Tools
python3 -B -m unittest discover -s Verification/FrameProbe
python3 -B Tools/qa/verify_v3.py sources
export NOOP_SIMULATOR_UDID='<disposable iPhone simulator UUID>'
bash Tools/qa/run_integration_verification.sh '<fresh output folder>'
```

The integration run validates source contracts, privacy and release metadata, runs all 13 packages with compiler warnings as errors, builds the unsigned generic iOS Release target, then checks exact native and UI test identities against the planned inventory. Any failed, unplanned, missing or skipped case requires investigation. A simulator cannot prove signing or radio behavior.

## Same-history measurements

1. Use a separate checkout of 2.0.4. For this simulator comparison, enable the debug-guarded synthetic shell in an optimized Release build. Launch with `--noop-coach-shell-qa --demo-seed --noop-qa-preserve-preferences --demo-tab today` in US English. Wait for the sample history, then close the app. Use the synthetic library only.
2. Run `Verification/Tools/seed-reference.sh "$NOOP_SIMULATOR_UDID"` once. It refuses to replace a prior reference. Keep the original and the copy in the same simulator container while switching installed builds. The new app uses `--noop-qa --reference-store --demo-tab today`. Compare the displayed scores and day. A seed varies by date. Read the expected Recovery from the script output before installing the candidate. On December 27 it was 58%, on December 28 it was 56%. Both are rounded from the original daily row.
3. Run `swift run --package-path Verification/Replay204 Replay204 /path/to/synthetic/whoop.sqlite` from the repository root against the pristine demo snapshot. It works on a new private copy. Read the original WHOOP workout identities directly from SQLite, compare each start, end, sport and origin, check all scores, perform one synthetic sleep edit, reopen, check the edit and stored scores and compare the source bytes. [Candidate.5](../../Modules/NOOPMetrics/Verification/SLEEP.md) also covers long nights, edits without complete stages and travel.
4. Generate the separate test project in `Verification/Lab` using XcodeGen. Keep that test runner the same for both builds. Pass the same Xcode build setting printed in step 2 to both commands, for example `NOOP_REFERENCE_RECOVERY=56` for December 28. Install each Release app in turn. Run the corresponding methods in [Journeys.swift](../../Verification/Lab/Measurements/Journeys.swift). Response measures nine trips between Trends, Sleep and Today, including XCTest tap and title verification. Launch measures seven launches to the first responsive frame. RoundTrip uses wait-based checks and must be reported separately.
5. [FrameProbe](../../Verification/FrameProbe/README.md) measures the first eligible display callback and process CPU over a fixed interval. The callback is a timing proxy. It cannot prove when the user saw the new content. Never subtract an estimated XCTest overhead from the reported times. Use `python3 -B Verification/Tools/swift_size.py /path/to/2.0.4` to compare production and test sources separately.
6. [Bluetooth workload replays](../../Modules/NOOPBluetooth/README.md#power-and-workload-replay) verify delivery, ACKs and traffic under controlled event sequences. Report missing results and retries together with saved readings. The diagnostics do not change sampling cadence.

## On-device acceptance

Keep encrypted backups, real health data, identifiers, routes and credentials out of Git. Do not uninstall the existing app or delete its group container to resolve an upgrade failure.

| Check | Evidence required |
|---|---|
| In-place upgrade | On an approved device with a recoverable backup, verify the same signed identity, group and pairing, app launch, date range, old scores, imported sessions and edited sleep. Check an active Lift draft. Reopen twice. Follow [the cleanup guide](Interrupted-cleanup.md) if privacy work remains unresolved. |
| WHOOP | Separately on 4.0, 5.0 and MG, record firmware and success status only. Show a stored, nonempty history transfer, then successful reconnect and replay without duplication. Include off-wrist, lock, system suspension and a live workout. Compare original and accepted sample timestamps. |
| Battery | Match firmware, charge range, wear time, sampling mode, broadcast, training and sync settings. Compare multiple complete discharge windows, avoiding charge events and long gaps. Check the same history completeness, reconnects, misses and delay before comparing drain. A 50% runtime improvement requires daily drain at most two-thirds of the reference. |
| iPhone performance | Match hardware, thermal state, power mode, dataset and activities. Profile launch, tab changes, 30 minutes idle, an active Lift session and overnight catch-up. Compare wall time, CPU, wakeups, memory, frame hitches and energy separately. Target 75% less elapsed and CPU time on like-for-like work. |
| Alerts and widgets | Verify notification opt-in, quiet hours, duplicate suppression, privacy when locked, and signed widget placements. Open a plan, pause, resume and skip one rest interval. Confirm stale pulse disappears, an expired timer catches up and taps return to the current workout. Verify wrist alarm readback, physical firing, clear and phone fallback before switching straps. |
| Health and Strava | Check independent opt-in, revocation, offline retry and library isolation. Follow [the Strava acceptance procedure](Strava.md) on a separate authorized test account. Check visibility, omitted GPS and pulse, and only one activity per eligible run after a lost response. |
| Accessibility | With larger type, VoiceOver, Reduce Motion and increased contrast, navigate each tab, read the chart alternative and calendar, edit a plan, record one set and inspect sleep stages. Check portrait, compact widths and screen-reader focus after dismissal. |
