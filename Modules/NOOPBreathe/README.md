# NOOPBreathe

An on-device iPhone breathing trainer. Present `BreatheView(session:pulse:wristCue:)` in a sheet inside a NavigationStack. The host owns Train access, the active session and connected WHOOP. The view never connects to a strap. Pass the latest live `SignalPoint?` for this source and a source-checked buzz action. Return nil while disconnected. The host should dismiss the sheet before switching sources.

- **Paced** has 18 timed patterns plus four quiet timers from the upstream catalog. Drag horizontally on the duration, use the step buttons or adjust with VoiceOver. Choose 1–30 minutes or Open.
- **Resonance** compares three or six paces over 6 or 12 active minutes. At each pace it skips 30 seconds, filters implausible or isolated beat intervals and compares average peak-to-trough heart rate swings. At least 20 clean intervals and three well-covered cycles are required per pace. At least three nonflat scores and a finished test are required to save a personal pace. Ties favor higher RMSSD, then the slower pace. A failed or interrupted test preserves the previous result. No synthetic “personal” fallback.
- **Calm me** uses a visual pulse just below live HR with optional phone cues. It stops after three minutes or on stale or out-of-range HR. It does not request a motor buzz every heartbeat. Wrist cues are opt-in per session, on inhale only in paced and resonance modes, subject to connection and command throttling.

The phone stays awake only while a session is running. The monotonic timer freezes on pause or when the app leaves the foreground. A resumed session counts only active intervals. No catch-up buzzes, background timers or notifications. Reduce Motion switches to a stationary graphic. Optional short interface sounds use the ambient audio category. Pulse expires after 20 seconds (8 in Calm), with 2 seconds of forward clock tolerance. The current RR window uses one transport at a time. Analysis queries committed WHOOP RR for active time only. A short or missing signal yields missing metrics. These are session summaries, not clinical measurements.

The source-scoped `breathe` namespace holds the current calibration and paginated records, committed together. Only a bounded HR trend, session summary and calibration evidence are retained. No account, network, Apple Health export or cross-device preference copy. The UI does not automatically start a session after relaunch.

History totals cover loaded sessions only. New records retain heart rate extrema and count independently of the chart's 600-point limit, active segment count and in-range beat interval count before artifact rejection. Older records omit unavailable evidence. Resonance details show interval and measured cycle counts per pace. Cycles that cross a pause or an interval gap over three seconds cannot contribute to a swing. Per-pace RMSSD also preserves gaps and rejected intervals. Previous results stay as saved.

Run `swift test -j 3` and `swift test -c release -j 3` for synthetic coverage. Build iPhone code with `swift build -j 3 --triple arm64-apple-ios17.0-simulator --sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" -Xswiftc -warnings-as-errors`. Hardware HR freshness, motor timing, audio routing and session behavior during actual iOS interruptions require a separate phone check.

### Reviewing a saved pace

NOOP 2.0.4 `BiofeedbackPrefs` kept only a pace and Unix timestamp on the phone. For the unchanged original library’s first active remembered WHOOP, Breathe offers the dated pace in Paced and Resonance. The six sweep values come from `ResonanceEngine.fullSweepPaces`. Missing, implausibly early (before Unix 1,700,000,000), nonfinite and future timestamps are ignored. Switching sources before review, a pending reconnect, a restored library or an isolated store suppresses the offer.

Use saved pace stores the choice separately and selects that rhythm without starting a session. Dismiss records only the decision. Neither changes the old preferences or invents a session. Concurrent choices use an insert-if-absent transaction, and a 3.0 calibration always takes precedence.
