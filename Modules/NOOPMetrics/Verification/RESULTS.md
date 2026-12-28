# Synthetic scoring comparison

These balanced timings were measured for candidate.1. [Candidate.2 qualification](QUALIFICATION.md) covers an additional 120-day demo, the corrected Recovery gap boundary, and a repeat of all candidate scoring rows.

Measured on 2026-12-27 with Apple Swift 6.4.4, Release optimization, arm64 macOS 27.3.1. The harness generates all input. No personal history, radio, HealthKit, app database or server is used. The app library links none of the reference packages.

| Engine | Revision |
|---|---|
| old | 2.0.4 at `7130e770` |
| ryan | RyanBR at `2a1de760` |
| draft | 2.1 draft at `37aa30a8` |
| new | `noop3.0-candidate.1` built from this package |

## Matched inputs

[Probe.swift](Probe.swift) fixes the main sleep interval, 480-minute need, missing consistency, zero accumulated debt and common prior HRV and resting-rate history. It calls the actual reference V2 stagers, cleaned five-minute HRV analyzers, baselines and scorers. The fixed reference resting rate equals the new five-minute floor in every fixture. Ryan uses its Rest composite and original strain model. The other references use V2 performance and physiological-day strain. The candidate runs its day API. An independent, identical history checks evening projection math. All CSV figures use six decimal places. [Raw observations](probe.csv) include timings, which are **not comparable** here because the reference probes only invoke selected functions.

Against 2.0.4 these are median / maximum absolute differences over 24 nights. Recovery has 20 paired values after four calibration nights. Forecast and lower bound have 19 each after five calibration nights.

| Engine | Sleep points | Recovery points | Strain points | Deep min | REM min |
|---|---:|---:|---:|---:|---:|
| Ryan | 12.630 / 14.780 | 2.810 / 8.185 | 1.720 / 5.511 | 5 / 27 | 1.5 / 13.5 |
| Draft | 0 / 0 | 0 / 0 | 0 / 0 | 5 / 27 | 0.5 / 14 |
| New | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 | 0 / 0 |

HRV, resting HR, projection and lower bound matched in all four implementations. This checks arithmetic under controlled inputs. It cannot establish clinical accuracy or prove that automatic detection will choose the same window.

## Complete daily API

[Replay.swift](Replay.swift) calls the original packages' `AnalyticsEngine.analyzeDay` and the new `MetricsEngine.evaluate` with automatic detection. Every regular day has 86,400 HR, RR and motion observations. References receive raw gravity vectors and the candidate receives the corresponding adjacent movement magnitudes and separate RR rows as in its input adapter. The day includes variable nighttime pulse, overnight movement bursts, a wake period and workouts of different durations and intensities. Reference packages receive their normal day totals and baseline inputs. The fixed sleep need in those calls is eight hours. The new engine also derives need, debt and consistency from accumulated history.

Four fresh processes per engine, alternating execution order, yielded 96 regular daily measurements each. The timer includes day scoring and rolling baseline bookkeeping. It excludes compilation, fixture construction, I/O, UI and all sensor work. Wall time uses monotonic uptime. Process CPU uses Darwin `clock()`. Percentiles use nearest rank. [Raw results](replay.csv) also retain all six independent edge cases for every run. The report checks that outputs repeat across runs.

| Engine | Wall median / p95 ms | CPU median / p95 ms |
|---|---:|---:|
| 2.0.4 | 130.093 / 163.807 | 121.215 / 148.525 |
| Ryan | 84.782 / 107.264 | 78.457 / 94.036 |
| Draft | 135.332 / 164.793 | 124.734 / 145.806 |
| New | 18.283 / 21.360 | 17.237 / 18.832 |

New median wall time fell **85.95%** and median CPU time **85.78%** relative to 2.0.4 for this workload. The public entry points perform different supporting work. These host measurements cannot show a whole-app speedup, background reliability or iPhone battery savings. The 24 synthetic days are repeated measurements with deliberately similar signal shapes. They do not represent 96 independent wearers.

### Remaining differences and rollout

- For automatic nights the candidate counted 3.017 more minutes of sleep than 2.0.4 on each regular day. Median absolute differences were 0.003 ms HRV, 0 bpm resting rate, 0.5 minutes deep, 3.517 minutes REM, 0.015 Strain and 0 kcal. Sleep differed by a median 6.18 points and Recovery by 1.713. The old package's day API exposes its legacy Rest composite before the app's V2 customization. This makes the matched probe the relevant score-formula check. Neither probe runs the full old app.
- Ryan had no automatic HRV result on five days and no Recovery on nine, compared with four missing Recovery values and no missing HRV for 2.0.4 and the candidate. Missing values stay empty. Paired deltas exclude them.
- All models returned empty scores on no data. The candidate refused sleep on invalid HR and RR despite valid motion, 90 seconds of coverage per half-hour, and a three-hour recording ending before wake. 2.0.4 and Ryan reported sleep for invalid and unfinished inputs. A sparse day may still have observed load and elapsed basal energy. The candidate and 2.0.4 gave identical calorie totals on 23- and 25-hour days. Ryan's API lacks the civil-range argument.
- Keep historical results and model IDs. Retain 2.0.4 scoring formulas while reviewing Ryan's changed stages, strain and Rest against representative consented local records. New automatic sleep boundaries, coverage gates, stress, activity suggestions and adaptive wake eligibility need real-device review before release. Confirming V1 forecast arithmetic does not calibrate the heuristic band on a wearer.

See [reproduction steps](../README.md#verification).
