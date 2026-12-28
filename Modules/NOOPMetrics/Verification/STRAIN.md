# Matched Strain and sleep detection

**Keep candidate.3 scoring and the opt-in sleep review.** Ryan's alternatives change both the dose curve and the time each reading represents. A single peak after a long gap added over five points. A flat low pulse with no motion data yielded a session spanning almost the full 20-hour recording. These synthetic tests establish implementation behavior only. They cannot determine which result best represents a person's effort or sleep.

[Strain.swift](Strain.swift) and [Sleepgates.swift](Sleepgates.swift) use the same generators across three separately compiled Swift packages. The references are 2.0.4 at `7130e770` and RyanBR at `2a1de760`. The candidate source here includes `21b4fc4`. No personal data, writes to score storage, or changes to the active model. The comparison code stays outside the app.

## Strain

[128 paired inputs](strain.csv) include 24 synthetic days at three cadences, 30 constant-reserve traces and 26 boundary or background cases. The dates are independent. Each day has a fixed resting and maximum pulse across engines. The main series varies resting pulse, wake, workout intensity and duration. It supplies pulse alone to isolate scoring. The sparse version samples every 30 seconds. The mixed version restores one-second readings during the workout. Sampling can omit peaks, especially on the six-second repeating workout pattern.

Median absolute change from 2.0.4 daily Strain in display points, 24 observations per cell. The last column counts increases on dense days.

| Method | One second | 30 seconds | Mixed | Higher |
| --- | ---: | ---: | ---: | ---: |
| Candidate | 0 | 0 | 0 | 0 |
| Ryan Edwards-style | 1.68 | 1.89 | 1.68 | 13 |
| Ryan Banister M | 6.53 | 7.01 | 6.53 | 22 |
| Ryan Banister F | 6.95 | 7.43 | 6.95 | 22 |

Relative to each method's own dense output, the largest absolute 30-second changes were 0.82, 0.36, 0.08 and 0.07 respectively. Mixed cadence changed every method by at most 0.0031 points. Banister was less sensitive to this sampling change but moved the absolute scale considerably.

2.0.4 uses `StrainScorerV2` activity and physiological day modes. Candidate uses `ActivityMeter` and `MetricsEngine.evaluate`. Both interpolate dose at 30/40/60/80/90% heart rate reserve and map load to 21 × (1 − exp(−load/32)). Activity needs 600 integrated seconds. Intervals above 90 seconds and an unpaired last point add no load.

- Candidate matched 127/128 activity and 126/128 daily results at eight decimal places, including unavailable pairs. All 115 measured scores in each candidate column matched. The candidate requires 20 distinct pulse seconds. A duplicate twentieth reading qualified both 2.0.4 scores. On a separate 19-reading day, 8,000 steps qualified its daily floor.
- At resting pulse with sufficient coverage, 8,000 steps, 600 active kcal and 480 minutes of worn sleep separately yield 5.15, 4.89 and 3.98 daily points in both. Ryan's pulse scorer receives no such context and gives zero. This comparison isolates its scorer API.

Ryan's `StrainScorer.strain` runs uncached with explicit method and coefficients. The independent verification implementation accumulates all three alternatives in one pass with constant extra space. All 384 results matched Ryan, including 18 unavailable. Each uses the upstream two-decimal 100-point output times 0.21, preserving out-of-range results. Blank means unavailable.

- Edwards-style weights 1–5 start at 50/60/70/80/90% reserve. On the 30-minute fixtures a move from 49% to 50% changed 0 to 8.16 points. Banister subtracts the 10% reserve rate per minute with a zero floor. Its scale and exponent pairs are (0.64, 1.92) and (0.86, 1.67). Each uses its own 24-hour maximum in the logarithmic mapping.
- Ryan accepts 600 rows or 20 spanning 600 seconds. It credits each gap for 1–120 seconds and repeats the preceding duration for the final reading. With 601 one-second resting readings followed by a peak at second 3,500, the three outputs are 5.67, 5.43 and 5.50 vs zero in both fork versions. With all intervals 91 seconds apart, Ryan scores and both fork versions abstain.
- On a synthetic 25-hour New York fall-back day at maximum pulse, all three Ryan outputs exceeded 21. This probes the API ceiling, without inferring what an upstream screen displays.

Before considering adoption, separate curve changes from interval policy, keep observed coverage checks, and compare against independently labeled sessions with permission. Require explicit coefficient selection for a Banister comparison. Version any adopted model from a future local day via `modelStart` and leave historical results intact.

## Automatic sleep and nap review

[14 detector probes](sleepgates.csv) show intervals in seconds relative to UTC midnight. The main low-pulse window spans 23:00–07:00. The 14:00 windows vary in length and signal support. References use the motion detector with V2 staging and alternating gravity vectors. Candidate uses the corresponding movement magnitude. Ryan uses `hrOnlySessions` when gravity and saved sessions are absent, following its iOS day scan. Detector output precedes downstream selection, persistence and score calculation.

- Both references agreed on all eight motion traces. On the dense full night they returned 23:03:01–06:56:59. Candidate returned 23:00–07:00. It abstained on sparse 30-second motion and on missing wake evidence where both references emitted nights. The sparse case is a coverage tradeoff.
- 2.0.4 returned no sessions on the six pulse-only inputs. Ryan returned sessions on all six, including a nearly 20-hour continuous low trace and two fragments around an hour of missing samples. Candidate auto-recorded none. Its opt-in review surfaced only the three intact nights, including the night preceding a pulse-only afternoon dip.
- Candidate produced zero automatic nap minutes. Review offered motion-supported 20, 60 and 90 minute naps. It skipped the 19-minute interval, quiet desk time and the pulse-only dip. Detected main nights were supplied to review to prevent duplicate suggestions.

## Reproduce on macOS

Run from Modules/NOOPMetrics using Python 3.10+ and a fresh scratch directory outside both checkouts. Each pair of runs reverses engine order and checks repeatability. The final command verifies both committed CSVs. Use `--save` only to intentionally regenerate them after inspecting differences.

~~~sh
scratch=$(mktemp -d)
for suite in strain sleepgates; do
    python3 Verification/compare.py --suite "$suite" --ryan /path/to/ryan --scratch "$scratch" --runs 2
done
python3 Verification/strain_check.py --scratch "$scratch"
swift test -j 2 -c release -Xswiftc -warnings-as-errors
~~~
