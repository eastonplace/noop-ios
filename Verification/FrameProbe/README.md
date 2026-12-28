# Tab response lab

Use two disposable, detached worktrees from the same repository, one at 7130e770 and one at the exact 3.0 revision under test. Avoid shared reference trees and run the original uninstrumented journeys separately. From the 3.0 checkout:

```sh
python3 Verification/FrameProbe/inject.py "$old_tree"
python3 Verification/FrameProbe/inject.py "$new_tree"
```

Each command patches one existing tab file. No new target or source membership is needed. Build each patched NOOPiOS Release for the same disposable simulator using the existing lab setup and the same synthetic 2.0.4 snapshot. Run only `Measurements/Journeys/testReferenceResponse` or `testCandidateResponse`, respectively. The existing QA arguments enable the simulator-only probe. Use a fresh app temp directory for each run. After each successful test, immediately copy its CSV to a **different** destination outside the repository before another launch or install.

```sh
container=$(xcrun simctl get_app_container "$UDID" com.eastonplace.noop data)
cp "$container/tmp/noop-frame-probe.csv" "$destination"
# Once both files have been collected
python3 Verification/FrameProbe/compare.py "$old_csv" "$new_csv"
```

Check the printed revisions against the candidate and reference. Repeat in reverse order to check for thermal or ordering effects. Discard any run with test failures or overlapping windows. The analysis requires 10 Trends → Sleep → Today trips and excludes the first warm-up trip. Per-tab p95 is the maximum of nine observations. Positive percentages mean reductions.

The proxy starts inside the tab action before selection and ends at the first callback of a new CADisplayLink. It includes link setup, display phase and main-thread scheduling. It cannot establish touch latency, content readiness, visible frames or animation completion. Process CPU is cumulative user and system time over a separate 100 ms window from the handler. It includes background work and instrumentation and can exceed wall time on multiple cores. The script reports actual sampling windows and withholds CPU reductions for windows outside 99–110 ms. CSV updates happen after both measurements. The only fields are commit, ordinal, tab and relative timings. Run `python3 -m unittest discover -s Verification/FrameProbe` for analysis fixtures.
