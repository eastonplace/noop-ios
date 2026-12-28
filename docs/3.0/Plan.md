# NOOP 3.0

Easton approved a full iPhone rewrite. Preserve the installed identity, pairing, consent, history, saved scores, corrections and offline ownership. No watch app, companion bridge, new cloud service or unrelated hardware. Start on an isolated branch. No real-device migration, release or push during isolated development.

## Design

Today, Train, Sleep and Trends are the four tabs. Follow the 2.0.4 information density and native navigation. Use a true black canvas with white controls, compact inline dates, full-width rows with thin separators and an opaque tab bar. Keep the bold arcs, sleep stages and charts. Reserve color for data and warnings, including green for high Recovery. Exercise artwork sits directly on black with no white plate. Avoid mint, frosted navigation and card stacks. Coach and Journal appear where they help. Minimize an active session and return to it from every tab. Add independent controls for live heart rate, workouts and Lift. After opt-in, include morning, target, wind-down, workout, battery and sync alerts. Show when a feature needs data or permission. Compare metrics offline and adopt validated changes prospectively. Never silently rewrite historical scores.

## Daily flow

Use a larger central Recovery ring and two simple side rings. The pinned HRV and stress charts are editable from Customize Today. Start from the plan, then show heart rate and the completed activities list. Avoid repeated totals. An absent or stale sensor value stays unavailable.

Keep the training calendar, week summary and scheduled sessions together. A planned session opens setup before recording. An Anytime plan keeps its chosen date when traveling. Timed sessions keep their instant. The Quick Lift action opens the exercise chooser. The routine library remains accessible from See all.

In Sleep, let the recorded stages provide the main visual. Tapping a phase focuses its periods. Tapping a period clears the phase filter. Compare Deep plus REM with the available previous nights and separate the estimate for tonight from the need on the recorded night. In Trends, keep the selected metric and comparison menus anchored to their controls. Switching the period updates the plot immediately without moving the calendar during a scrub.

## Run sharing and battery life

Strava is an explicit, independent choice for new runs. Request upload scope only. Keep route and heart rate separate, initially off. Preserve local saving when offline. Queue eligible runs atomically, retain Strava receipts, and hold uncertain sends for review. Do not send historic, sample, restored or imported workouts, library metadata or notes. Choose Only Me by default. Allow the athlete to use their Strava visibility settings explicitly. Disconnecting cancels queued work locally and requests revocation.

Compare radio commands, bytes, wakeups, commit acknowledgments and all recovered samples under identical schedules. Target 50% longer WHOOP runtime, requiring a third less total daily drain under matched use. Only real matching discharge windows can establish a battery result.

## Reference revisions

- Easton 2.0.4 (256) `7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf`. Preserve these release notes, prior entries, identity and update behavior.
- Ryan main `2a1de7609843b095505274ad6fc811757210be80`, project 12.1.0 (439), after the 12.0.0 tag. Compare iPhone and WHOOP behavior, including previously skipped changes.
- 2.1 draft `37aa30a8c2cf47975134838b152d4a7710fbc568` and multi-alarm candidate `5579b8bd13b45d581bceacbed9728a075b282de4`. These are references, never release baselines.

## Ownership

Each package exports values and testable operations. The app owns scheduling, source changes, UI, permissions and side effects. New production targets do not import a v2 implementation. Device and record identity must survive suspension. Preserve numerical units at each boundary. Never present sample data in the phone binary.

| Module | Responsibility |
| --- | --- |
| NOOPBluetooth | Framing, CoreBluetooth, battery and alarm evidence, history commit acknowledgement |
| NOOPStorage | Transactional SQLite, source generations, v2 compatibility, export and recovery |
| NOOPMetrics | Pure daily evaluation, history comparison, provenance, workout analysis |
| NOOPTraining | Cardio and Lift flows, GPS and recoverable logging |
| NOOPLogic | Date boundaries, routing, units, display bands, notification policy, alarms and chart reduction |
| NOOPPipeline | Bind each action to a selected history, read summaries, accept sensor batches and publish scores |
| NOOPDeviceTools | Connection status, diagnostics, sensor coverage, HRV checks and charging evidence |
| NOOPHealth | Optional HealthKit reads, reviewed comparisons, export and revocation |
| NOOPImport | Import preview, validation, restore, backup selection and undo |
| NOOPInsights | Training load, weekly review, paired trends and long-term patterns |
| NOOPCoach | On-device questions, local evidence, reviewed Lift plans and widget briefs |
| NOOPJournal | Daily entries, intake, notes and comparisons |
| NOOPBreathe | Pacing, resonance assessment and local session history |
| App and Shared | iOS lifecycle, adapters, HealthKit, native screens, interactions and app group |
| Extension | Widgets, Lock Screen and Dynamic Island |

## Evidence

Keep baseline, simulator, device, storage migration and hardware results distinct. The target is 75% less wall time on slow journeys and 75% less CPU time on equivalent tasks. Report raw times, matched inputs, variance and misses. Do not convert bypassing an animation into a CPU improvement. Track source lines independently of tests.
