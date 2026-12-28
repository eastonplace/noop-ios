# NOOPMetrics

A Swift 6 library for iOS 17+ with no third-party dependencies. Computation uses value types, explicit clocks and a caller-selected source. The old packages are used only by the standalone verification tools.

## Integration

- Call `MetricsEngine.evaluate(_:)` off the main actor on a new source revision. Read the local civil day plus the preceding 18 hours. Set `asOf` to the observation cutoff. The engine accepts late rows and sorts only if necessary. Supply calibrated measurements and filter off-wrist records first. Motion is the magnitude of the change in the gravity vector between adjacent seconds, limited to 0…1. Keep raw ADC, raw oxygen and unverified respiratory fields out of calibrated inputs. Supply RR in milliseconds with a stable ordinal per beat within a second.
- Use `ActivityMeter` for live updates. Persist its Codable checkpoint with the same session to preserve paused intervals, zone totals and load. It adds each ordered pulse in constant time. Call `pause()` at every interruption. Use `MetricsEngine.workout` for a final pass with unpaused intervals, work sets and up to five minutes of post-workout readings. Zone durations and strain stop at the end of the workout. Signed pulse recovery can include later samples.
- Supply up to 90 prior local days for this source. Store display Strain as 0…21 in `DayHistory`. Convert computed V2 values from 0…100 at the adapter boundary. Keep imported and legacy Strain out of canonical training calculations. Keep fractions in 0…1, minutes as minutes and skin temperature in °C. Include measured Recovery, daytime HR, naps, debt, bedtime and wake time. Exclude today. The current day never trains its own baseline.
- Save `modelID` and the selected time zone with each day. Respect the rollout date, original owner and model before publishing. Read pre-cutover history unchanged. Recompute an open day for late packets using its original time zone. Pass edited nights with `corrected`, omit previous generated stages for a fresh detection pass, and disable detection after an explicit deletion. A date belongs to its wake day.
- The optional personal stress lens uses P10 of covered waking-hour heart rates from up to 30 prior measured days. A new baseline takes at least four accepted days and expires after 14 missing days. It changes the hourly series only. A 15 bpm rise above the personal reference maps to 2 on the 0…3 curve. `stress` remains the latest qualifying day-relative hour. Use timestamps to avoid showing old points as live.
- `fitness` uses the previous seven complete days and requires four measured resting rates and four load observations, adult age and a supported sex coefficient. Waist circumference is needed for estimated VO₂ max. `hrvTrend` compares seven log-RMSSD values with longer history after 14 measured nights.

## Scoring and missing data

2.0.4 is the score reference. The candidate keeps the V2 cardiovascular load curve, sleep dose and independent activity floors. Unobserved gaps over 90 seconds contribute no load. Daily calories use elapsed civil time for resting energy and observed active seconds. A complete pair of external energy totals can replace insufficient coverage. External and modeled energy are never counted twice.

The 30-second stager uses motion relative to the night's quiet floor, pulse variability, the spectral concentration of RR intervals and a four-state Viterbi path. Spectral analysis preserves the 4 Hz interpolated response with a 1 Hz SIMD calculation. A direct DFT test checks that identity. Flat signals use unclassified sleep. Missing epochs interrupt the path and stay unknown. A detected main night requires at least an hour of quiet epochs, an overnight start and three minutes of observed wake evidence. Sparse windows with more than 35% unknown time cannot accrue inferred sleep debt. A corrected total may supply duration independently.

Recovery uses qualified five-minute resting HR, gap-aware five-minute RMSSD, prior personal baselines and available drivers. The candidate withholds Recovery on short or sparsely observed nights. Sleep performance follows the V2 coverage cap. Without a validated low-stress term, the ceiling is 80 or 90 depending on consistency availability. The candidate does not introduce Ryan's alternative Rest composite or Strain formula. Sleep stages, activity suggestions, fitness age, stress and projections are estimates. Confirm candidate workouts before saving them.

## Optional sleep review

Call `MetricsEngine.sleepReview(_:optedIn:)` only after the user opts in. Query one WHOOP’s valid on-wrist heart rate and movement, including up to 18 hours before the date. Provide all known sleep and workout spans. Exclude other devices, HealthKit and suspect samples before constructing `MetricSample`. No historical profile or RR input is required.

These suggestions are time ranges for review. They never enter automatic scoring, stage estimation, debt, alarms or baseline history. Keep dismissals scoped to the source and wake date. Open an editor and require an explicit save for any correction. Even quiet rest can produce a suggestion.

Each minute needs two distinct pulse timestamps spanning at least 20 seconds. The observed 10th percentile of minute medians sets a low band at 1.05 times that reference, following the upstream HR-only approach. Require two hours of observed minutes overall, at least 90% of the suggested minutes in band, no missing minutes and five minutes of higher pulse at both ends. Coverage is the fraction in band. A daytime nap requires 20–120 minutes, sustained stillness and surrounding movement. An overnight HR-only window requires 3–13 hours without any conflicting movement stream or known main night. These conservative review heuristics need real-world validation.

## Wake safety

Keep the exact-time alarm scheduled independently of adaptive decisions. Inside the last 30 minutes use `MetricsEngine.wakeEvidence` with fresh, same-source, worn observations and the real current time. Verify the source and connection again before acting. Background execution and Bluetooth delivery are best effort. Verify actual strap state before reporting success. Missing evidence, insufficient lead time or a stale link should leave the fallback intact.

The estimate requires a known resting reference and counts only observed quiet seconds in well-covered epochs. It excludes workouts and rejects stale observations, edits, naps, substantial gaps and partial nights under two hours. Three minutes of sustained concurrent motion and elevated heart rate supports an awake witness. Absence of a witness says nothing about whether the user is asleep.

For Sleep Goal compare banked minutes with the returned need. For In the Green require a lower projection of at least 67. The v1 formulas agree across both references. A band is a heuristic spread around an estimate. It has no guaranteed statistical coverage. The candidate additionally requires at least 10 measured Recovery nights, seven measured sleep and load days in 14, yesterday's load and at least 80% of sleep need. Never substitute a previous Recovery score for the lower projection. These extra conditions require device validation.

## Verification

Run from this directory on a Mac with Swift 6 and Python 3.9+. The reference run needs both repositories with the pinned revisions in `Verification/compare.py` and SwiftPM access to the historical dependency cache or network.

```sh
scratch=$(mktemp -d)
swift test --jobs 2 --scratch-path "$scratch/tests"
swift test --jobs 2 -c release --scratch-path "$scratch/tests"
python3 Verification/report.py
python3 Verification/compare.py --ryan /path/to/ryan --scratch "$scratch/refs" --suite probe
python3 Verification/compare.py --ryan /path/to/ryan --scratch "$scratch/refs" --suite replay --runs 4
python3 Verification/report.py --scratch "$scratch/refs"
```

The last command accepts `--save` to update both checked-in CSV files. All generated samples are deterministic, synthetic and kept local. The harness archives the reference packages into a dedicated scratch directory. It uses a fresh process per run, reverses execution order on alternating runs, and checks repeatability before summarizing data. See [comparison results](Verification/RESULTS.md) and [candidate.3 matched checks](Verification/PAIRED.md) for rolling Sleep, beat timing, stress and training comparisons.

[Additional qualification](Verification/QUALIFICATION.md) covers the 120-day synthetic SQLite fixture, Recovery after a gap, and the original fork’s Strain version tags.
