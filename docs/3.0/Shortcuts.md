# Siri and Shortcuts on iPhone

Find **Siri & Shortcuts** in NOOP Settings. Search for “Siri”, “buzz”, “GPX” or “noop_sync.txt”. The Shortcuts link opens Apple’s action browser. Opening the guide alone runs no action.

## Export a WHOOP text file

1. In Shortcuts, add **Export WHOOP Readings as Text** under NOOP.
2. Pick heart rate, HRV, steps or all three. The default is heart rate for the last complete 15 minutes. For a longer range, supply Start and End within the preceding seven days.
3. Unlock the iPhone and confirm this export. Review which later Shortcut actions will receive the file. NOOP returns an in-memory plain-text file named `noop_sync.txt` to the calling shortcut. Saving or sending the result requires a downstream action.

The action reads the selected WHOOP history on the iPhone. It rejects demo mode, a changed source, a disconnected restored library awaiting approval, missing eligible readings, and ambiguous repeated local timestamps. It never uses Apple Health or a computed source as a fallback. No file path, saved permission, background task, automatic Health write or persistent export cursor is involved.

**Retries can produce duplicate entries.** When chaining exports, retain the last successfully processed End in your shortcut and reuse it as the next Start. Choose quarter-hour boundaries. Start rounds up and End rounds down so that only complete windows inside the request are included. A step delta needs two counter samples in the request. The first sample establishes a baseline.

### Format

UTF-8, no header or trailing newline. Each line represents one nonempty 15-minute window in chronological order. Columns are mean pulse in whole beats per minute, RMSSD in milliseconds to one decimal place, observed step increments, and window start in local time. Unselected or unavailable readings retain their empty column. Synthetic examples follow.

```text
61,40.0,,2025-01-01 00:00
,,4,2025-01-01 00:15
```

The format has no UTC offset. During a backward clock change either occurrence of a repeated timestamp is ambiguous, even if only one contains data. Select ranges outside the repeated period. Spring clock changes skip nonexistent wall times.

## Other actions

- **Daily Reading** returns saved values for one local day. Missing readings stay unavailable. **Open in NOOP** opens an editor or the active session without starting a recording.
- **Sync WHOOP History**, **Buzz WHOOP** and **Mark a Journal Moment** request foreground confirmation. Device commands require the selected verified WHOOP. The sync response confirms a request, with progress shown inside NOOP.
- **Ask Coach** and the Lift, morning, evening, weekly, activity and sleep prompts open unsent drafts. Send is explicit. A staged question expires in two minutes, is consumed once and does not survive app termination.
- **Export GPS Route and Heart Rate** checks the latest 60 receipts for a route. The GPX or FIT file can contain precise locations, timing, elevation and heart rate. Export requires confirmation and rechecks the route identity and source.

## Audit and release checks

The original upstream audit predates `daced6f`, which added the confirmed text-file action. Ryan’s pinned iOS tree at `2a1de76` uses a Documents file, background transitions and a watermark in `Strand/Data/ShortcutHealthExport.swift`. NOOP 3 retains the row format and hands the file directly to a user-invoked action. A shortcut written to read an existing Documents file must use the action’s returned file instead. Ryan also supports background strap sync. This branch retains foreground confirmation for device actions.

Run the native `ShortcutTests` and `ShortcutSyncTests` against synthetic libraries. Include cancellation, source changes, eligibility, output bytes, counter wraps, exact seven-day bounds and both clock changes. Separately verify Settings search, Shortcuts discovery, Siri phrases and Apple’s confirmation prompts on a test installation. For file handoff, inspect the output with Quick Look and synthetic data. Never infer a downstream import or physical strap result from the action returning successfully.
