# Matched iPhone scoring checks

These are generated inputs on a Mac. The harness neither reads personal history nor runs the iPhone app. It compares the installed fork's 2.0.4 analytics at `7130e770`, RyanBR at `2a1de760`, the prior candidate.2 at `421564a8` and the current candidate.3. Only the last package links into NOOP. The pinned sources are compiled separately, outside the repositories. Empty fields always mean an unavailable result. No missing score enters an error statistic as zero.

See the [paired Strain and sleep detection checks](STRAIN.md) for Ryan’s Edwards and Banister methods, cadence and coverage boundaries, pulse-only sleep and nap review.

## Beat timing

The [earlier replay](RESULTS.md) intentionally used one interval for each wall second. It is useful for measuring processing cost at a fixed input count. It gives too much accumulated beat time for some slower pulses. Ryan's HRVAnalyzer applies an over-count check at 110% of capture time. In the earlier fixture, elapsed beat time exceeded 110% on exactly the five regular nights without a Ryan HRV result (indices 0, 7, 10, 17 and 20, with generated overnight ratios 1.118–1.135).

[Replay.swift](Replay.swift) with `--cadence` preserves the original 24 pulse and movement traces, sleep durations, six workout intensities, profiles and clock. Each new interval is the rounded reciprocal pulse in milliseconds with alternating jitter per beat. Its duration advances a clock. The generated stream can have no beat or several in a second. The subsecond order is retained as an ordinal. The regular overnight interval sums span 1.000001–1.000041 times the intended sleep durations. The final interval may extend beyond wake. The six independent edge cases remain empty, invalid, sparse, interrupted, spring and fall, with the invalid stream deliberately malformed.

All models returned HRV on all 24 regular nights, and Recovery on 20 after four calibration nights. This explains the missing Ryan scores on the older generated inputs. It does not imply worn-data agreement. Do not import or remove an RR quality gate solely from synthetic results.

## Fixed windows

[Staging control](staging.csv) uses the same 24 intervals from midnight to the generated wake, no context padding. Each model runs again without RR to isolate the contribution of the spectral feature. Both reference stagers sort beats by interval within each second for this feature only. They interpolate from the last interval of one timestamp to the first interval of the next, anchored to observed endpoints. Candidate.2 averaged all beats in each second and could anchor an epoch to an interpolated endpoint.

Candidate.3 keeps the two edge values and the bounded dropout rule. The 4 Hz signal adds three quarters, one half and one quarter of each outgoing difference to that second's three interpolated samples. The transform uses this correction only for windows containing such differences. Independent direct 4 Hz Fourier tests cover ordinary and split endpoints. RMSSD still uses the original beat order.

The same fixture specifies a confirmed asleep total 10–32 minutes below time in bed, independent of estimated stages. The fork and both candidates use a 480-minute goal, prior effort varying over the 0–100 axis, a 45-minute nap every fifth day, rolling debt and four-night consistency. The fork calls SleepNeedV2, SleepPerformanceV2 and RecoveryScorer directly. Ryan calls its Rest composite with eight hours and no supplied consistency. Its separate debt ledger is outside this comparison. References feed cleaned five-minute RMSSD and the known resting floor of the generated pulse into their own baselines. Both candidate reports independently derive resting HR. These are calculations for supplied windows, not traces through the old app.

Median and maximum absolute deltas from the 2.0.4 functions follow. Nights with available values are paired. Recovery has 20 pairs. All other columns have 24.

| Engine | Deep min | REM min | Need min | Sleep points | Recovery points |
|---|---:|---:|---:|---:|---:|
| Ryan | 9.25 / 41 | 1.5 / 36 | 87.615 / 134.81 | 8.78 / 16.26 | 2.412 / 8.215 |
| Prior | 11.25 / 89 | 9.5 / 42 | 0 / 0.01 | 0 / 0 | 0 / 0 |
| New | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |

All HRV and resting values matched. Debt matched for the fork and both candidates. V2 adds debt repayment to its unrounded sleep core, then rounds the total. Its ledger uses the independently rounded core. Prior rounded too early on day index 4, yielding 568.39 minutes in place of 568.38. The new model follows V2. The Ryan Need column compares a fixed 480-minute input with the adaptive V2 requirement, so it cannot establish parity with Ryan's in-app planning.

With RR removed, both candidates matched every deep total. REM differed by at most 1.5 minutes across four nights. Ryan's V2 model uses a lower deep-stage prior and changes results even without RR. Preserve the installed fork's prior. Matching an algorithm is not validation against observed sleep stages.

## Automatic days and performance

[Automatic day observations](cadence.csv) include two alternating process runs. The clock covers day analysis and local history bookkeeping. It excludes input generation, file operations, compilation, device communication, storage, rendering and app launch. CPU is Darwin process time and wall time uses monotonic uptime. Median and nearest-rank p95 use the regular days only, 48 timings per model from 24 distinct inputs. These observations cannot quantify iPhone battery or whole-app performance.

Final Release run, arm64 macOS, 2026-12-27. The earlier [fixed-count measurements](RESULTS.md) apply to the older candidate only. The two timing experiments have different RR workloads.

| Engine | Median / p95 wall ms | Median / p95 CPU ms |
|---|---:|---:|
| 2.0.4 | 112.462 / 138.502 | 110.480 / 131.513 |
| Ryan | 63.698 / 75.852 | 62.736 / 73.061 |
| Prior | 17.245 / 20.375 | 17.016 / 19.203 |
| New | 18.811 / 21.450 | 18.684 / 21.315 |

Median wall time fell 83.27% and CPU fell 83.09% versus 2.0.4. The improved feature extraction costs an additional 1.57 ms median wall and 1.67 ms median CPU versus the prior candidate on this workload. Compared with Ryan the reductions were 70.47% and 70.22%. These public entry points do different supporting work. A preliminary run before fixing rounding saw 125.424 / 20.921 ms median wall and 121.004 / 20.448 ms median CPU for 2.0.4 / new, respectively. Host scheduling varies, so treat the percentages as workload estimates.

Median / maximum absolute differences from the 2.0.4 daily API follow.

| Engine | Deep min | REM min | Sleep points | Recovery points | Strain on 0–21 |
|---|---:|---:|---:|---:|---:|
| Ryan | 3.75 / 53.5 | 1.5 / 22.5 | 0 / 3.71 | 0 / 1.629 | 1.737 / 5.571 |
| Prior | 10 / 89 | 7.733 / 42.5 | 6.18 / 14.52 | 1.727 / 7.348 | 0.015 / 0.022 |
| New | 0.25 / 13 | 3.017 / 11.483 | 6.18 / 14.52 | 1.727 / 7.348 | 0.015 / 0.022 |

- The automatic candidate windows retained an additional 3.017 minutes asleep on each regular day. The reference stagers can read adjacent samples for some features. Candidate staging stays within the selected window. Resting rates matched and HRV differed by 0.009 / 0.052 ms. Automated stage differences persist despite the exact paired results with fixed intervals and RR.
- The 2.0.4 daily API returns the older Rest composite before app customization. Its eight-hour fixed input differs from the candidates' adaptive need. The controlled V2 comparison above isolates the fork's score calculation. Do not reinterpret the automatic 6.18-point Sleep difference as a formula regression, or the fixed control as automatic parity.
- Ryan's Edwards zone weights and logarithmic training impulse mapping differ from the fork's continuous reserve curve, saturating dose, and sleep contribution. The candidates retain the fork. The small candidate Strain differences accompany the changed sleep duration. Keep historical values and provenance intact.
- No automatic sleep, HRV or Recovery was credited in the candidate's empty, malformed, sparse and interrupted cases. Spring and fall use the actual 23- and 25-hour local dates for 2.0.4 and the candidate. Ryan's daily API accepts a single offset.

## Stress and training

[Daytime.swift](Daytime.swift) runs two independent controls per [row](daytime.csv). The 24 regular stress traces cover all 16 waking hours each, with eight HR-only days, eight ordered beat days and eight opt-in personal HR days with a 30-day measured reference. All 384 hourly values agree across all engines at six decimals. This tests the scoring surface with matched references, not Ryan's optional sliding timeline, haptics or population calibration.

| Additional input | Observed behavior |
|---|---|
| No samples or 299 pulses per hour | No model scores an hour. |
| One valid hour without a personal baseline | 3.0 withholds a relative score. Both references output one. |
| One hour of zero pulse | The fork and 3.0 exclude the hour. Ryan scores it and changes the calm reference. |
| One RR sample every ten seconds | 3.0 discards variability across those gaps. The reference hourly functions clean an array without timestamps and can still produce a contribution. |
| Recorded exercise at 13:00 without gravity | Only 3.0 receives the exercise interval. It omits that hour. Neither reference function accepts a workout list. |
| Repeated motion with elevated pulse and no recorded exercise | Ryan masks one hour using gravity. 3.0 and the fork retain the hour. This is an open difference, not evidence to activate movement masking. |
| Constant hourly means | All agree. |
| Reversed batches including multiple RR per second | 3.0 sorts by timestamp and ordinal. The fork sorts by timestamp alone. Ryan keeps the raw order. Coincident results on this alternating pattern do not demonstrate general equivalence. |

The training half runs 11 variants three times with different prior measured loads on the 0–21 display axis. The present day gets twelve minutes at resting pulse for measured zero, or no observations in the missing-target condition. Prior days cover dense histories up to 90 days, the 13/14-day eligibility boundary, gaps before and after initialization, genuine zeroes and a restart. Ryan requires a contiguous suffix. The fork bridges up to two missing internal dates by decaying the model without counting them as observations. The difference affects even a priming gap because Ryan starts over.

Candidate.2 reported the last available training load under today's date when today's Strain was absent in all three missing-target cases. Candidate.3 requires observed Strain for publishing a daily load. A measured zero is still an observation. Target planning may still consult prior days. The saved day format is unchanged and the existing model gate keeps previous records intact.

## Previously pinned regressions

Two additional candidate.3 runs of the earlier probe and fixed-count replay matched the original non-timing values on all 24 probe and 30 replay rows each time. The [cold-start and digest-pinned synthetic demo](QUALIFICATION.md) checks were repeated twice. The 11 Recovery cases and the 120 demo outcomes still matched, including 22 observed Strain days and 98 unavailable ones.

## Reproduction

Run inside Modules/NOOPMetrics on macOS, with both pinned repositories available. Use an isolated scratch directory. Each build uses two jobs. The final check compares every non-timing field with the checked-in rows and also checks deterministic reruns, measured zero versus absent training data, stress coverage and stage error reductions.

~~~sh
scratch=$(mktemp -d)
for suite in staging cadence daytime; do
    python3 Verification/compare.py --suite "$suite" --ryan /path/to/ryan --scratch "$scratch" --runs 2
done
python3 Verification/paired.py --scratch "$scratch"
~~~
