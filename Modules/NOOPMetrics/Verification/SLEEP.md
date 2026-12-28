# Candidate.5 sleep checks

All observations below use generated signals on a Mac. These are implementation comparisons, not estimates of real sleep accuracy or iPhone performance.

## Detector windows

[SleepSpan.swift](SleepSpan.swift) supplies one hour of wake before and after each quiet interval, with one heart rate and one movement observation per second. For the references, alternating x-axis gravity samples produce the specified motion deltas. Compile the file as a standalone executable against each reference's StrandAnalytics and WhoopProtocol host packages. For the candidates, copy it to a temporary main.swift and compile with swiftc -j 2 -O -D NEW alongside Sources/NOOPMetrics/*.swift.

| Quiet minutes | 2.0.4 (7130e77) | Ryan (2a1de76) | .4 (de86da4) | .5 |
|---:|---:|---:|---:|---:|
| 480 | 473.97 | 473.97 | 480 | 480 |
| 570 | 563.97 | 563.97 | — | 570 |
| 960 | 953.97 | 953.97 | — | 960 |
| 961 | 954.97 | 954.97 | — | — |
| 970 | — | — | — | — |

Values are detected spans in elapsed minutes. Both reference SleepStager implementations cap the **detected** interval at 16 hours. They trim roughly six minutes from these particular signals. Candidate.5 keeps the rewrite's endpoint rules, wake witness, workout exclusions and coverage gates. Its manual analysis limit remains 18 hours. The repeated New York hour in NightTests counts as elapsed time.

## Publication and edits

An independent synthetic SQLite replay used the SleepOwnershipTests signal pattern (52/92 bpm, 0.01/0.3 motion every five seconds, ten minutes of terminal wake, no RR). ScoringService wrote these outcomes on identical inputs.

- 480 minutes remained 480 asleep, Sleep 80, zero debt, Strain 3.97773. The 961-minute trace still yielded no night.
- 570 and 960 minutes went from missing to measured, both with Sleep 80 and zero debt. The existing sleep floor raised Strain from 0 to 4. Recovery was unavailable on every fixture.
- Extending 120 staged minutes to 480 in bed previously published 120 asleep, Sleep 25 and 300 minutes of debt. Both reference SleepWindowReclip calls append 360 minutes of wake. Candidate.5 instead keeps unobserved time unknown and applies its existing minimum of 65% known time to persisted stages too. Sleep minutes and score are absent and the starting debt of zero is unchanged.
- Explicit totals including zero take priority. The display only uses a saved total when onset and wake still match. Previous model and sealed rows remain protected. No past scores are migrated.

An instrumented Release run of 101 warm page reads plus mainNight selection (43 synthetic summaries and two subsequent neighbors, a single-stage night) used five SQLite prepares per read in both versions. Median / p95 was 0.204 / 0.219 ms on .4 and 0.237 / 0.348 ms on .5. The bounded lookahead can decode two additional summaries in the same query. Future rows are excluded from page history, baselines and graphs. Historical rescoring uses the saved zone. Neighboring recorded nights exclude overlapping automatic detections. Rows without recorded zone information still rely on the selected calendar.
