# Training changes in build 261

Train → Build a training plan previews a repeating weekday template. Choose 1–16 weeks, cardio type, lift routines and available minutes. Time is a budget, not a forced stop. Rotate uses the saved routines in order. The first week starts on the chosen date and includes seven local calendar days. Review before adding. Each workout remains editable. Ending a block removes only pending sessions from today forward.

A newly completed workout gets one booking. Explicit selections win. For an unplanned workout, match the same local day and activity family, prefer the exact routine or sport, then the closest scheduled time. A lift can replace another lift. A treadmill run can count for an outdoor run. Pickleball cannot silently complete a run. Creating a block today also checks today's existing sessions. No reminders or sharing are enabled by the builder.

## Experimental strain model

The underlying 0–21 display curve is unchanged. Recorded intervals use a continuous reserve curve with weights of 0, 0.10, 0.20, 0.30, 0.70 and 1 at 30%, 40%, 50%, 60%, 80% and 90% heart rate reserve. Between those points the slope is constant. The old curve remains in use outside workouts. Reserve uses resting and maximum pulse, so the percentage differs from the percent of maximum used for displayed zones. This is a NOOP design choice for review. It has no clinical validation or established equivalence to WHOOP.

- Only intervals with observed pulse on both ends count. Keep the 90-second maximum gap, 20 distinct seconds and ten-minute minimum coverage. Sort workout intervals once and sweep them with the pulse series. An overlapping second cannot earn extra credit twice. The daily adjustment requires a finished period in the day. Overnight effort retains ordinary pulse credit across midnight and muscular load belongs to the starting day.
- Step and active-energy estimates remain alternate floors. Apply logged non-warmup strength dose once after choosing the highest aerobic baseline. A generic strength timer without sets gives pulse credit only. Strength dose still depends on load, repetitions, movement and effort.
- Never replace a prior model's stored result on upgrade day. Today can show a labeled live estimate for that day when a workout and sufficient readings exist. The saved chart, exports and historical summaries keep their original values. New days use noop3.1-training.1. Recheck on a worn strap before drawing conclusions about individual scores.

See CivilLoadTests and CivilLoadIntegrationTests for reproducible synthetic examples. [WHOOP's description](https://www.whoop.com/us/en/thelocker/how-does-whoop-strain-work-101/) explains nonlinear daily load and logged strength work. It does not publish a conversion from these inputs to a specific score.
