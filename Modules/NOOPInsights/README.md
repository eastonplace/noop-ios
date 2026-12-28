# NOOPInsights

Push `InsightsView(session:date:units:preferences:onJournal:)` from Trends. `preferences` and `onJournal` are optional. Use the current immutable source capability, selected day and display units. The host routes Journal to its existing habit analysis. This module has no cloud, HealthKit, Bluetooth, Coach or device access.

## Mapping

| Fork or Ryan surface | iPhone 3.0 treatment |
| --- | --- |
| Weekly digest and Trends weekly review | Compare the seven calendar days ending on the selected day to the preceding seven. Display coverage for each field. Share only visible weekly averages on explicit request. The date range can include an unfinished day. |
| Insights Hub and experiments | Link to the existing Journal behavior insights. Avoid a second question catalog or experiment state. No causal conclusions. |
| Health Monitor and contributors | Compare a night's HRV, resting rate, respiratory rate, stored oxygen percentage and temperature deviation against the prior 30 days. Use the middle 80% after ten observations. Rank stored Recovery contributions by absolute weighted effect. No classification of disease or optical conversion. |
| HRV history and trend | Offer 14, 30 and 90 day plots of overnight readings. Reuse the saved log-RMSSD trend where available. The seven-measurement comparison differs from the monitor's single-night range. Live HRV capture remains separate. |
| Recovery forecaster | Use NOOPMetrics' shared v1 projection for interactive sleep scenarios. Require personal sleep need, selected-day Recovery and Strain, five Recovery scores and five prior strain readings in 14 days. Use the native 0–21 strain scale regardless of display preference. No score writes, alarm changes or promised outcomes. |
| Recovery by sport (#439) | On opening the detail, one bounded metadata query pairs workout start days to next-day saved Recovery within the selected 90 days after any baseline reset. Repeated sessions count once and mixed sports form one group. Overnight sessions stay unpaired. Show a mean after four pairs. Compare to four or more scored days with no workout that day or during the preceding seven in the window. Show lower and higher whole-day Strain groups only with at least four observations each. Exclude payloads and withhold results if the 2,000-row limit would truncate history. |
| Training load | Reuse saved 7- and 42-day exponentially weighted estimates, measured days, target and signed difference. Chart measured Strain even without a saved estimate. |
| Fitness age and estimated VO₂ max | Show stored 3.0 model outputs, contributions and input coverage. Recognize 2.0.4 `fitness_age` and `vo2max_est` values. Show the estimate date. Never infer VO₂ max from HR alone or fill historical gaps with a newer model. |
| Body clock | Over 14 completed local days, fit a 24-hour sinusoid to hourly HR means using centered least squares. Each hour needs at least 120 readings. At least seven days need 12 covered hours spanning all four six-hour periods. Require amplitude ≥4.5 bpm or ≥10% of fitted center. As in Ryan's CircadianEngine, estimated wake is the fitted peak minus 9.5 hours. Compare with the recorded main sleep window. Show habitual wake separately. No direct circadian measurement or jet-lag advice. |
| Body | Show available weight, waist, body fat, lean mass and BMI. Local dated measurements override source observations for display only. Show configured profile values separately. No automatic changes to scoring inputs or Apple Health. |

## Data boundaries

One cancellable read gathers 90 days of summaries and sleep windows, a compact projection of saved report metadata, any date-scoped body records, and the selected day's optional projected weight. Clock analysis runs only on its detail page, from the store's hourly aggregation path. Days are keyed in the user's local calendar. A missing day breaks the corresponding chart line. Weekly deltas require four measured days in each period. Baseline resets limit personal ranges and the forecast without rewriting saved history.

The only mutations are explicit manual measurement edits in the active source's `insights.body` namespace. Compare-and-set prevents stale overwrites. All dimensions are canonical metric quantities in storage. Removing a manual overlay reveals underlying source values. Local records stay in the app's source library.

## Checks

`swift test -j 2` and `swift test -c release -j 2` use deterministic observations and temporary databases. `swift build -j 2 --triple arm64-apple-ios17.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -Xswiftc -warnings-as-errors` builds the SwiftUI surfaces. Unit tests do not establish rendered layout or on-device accuracy.
