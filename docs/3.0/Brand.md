# NOOP brand and interface guide

Open the [one-page visual guide](Brand.html) in a browser. Select any mile to see the relationship between the route and the pace profile. The page works offline. The example uses the simulator’s Central Park course and illustrative bars. For precise gestures, data sources and privacy behavior, see [interaction design](Interaction-design.md).

## Identity

Use the [white NOOP mark](../../App/Resources/Assets.xcassets/NOOPMark.imageset/NOOPMark.svg) on black. Preserve its proportions and open center. Keep a clear margin of at least one quarter of the mark’s height on each side. Use the mark for onboarding, About and exports. A working screen should give that space to the person’s data.

## Screen hierarchy

| Surface | Lead with | Reveal on demand |
| --- | --- | --- |
| Today | Sleep, Recovery and Strain. Completed workouts come first, followed by unmatched plans. | Tap a workout for its receipt. Close it to return to the selected day. |
| Train | The selected week, today’s work and the two start actions | History leads to Highlights, the month, individual runs and personal records. |
| Run | Route, distance, pace and active time | Tap a split to locate it. Tap again to clear it. Tap the preview for the full map. |
| Lift | Volume, active time, exercise count and primary muscle groups | Tap a group to see exercises. Open a movement to read its sets. Warm-ups count toward total volume and stay out of working sets and weight records. |
| Other sports | Sport artwork, active time and measured effort | Heart trace, zone durations and a comparable earlier workout when available |
| Sleep | Time asleep, score, target gap and stages | Inspect a stage, compare the last week or plan a wake time. |
| Trends | One selected measurement, its range and baseline | Expand a change to see the dates and sample counts. Keep the calendar’s recovery bands. |
| Insights | One week next to the previous week and the relevant recovery comparison | Pick a day, change the cutoff or inspect the paired mornings. Keep Fitness age and VO₂ max as separate charts. |
| Settings | Profile, device and searchable groups | Features controls training plans, Coach, breathing, Journal, trackers and run map previews. |

## Color

[NOOPInk](../../Modules/NOOPLogic/Sources/NOOPLogic/NOOPInk.swift) defines the shared app roles. Bind UI colors to these roles. Keep app, training and insights aliases local to their respective modules. The HTML guide mirrors the tokens so it can travel as a single file.

| Role | sRGB | Use |
| --- | --- | --- |
| Canvas / text | `#000000` / `#FFFFFF` | Page background, primary readings and actions |
| Panel / raised | `#121214` / `#222326` | Selected groups, controls and low-contrast backing for an outline |
| Secondary / quiet | `#B4B6BA` / `#909398` | Labels, units, timestamps and chart ticks |
| Track / comparison | `#333538` / `#85898F` | Empty rails and the earlier of two series |
| Rule | White at 15% | One physical pixel for a custom separator |
| Strain / selection | `#009EFE` | Strain, training load and the segment under inspection |
| Pulse | `#FF4057` | Heart rate |
| Night | `#A8BCD1` | Blue-gray detail on sleep stages. Sleep totals and its ring stay white. |
| Recovery | `#20D54A` / `#FFDE0A` / `#FF2342` | High 67–100, moderate 34–66, low 0–33. Resolve from the displayed whole percent with RecoveryBand. |
| Caution | `#EEA943` | An action or observation requiring attention |

Use the normal meaning of a partner’s approved artwork, such as the Strava connection action. Keep utility icons, inactive zone strips and secondary charts neutral. A selected zone may use its zone color together with the range, duration and selected state. Retain the labels and shape differences when a screen is viewed in grayscale.

## Type, layout and motion

- Use San Francisco with the system text styles and Dynamic Type. Let a single important value lead at 42–46 pt, regular weight. Use 20–22 pt medium headings, 17 pt body text and 12–15 pt supporting text. Use tabular digits for clocks and changing numbers. Keep a unit adjacent to its value or directly below it.
- Align page content to a 16 pt edge. Keep 4–8 pt between related pieces of one reading and 14–20 pt between groups. Maps can reach both edges. Use hairlines and whitespace to separate sections. Reserve filled backgrounds for controls and a visual that needs contrast.
- Use the shared [ScoreDial](../../Shared/TileDrawing.swift). Recovery is 1.18 times the side ring diameter. Each ring uses one rounded 4.7% stroke, starts at twelve o’clock and has an 8 pt label icon at standard type size. Keep the center clear around the number. Use a dashed track and a dash for a missing score. Avoid ornamental outer strokes, tick marks, shadows and glows.
- Provide a touch target of at least 44 × 44 pt, even for short zones and partial miles. Preserve vertical scrolling while inspecting a chart. Support VoiceOver adjustment and announce the label, period, value and selected state. Give the user a way to clear a selection. Reflow at large sizes.
- Use brief motion for a changed state. The standard score transition is 220 ms and row expansion is 180 ms. Honor Reduce Motion. Static screens should consume no animation work.

## Data, privacy and speed

Use one measured value, date, unit and comparison period throughout a flow. A missing value gets a dash. Preserve gaps and pauses in routes and traces. Show an estimate as an estimate. Never attribute a recovery change to a cause based on a comparison.

Resolve Today captions from the selected day in the local history index. Small route outlines use a bounded, per-library memory cache. Never request street tiles on Today, Train lists or the run grid. On a saved run, draw the local route first. When previews are enabled, add a muted street image asynchronously. Keep manual full-map access available with previews disabled. The ordinary image export omits route coordinates and private notes. Route files require a separate action. Month images use only aggregate activity counts, durations, volume and distance.

## Before handoff

Review the same screen with normal and accessibility text, missing data, a short and long label, and an earlier day. Confirm dark contrast, units, taps near the screen edges, vertical scroll through charts, offline routes and export privacy. Inspect real simulator captures from the reviewed build. Compare a release build against its predecessor with like-for-like data. Treat simulator timings and device measurements as separate evidence.
