# Completed-day boundaries

**Candidate.4 uses local midnight for new pulse strain.** Each timestamp belongs to one calendar day under a fixed time zone, even while the next sleep onset is unknown. Existing scores retain their original model. NOOP 3.0 candidate.3 starts pulse strain at main sleep and ends it at the next local midnight. An 11 p.m. sleep start leaves one hour in two windows. A 1 a.m. start leaves one hour outside both.

[56 paired dates](boundary.csv) use the same generated 10-second pulse and wrapping step-counter stream per engine. Two 28-day New York runs begin March 1 and October 25, 2026, covering 23- and 25-hour days. Midday workload grows from 12 to 39 minutes. Two artificial bouts at 00:15 and 23:30 deliberately challenge the boundaries, even during recorded sleep. This is a stress test. The frequency and magnitude of changes do not estimate personal impact.

| Window rule | Windows | Shortest to longest | Shared time | Unassigned time |
| --- | ---: | ---: | ---: | ---: |
| 2.0.4 AN-05 | 56 | 11h20–32h40 | 0 | 0 |
| Ryan main sleep | 44 | 21h30–48h30 | 0 | 0 |
| Candidate.4 pulse strain | 56 | 23h–25h | 0 | 0 |
| Candidate.3 pulse strain | 56 | 22h25–26h30 | 38h over 22 seams | 23h40 over 20 seams |
| Guarded preview | 56 | 21h30–27h40 | 0 | 0 |

Counts compare neighboring boundaries within each run, excluding outer endpoints. Ryan has 12 missing date labels because the prior interval stays open through a short, missing or nap-only night. The 40-hour live safety rule applies to the most recent open window, leaving completed historical spans potentially longer. Separate assertions check no prior night and the exact live transition at 40 hours. A shared reading need not increase strain if it contributes no load.

## Historical comparison

Each cell shows start in minutes relative to local midnight / median absolute change in activity points against that engine's civil window. A dash means no distinct historical cycle. The next night's onset also affects these differences. An adjusted start moved from 22:30 to 00:30. The earlier selector consumes detected starts before the edit rollup. All nap cases are synthetic detections. Manual-only records can have different attribution.

| Wake-day case | n | 2.0.4 | Candidate.3 | Ryan |
| --- | ---: | ---: | ---: | ---: |
| Normal | 8 | −60 / 1.60 | −60 / 2.35 | −60 / 0.47 |
| Late | 8 | +70 / 5.35 | +70 / 1.82 | +70 / 0.46 |
| Edited | 4 | −90 / 0.00 | +30 / 2.09 | +30 / 2.26 |
| Night and nap | 4 | −60 / 3.58 | −60 / 2.36 | −60 / 1.65 |
| Short | 4 | +90 / 5.84 | +90 / 1.98 | — |
| Split | 4 | −90 / 2.24 | +95 / 1.93 | −90 / 1.65 |
| Missing | 4 | 0 / 2.96 | 0 / 0.00 | — |
| Overlapping | 4 | −120 / 3.08 | −120 / 2.03 | −120 / 0.88 |
| Competing nights | 4 | +240 / 2.92 | −150 / 1.97 | +240 / 1.44 |
| Nap only | 4 | +760 / 8.29 | 0 / 0.00 | — |
| Midnight | 4 | 0 / 2.49 | 0 / 0.00 | 0 / 0.70 |
| Early | 4 | −150 / 2.66 | −150 / 1.76 | −150 / 0.82 |

The 2.0.4 and candidate.3 pulse curves match on all 56 civil windows. Their actual boundary choices differ by a median 2.16 activity points, maximum 10.13. Ryan changes the step count on 44/44 available dates relative to its civil counter and moves workout counts on 36/44. That step difference includes sleep filtering and use of the predecessor sample as well as window changes.

## Prospective model

[Paired daily replay](boundary_daily.csv) compares candidate.3 and candidate.4 using identical daily inputs at local noon and again at close. It checks every report field except model ID, strain, coverage, heart rate zones and training load. All 112 checks passed. HRV and recovery were available on 44 of 56 completed dates. Sleep detection, vitals, recovery and scoring curves remain unchanged. Different loads could still affect future rolling summaries. This controlled test does not replay a person's changing baseline.

| Candidate.4 minus candidate.3, points out of 21 | Higher | Lower | Same | Median absolute change | Range |
| --- | ---: | ---: | ---: | ---: | ---: |
| Completed | 20 | 24 | 12 | 1.46 | −2.42 to +2.24 |
| Noon | 20 | 24 | 12 | 2.95 | −3.60 to +3.28 |

Median signed changes at close were −1.90 normal, +1.49 late, +1.74 edited, −1.92 night and nap, +1.86 short, +1.66 split, −1.65 overlapping, −1.79 competing, −1.42 early and zero for missing, nap only and midnight. The larger midday differences make it important to compare at the same observation time.

- Pulse membership starts at local midnight and stops before the earlier of observation time and the next calendar midnight. Coverage uses observed intervals, so the sampling interval straddling midnight is uncredited. The continuity checks refer to window ownership. They do not fill missing readings.
- Sleep and overnight vitals stay with the wake day. A completed Lift contributes muscular load once on its original start date, even if its first working period starts after midnight. Earlier periods can still exclude sleep. Late packets may refine an eligible date while preserving edited sleep, sealed rows and older scores. A locked start date cannot absorb later strength data.
- New calculations use the selected calendar. The same instant can change date when traveling. Mixed time zones on neighboring saved days can still leave overlaps or gaps. No history is relabeled to compensate.
- The guarded sleep experiment is research only. A single 3–16 hour non-nap night at each end and an 18–40 hour window admitted 24 of 56 cases. These matched Ryan's anchors, with median absolute activity change 1.92 and maximum 4.84 against candidate.3. The other 32 include days awaiting the next onset. The experiment uses shared midnight placeholders for rejected boundaries.

## Reproduction and limits

[Boundary.swift](Boundary.swift) calls the actual 2.0.4 `AnalyticsEngine.cycleStart`, `CycleEnd.next`, `SleepAwareStepCounter` and `StrainScorerV2` at `7130e770`. Ryan `2a1de760` runs `PhysiologicalSteps`, `DayCycleResolver`, both counter paths and Edwards strain. Candidate.3 at `47b0f07d` runs `MetricsEngine.evaluate`, `StepCounter` and `ActivityMeter`. Inputs are single-source supplied sleep windows, fixed maximum/resting HR of 190/60 and a cold-start sleep selector. No database reads, sensor inference, health imports, real accounts or score writes. Each engine ran twice in reverse order with byte-identical output.

CSV `from` and `to` are minutes relative to that local midnight and the following midnight respectively. `activity` isolates pulse load on a 0–21 scale. `currentDaily` alone includes the candidate.3 daily context. Workouts are synthetic start-time probes. The replay exercises public algorithms outside the app, without reproducing repository merges, UI fallback choices or full daily rescoring. Ryan uses its Edwards curve, so its point differences should only be compared within that engine.

From this directory, use a disposable scratch folder outside the two checkouts. The comparison driver needs the pinned Swift dependencies available locally.

```sh
TZ=UTC python3 compare.py --suite boundary --runs 2 --ryan /path/to/ryan --scratch /path/to/scratch
python3 boundary_check.py --scratch /path/to/scratch
python3 boundary_daily.py
```
