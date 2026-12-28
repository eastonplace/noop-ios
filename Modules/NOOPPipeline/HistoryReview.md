# Review earlier WHOOP days

This is a user-initiated, one-time estimate for dates with raw readings and no existing score. Normal scoring still starts at `DailyOptions.modelStart`. Nothing schedules or confirms a review automatically.

1. Check `await source.canReviewHistory`. Use the active WHOOP source and the same local calendar, profile and model start as daily scoring. A paired live BLE source needs a peripheral ID. The attached 2.0.4 database can also verify a registered historical or live WHOOP owner. Unpaired placeholders, inactive tokens and isolated libraries are ineligible.
2. Call `source.reviewHistory(endingOn:days:options:)` with 1–7 complete local days ending strictly before both today and adoption. The end date is inclusive. Review oldest dates first when several weeks are available. Earlier confirmed days can inform a later **explicit review** within the 42-day lookback. Earlier pages never silently change pages already saved.
3. Present every date and its status, including skipped dates. Only ready entries contain a proposed summary. Display `summary.read(.strain)` on the 21-point scale. A measured zero is valid. Keep missing values absent.
4. On explicit confirmation call `source.saveHistory(_:options:)` using current options and the same source. It saves the previewed summaries together as sealed rows. If the source, options, reviewed evidence or protected days changed, discard the preview and ask for another review. Never retry a write from a stale preview.

## Eligibility

- Any existing summary is protected, including a partial, imported, unsealed same-model or aliased legacy day. Standalone 2.0.4 Recovery, Strain or Sleep score series also protect a date. Edited sleep and whole-day dismissals block review on the wake day. Sleep and workout rows, import receipts and pending scoring work remain unchanged.
- The query reads the local day and 18 preceding hours for sleep. Native pulse feeds may be standard, realtime, historical or raw, including matching WHOOP 4 or 5 transport labels. A legacy pulse must come from an attached v62 database and a registered owner. A valid pulse tagged HealthKit, simulator, unknown, another strap family or a synthetic legacy label disqualifies the **whole window**, even beside stronger valid readings. This extra test applies only to historical review. A score-only archive or a Health totals record cannot supply pulse coverage.
- Coverage requires at least 20 distinct valid pulse seconds and 600 covered seconds **within the target day**. The meter adds intervals of 1–90 seconds between adjacent readings. It skips longer gaps and counts no time after the last sample. Coverage can span several segments. Suspect, explicitly off-wrist and out-of-range readings outside 30–240 bpm contribute no qualifying pulse. A 600-row one-second trace spans 599 seconds. A qualifying trace can still represent only part of the day. The calculation still needs a measured Strain or Sleep result.
- `noPulse` means missing or unverified WHOOP evidence. `insufficientCoverage` includes too few readings or no score. Skipped protected days show no coverage because they are never scanned for pulse qualification.

## Effect on the app

Reviewed rows retain the candidate model and carry `DaySummary.isReviewedHistory`. They appear in ordinary day reads and Trends, including averages calculated directly from visible summaries. Automatic daily and wake scoring omit them from rolling history. The review writes no new sleep session. An inferred night remains part of the reviewed report. The user should finish syncing first because a sealed estimate does not update on later imports.
