# NOOP interaction design

See the [visual sheet](Brand.html) and [screen and component rules](Brand.md) for current design decisions.

## Identity

The N and P join around an open counter. The two white strokes form one silhouette with no gradients, shadows or baked-in corner radius. The SVG in `NOOPMark.imageset` is the source for the black 1024 px home icon, onboarding and About. The middle optical proof was selected for this build. The 29 pt and 60 pt versions use the same geometry. Inspect both whenever the cuts change. iOS supplies its own masking and appearances, as described in [Apple’s app icon guidance](https://developer.apple.com/design/human-interface-guidelines/app-icons).

To regenerate the opaque RGB asset with librsvg 2.62.1 from the repository root, run

```sh
rsvg-convert -b black --page-width 1024 --page-height 1024 --left 94 --top 315 --width 834 App/Resources/Assets.xcassets/NOOPMark.imageset/NOOPMark.svg -o App/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png
sips -g hasAlpha -g pixelWidth -g pixelHeight App/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png
```

## Decisions from shipping apps

| Product and source | What matters in NOOP | Check |
| --- | --- | --- |
| [Flighty, Ryan Jones](https://developer.apple.com/news/?id=970ncww4) | Show the useful number first. Keep the sample time visible and make a lost connection an explicit state. | Compare an active reading, off-wrist and a suspended app. No decorative trace or inferred progress when data stops. |
| [SmartGym and Citymapper on Dynamic Island](https://developer.apple.com/news/?id=mis6swzt) | The current task determines what gets scarce screen space. A rest countdown takes priority over workout elapsed time, which remains visible. | Test a long exercise name, pause, resume, add 15 seconds and skip. Compact views still need to make sense without expansion. |
| [Hevy’s logging workflow](https://www.hevyapp.com/features/track-workouts/) | Lift uses the last set as a reference and leaves weight and reps directly editable. Save once, start rest, keep the next set within reach. | Check one-handed entry, corrections, switching exercise and resuming a paused session. |
| [Gentler Streak’s team](https://developer.apple.com/news/?id=3m0ht22s) | Explain variation in personal context. Missing sleep and low scores have distinct states. | Never turn an unavailable value into zero or imply an automatic estimate is a medical conclusion. |
| [Things Quick Find](https://culturedcode.com/things/support/articles/2803584/) | Search doubles as navigation. Use the names people see on screen, along with familiar terms. | In Settings, search the visible label for a deep page. Clear search and return using the back gesture. |
| [Linear’s mobile team](https://linear.app/now/linear-liquid-glass) | Favor quick feedback, native gestures and legible controls over effects. NOOP uses solid surfaces and small symbols inside larger touch areas. | Tap, cancel, swipe back, increase text size and try Reduce Motion. Verify that no hidden tab receives the tap. |

## Activity drawings

A planned workout, saved routine or whole session uses an object associated with the activity. The program has 39 workout choices, including Other. Three equipment variations distinguish upper, lower and full-body routines. In Lift, use the existing anatomical illustrations only when a named exercise is visible, such as when checking a set or opening instructions. Keep the transparent edges against black.

- The 48-point originals live in [Activities.xcassets](../../Modules/NOOPLogic/Sources/NOOPLogic/Resources/Activities.xcassets). They retain vector detail and use original rendering. The same package supplies the app and widget.
- [SportArtwork](../../Modules/NOOPLogic/Sources/NOOPLogic/SportArtwork.swift) matches the recorded activity first. Only strength work can use the name of the routine as a hint. Unknown titles get a neutral waveform. The name never changes a saved sport, score, GPS setting or destination.
- Let the name and time wrap before sacrificing a usable control. Decorative drawings leave the VoiceOver order to the text. At large sizes, an agenda row can drop the art to free space. The four tab drawings are paths on a separate 22-point grid with a cached outline and selected state.
- Inspect a plan in Today, Train, Schedule and Set up. Try one day with two plans, a custom name, a blank library and the largest supported text sizes. In the picker, filter by equipment, clear the filter, open instructions and add a movement. Re-selecting the same sport must keep the user's route choice.

## Motion and interruptions

Follow [Apple’s motion guidance](https://developer.apple.com/design/human-interface-guidelines/motion) and the native interaction examples in [Designing Fluid Interfaces](https://developer.apple.com/videos/play/wwdc2018/803/). Keep the selected date, action target and unit stable. Never replay an entrance animation on every sample. A chart cursor updates independently of the underlying day, and an edit should be interruptible without losing a draft. Press-and-hold actions require an accessible way to complete them.

The tab bar keeps both symbol and text weights ready. Selection changes their visibility and exposes a single accessible button per tab. This preserves the lighter inactive labels while avoiding repeated symbol and text layout on every change. Compare rapid taps, keyboard focus and the selected trait after a date change. Measure the whole trip with the [same-history tests](Qualification.md#same-history-measurements).

### Refresh and transfers

On iOS 18 and later, pull down on a day or history screen to draw the ring. One light tap marks 72 points of visible pull. Dragging back before release cancels the request. Momentum alone cannot trigger one. iOS 17 uses native refresh. Keep the rebound under the scroll view’s control so a slow transfer never pins the scores lower on the page.

The small ring in the header means a read or transfer is in progress. It does not estimate how much history is left. Look for a steady battery percentage during a manual sync. Tap through to see how many blocks have actually been saved. A brief local check under 150 ms should not flash the header. Reduce Motion keeps the active arc still. Test a reversed pull, two quick pulls, changing tabs during sync, locking the screen and returning.

### Choices and readings

Trends uses the same drawings in the measure list and comparison picker. Heart rate keeps its range choices beside the chart. Longer choices open a dark list with the current value marked. An action that opens another screen runs after dismissal. Preserve explicit confirmation for destructive actions, along with the system share sheet and date controls.

An upgraded day can have recorded heart rate without an hourly report or daily Stress score. Derive hours on demand for the selected day, in the recorded time zone. Never insert an hourly estimate into the daily series or modify a preserved score. Verify the chart, its spoken time and the empty state on the same history. A live value can paint before storage completes. Start periodic analysis after the corresponding batch is saved.

## Surfaces outside the app

Open the widget and Live Activity previews from Settings to inspect the same views with synthetic readings. The examples are fixed snapshots. The controls in a preview never start a workout, publish a reading, write a permission or request a system authorization.

[Apple’s widget designers](https://developer.apple.com/videos/play/wwdc2020/10103/) and [Live Activities guidance](https://developer.apple.com/design/human-interface-guidelines/live-activities) emphasize one useful glance, with more context at larger sizes. A widget is a time-stamped snapshot. Keep scores, recent vitals and the local Coach brief separately permissioned. The preview and locked states cannot display the owner’s readings. A source change invalidates the previous widget grant before another source can publish.

ActivityKit handles the ticking clocks. NOOP submits measured values with a deadline. When iOS suspends NOOP, [the system controls presentation and delivery](https://developer.apple.com/documentation/activitykit/displaying-live-data-with-live-activities). Verify expiry on hardware under Low Power Mode and while locked. Simulator gallery layouts are a development aid. They do not establish WidgetKit delivery reliability.

## Recording and reviewing an outdoor run

The timer stays first. Distance, average pace and GPS accuracy share a row. The current zone sits next to heart rate. Pausing switches to the recorded average and peak. A pulse expires after eight seconds in a workout. Pausing, losing GPS or losing contact never creates a new value.

One strip covers observed time. Drag horizontally or tap the strip to inspect a zone. Tap the legend to reach even a short segment, or adjust the strip with VoiceOver. Vertical movement still scrolls the page. The highlighted trace uses the recording’s maximum heart rate when available. Missing time stays outside the bar. Whole seconds across the legend sum to the observed clock. The stored measurements keep their fractional precision. Imported WHOOP percentages remain separate and estimated.

Review shows active time, distance, pace and pulse before saving. A saved outdoor run draws the local track above the numbers. A [MapKit snapshot](https://developer.apple.com/documentation/mapkit/mkmapsnapshotter) adds a muted street background when Run map previews is on in Settings → Features. With that option off, only tapping a route requests streets. Today and the run grid use local outlines. Selecting a split clips the track by cumulative distance and does not request another image. Keep the native map attribution visible. Screen and export state belong to the selected workout ID.

The ordinary share image omits GPS locations and private notes. Export route is a separate, labeled action. Check a GPS-off start, a paused gap, a poor fix and a partial final split in both units.

## Workout details and Highlights

Keep Today on its selected date after dismissing a workout. Opening an external link still follows its existing Train route. On a lift, select a muscle group to see the exercises that contributed working sets. A first attempt, warm-up or tied weight is never described as a new weight record. The personal records list separately identifies the earliest receipt at each best weight.

Compare only earlier completed sessions in the same discipline. Suggest the latest run within 15% of distance, a session within 20% of duration for a sport without distance, or a lift with a shared exercise. When no such match exists, suggest the latest earlier workout of that type. Let the person choose another one.

Under Train → History → Highlights, tap or scrub a calendar month to find sessions that started on that local day. Count multiple sessions once toward active days. The month share image includes daily duration, totals and the month. It leaves out locations, activity titles, notes, heart readings and health scores.

## Daily detail

- **Features** in Settings controls plans, Coach, guided breathing and Journal. Hydration, caffeine and mood each turn on Journal. Pausing Journal preserves those choices, existing answers and stacks. Hiding guided breathing keeps the overnight respiratory rate. Sensor access and Coach privacy have separate controls.
- **Today** keeps finished sessions above remaining plans. A comparison after heart rate uses the preceding seven calendar days, with at least four readings after the latest baseline reset. Show recovery differences of eight or more points first, then sleep duration differences of at least 30 minutes. Smaller shifts leave the space free. Tap 14 days to reveal the range and average for each available daily series.
- **Train** groups recorded time by workout type. The slim marker on each bar shows scheduled time. Completion counts linked sessions only. Unscheduled time still counts, and running distance excludes other sports. Moving to a new week collapses the detail.
- **Sleep** groups nights by local wake date. The bars show time in bed, the labels show time asleep, and dashed lines mark average bed and wake times when at least four nights have readings. Inspect one night or open it. Adjusting the Tonight preview changes neither the saved wake time nor any alarm.

## Interpreting longer trends

- **What changed** uses equally long adjacent periods ending on the selected date. Tap a row for dates and sample counts. Each period needs at least four dates and half the period covered. Related patterns compare groups with at least four pairs each. Prior strain uses consecutive days. These are descriptive comparisons.
- **Calendar** pages backward in blocks of up to 35 days. Its list button covers the full selected range. The header offers Coach, sharing and the selected measure’s information. Sensor readings are in that detail. Keep Insights and Fitness age & VO₂ max as separate destinations.

- **Training load** is on Train just below the plan. The blue line shows 7-day load, the dashed line shows 42-day load and the bars show daily strain. Drag to read one date. The next-day slider starts at the selected day’s baseline and changes a local projection only. The comparison needs 14 measured days. A gap of three days restarts the count.
- **Customize Today** can add the 7-day value. It opens the same comparison as Train. The dashboard shares its projection only for the current library, source generation, day, time zone and data revision. When unpinned, Today skips the longer read.
- **Fitness age and VO₂ max** use one 90-day axis. Drag either series to read both values on a single civil date. Missing values stay blank. The age scale compares to the profile age on that date. VO₂ max shading shows the middle 80% of available estimates once there are ten. Historical estimates remain saved even when the profile changes.
- **Recovery calendar** bars fill to the displayed percentage on a fixed track and use the same bands as Recovery. Zero leaves the track empty. Days without readings have no track. VoiceOver reads the score and band. Other readings use their own color. Keep every date available to assistive technology in this bounded, 35-day view. A lazy layout hid offscreen dates in testing.
