# NOOPJournal

The host presents JournalView inside its sheet NavigationStack. Supply a source-bound SourceSession, the behavior date, the local DayClock and optional DisplayUnits. onSaved receives the committed day. Loading and saving are explicit, with no network or third-party dependencies.

## Date and value contract

An entry about behavior day D has the next wake day D+1 as its database key. Use JournalQuestions.entry(for:session:clock:) to calculate this with the calendar across DST. JournalQuestions.totals returns only available values, with water in mL, caffeine in mg and mood on a 1–5 scale. A drink with no dose does not contribute a guessed amount. Explicit No and numeric zero count as answers. Skip keys beginning with noop.3/journal/ when ranking habits. These metadata keys hold mood, tags and timestamped intake details.

## Drinks

Tap the amount beside Water or Caffeine to add a drink to today's draft. Tap the row to review or correct individual entries. Past dates open the editor. Undo reverses the last drink change while retaining other answers and notes. Apply returns edits to the draft. Save commits the day.

Long-press a quick amount or open the sliders beside Habits to change defaults for the current library and source. Water uses mL internally with 29.5735295625 mL per US fluid ounce. Changing only the time preserves the stored amount. Caffeine defaults to time only until a dose is specified. Relative times stay on the selected calendar day, including during daylight saving changes.

## Data protection

The original live v2 source alone can use phone-wide question preferences and intake logs. Restored libraries use their own stored preferences, answers and drinks. Their original paired source can still read archived SQL stacks, mood and hydration totals. A saved catalog uses the journal namespace and catalog.v3 key, and preserves exact question keys when labels change. Each edited entry merges disjoint changes against its last snapshot and commits via source-scoped compare-and-set. Overlapping changes are rejected. Independent drinks merge by identifier, and explicit clears prevent legacy data from reappearing. An inconsistent historic water total stays authoritative until the user reconciles it. The day editor and catalog have separate Save actions.

## Interpretation

Quick log and note matching produce local proposals that require review. Insights use only saved Yes and No days with matching next-morning scores. The comparison requires at least five entries per group in 90 days. The app displays descriptive differences, standardized differences and approximate unadjusted probabilities, with an association caveat. The optional caffeine estimate uses logged doses and a 5.5-hour half-life.

Run `swift test -j 2` here and build the package for a generic iOS Simulator to include the view code. Tests use temporary synthetic data and isolated defaults.

JournalQuestions.hasLog distinguishes a real check-in from an empty legacy suppression marker. Use JournalQuestions.series for hydration, mood and caffeine Trends instead of repeated day reads. It loads the selected range with one journal query, a metric query when needed for v2, and at most one caffeine list decode.

The open Journal sheet keeps a source-checked catalog and its visible sections across date changes. Saving the question list rebuilds the projection and verifies the original blob. Reopening the sheet refreshes imported questions. The synthetic catalog test compares filtered and cached group lookups over 600 questions, verifies display order and isolation across sources. It measures lookup cost only.
