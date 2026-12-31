# NOOPBluetooth

An iPhone WHOOP 4 and 5/MG transport. No server, generic wearable scanning, vendor login, bundled secrets, or hardware access in tests. macOS builds exist for local tests.

## Integration

- Create one main-actor `StrapClient(commit:)` for the current source. Init is inert. Observe `events` from one consumer for presentation. Its newest 256 events are buffered. Only call `start(savedID:)` after the user chooses Bluetooth, or at restoration with their saved peripheral ID. `scan()` is an explicit 20-second scan filtered to the two WHOOP services. Set the Bluetooth purpose string and bluetooth-central background mode in the app.
- Restore ID `com.openwhoop.ble.central` continues the previous app. A restored peripheral must match the selected UUID and pass service discovery and verification again. `activeID` is present only for a verified connection, including during sync. Standard 2A37 readings can arrive earlier. They do not authorize controls.
- Keep the storage session immutable for this client. Throw on a stale source or any failure to persist a batch. The callback can run concurrently for live and history. History needs atomic, idempotent retention of **all** original frames, samples and the opaque eight-byte end token. Deduplicate with the peripheral and complete framed bytes. The decoded cursor alone wraps. Never use the lossy UI stream to acknowledge storage.
- If the workout draft has not been restored yet, call `holdAutomaticHistory(true)` before the first suspension after binding. Apply the restored workout state before releasing the hold. This gates manual and automatic starts across reconnects while retaining live readings and battery updates. It never upgrades an isolated client or aborts an already active transfer. A missed initial catch-up can start when the workout ends, including in background.
- Forward foreground/background and workout state. Automatic offload runs after verification, then opportunistically while iOS permits. Manual sync coalesces. Inactive history stops with bounded retries. No guarantee of background execution or cross-disconnect hardware replay. Explicit HR broadcast preference is scoped to the selected device.
- Before activating another source, call `try await client.quiesce()` while the old storage token remains valid. This disconnects, blocks scans and reconnects, and waits for all accepted live samples. A failed batch keeps its exact identity and place ahead of queued readings. Retry with the same client and token. If abandoning the switch, call `client.resumeAfterQuiesce()` on that client and explicitly reconnect. New live input will also retry a failed batch. Cancellation waits for the writer, then throws. Never activate on failure. The queue is memory-only. History uses separate durable acknowledgement rules.
- Alarm dates are absolute one-shot seconds. Re-arm repeats in the app. Confirmation requires a sane clock reply, transport completion and exact readback. Clear only slot 1 on 5/MG. Zero time on those devices can also mean a failed read, so clear remains unverified. The app should offer a local reminder fallback. Buzz, confirmed storage and actual motor execution are separate outcomes.

## Evidence and boundaries

Based on 2.0.4 operational behavior, the draft broadcast/clock changes and Ryan's `docs/PROTOCOL_TRANSPORT.md`, `PROTOCOL_ALARMS.md` and `PROTOCOL_WHOOP4.md`. The OS owns pairing. 5/MG format 1 requires confirmed protected writes, all four notifications and a matching successful GET_HELLO. Result 2 is pending per the newer contract. Legacy firmware returning only pending, a zero body, or an unrecognized revision does not unlock controls. Unsupported outer formats, invasive cursor changes, experimental recording controls and proprietary firmware operations are intentionally unavailable.

Each characteristic has its own bounded CRC deframer. History admits one START followed by multiple ENDs, retaining the session START with each replayable block. A repeated END can be acknowledged again only after that token was committed in this connection. Special boundary tokens fail closed. An open block cannot succeed through COMPLETE. Maximum 4 MiB or 4,096 frames per block. A damaged packet, incomplete block, timeout, stale generation or failed save cannot authorize a trim.

`StrapReplay.decode` accepts ordered whole validated frames. `StrapWaveform.decode` offers passive 5/MG raw optical, IMU and ECG samples. The history decoder preserves unsupported records verbatim in the durable batch. It excludes untrusted timestamps, including uptime without a wall-clock anchor. HR is bpm, RR is milliseconds in wire order, motion is g, and 5/MG v18 steps are an approximate cumulative wrapping counter. Uncalibrated optical, temperature and respiration fields stay raw. No diagnostic interpretation, unverified oxygen percentage, or inferred waveform HR enters scoring.

## Local checks

Run `swift test -j 3` and `swift test -c release -j 3`. The mock radio covers protected-session proof, ownership, alarms, callback order, storage stalls, retries, redelivery and corrupted blocks. Fixture provenance is in WireTests. No physical strap is used. Pairing, real firmware replies, alarm execution, RF performance and iOS restoration under suspension still require hardware acceptance.

On a Mac with the reference commit, run `Benchmarks/compare.sh`. It extracts only the old protocol package into temporary storage and compiles both versions optimized. The workload is 256 CRC-valid v18 records with distinct synthetic seconds in a single block. It checks HR and times, RR, temperature raw, activity, counter, gravity and sleep state before timing. The baseline parses and extracts streams. The replacement validates, deframes and decodes a replayable batch. This measures host decoder time only. It excludes BLE, persistence, UI and background scheduling.

Run `bash Benchmarks/delivery.sh` to compare the first 3.0 delivery queue at `1d4bab4` with this checkout. The synthetic radio replays bursts of 128 live readings and complete blocks of 4,094 repeated fixture packets plus START and END. Each variant warms up four times and measures 31 trials. Receipt time covers notification handling on the main actor. Wall time and process CPU continue until the in-memory store receives the batch. Scheduling and machine load affect these medians. The benchmark excludes Bluetooth hardware, database I/O and rendering.

On the development Mac, one release run produced these median milliseconds. Elapsed time varied between runs. No device or app-wide speed claim follows from the queue comparison.

| Burst | Version | Main actor receipt | To in-memory commit | Process CPU |
| --- | --- | ---: | ---: | ---: |
| 128 live | 1d4bab4 | 0.063 | 0.111 | 0.136 |
| 128 live | grouped by connection | 0.087 | 0.148 | 0.141 |
| 4,094 history | 1d4bab4 | 2.627 | 3.499 | 3.461 |
| 4,094 history | retained frame arrays | 2.480 | 3.242 | 3.216 |

## Background and control receipts

Live writes coalesce a burst on the same connection into a single batch. The queue accepts 256 pending observations in addition to the single in-flight write. A reconnect creates a new batch even for the same peripheral. A delayed save error from an earlier connection cannot update the new session. An overflow disconnects to allow a history retry. This cannot recover values that the strap never retained.

The history receiver retains validated byte arrays until an off-main task decodes the block and prepares durable frame data. During long transfers only a confirmed acknowledgement for a new committed token renews the two-minute background or ten-minute foreground progress watchdog. A 60-second idle deadline tolerates WHOOP 4 inter-block gaps. The watchdog sleeps until the earlier deadline and recalculates on background changes. Unsolicited WHOOP 4 type-43 live raw frames never enter an offload or refresh the deadline. Retries after a stall run after 5 and 30 seconds. A confirmed newer sensor timestamp restores the retry budget. No synthetic cursor or automatic trim is used. System suspension can still interrupt a transfer.

Install `onSyncProgress` with a weak host reference. The main-actor callback reports a transfer ID, device ID, distinct block count, decoded sample count and latest sample time after successful storage and ATT acknowledgement. A retransmitted token cannot advance these counters. Counts restart each attempt and can overlap saved data. They do not certify inserted row counts, the remaining backlog or the device's physical boundary. Only `.synced` means the current attempt reached COMPLETE. Treat a disconnect or a switch to another device as retirement of its progress.

A host background refresh can call `syncIfDue()` and an explicit user action can call `sync()`. The returned Boolean and `syncPending` indicate scheduled or active transfer work only. Use the verified device’s `synced` event for actual completion. Time out waits when a lease expires. An attempted reconnect can return false while iOS connects.

## Brief link losses and suspension

A link that drops within 30 seconds of verification counts toward a short-link streak. The first loss retries after two seconds in the foreground or immediately in the background. Further brief losses wait 4, 8, 16, 32 and then 60 seconds, capped at 8 seconds during workouts. Verification alone does not erase the streak. A link lasting at least 30 seconds, explicit disconnect or manual reconnect resets it. This uses monotonic time and keeps the existing pre-verification rules separate. iOS suspension can delay retries. The thresholds are conservative app choices pending field testing.

Call `await flushLive()` before suspension. It joins the current writer or starts one attempt with a previously failed batch ahead of any queued readings. A true result means the writer returned successfully or no work remained. A false result leaves the failed batch in memory. The caller can retry explicitly. No retry loop, independent database check, history request or history acknowledgment occurs. Cancellation cannot discard samples, but termination can still lose queued data. Keep using `quiesce()` before switching sources. With `allowsHistory: false`, a missed live reading cannot be recovered by offload.

The references are Ryan’s `Strand/BLE/BLEManager.swift` at `2a1de760` (short-link loop detection and `flushStandardHRForLifecycle`) and 2.0.4 at `7130e770` (post-connection loop handling). This implementation uses bounded delays for both families and retries only through the original source’s commit callback.

`setSyncPolicy` changes the existing polling timer. Use `client.backgroundMinutes` on a verified connection for opportunistic system requests. Foreground polling starts at three minutes. After three completed attempts with no decoded samples the periodic interval doubles, then quadruples, capped at one hour. Manual sync and reconnect bypass the delay. A workout checks for a stale HR stream every 30 seconds, keeping its battery request interval at three minutes. Automatic maintenance avoids interrupting history. A new connection owns its battery and charging observations.

WHOOP 4 percentage uses verified command replies and complete, recent event 3 payloads, including newer readings delivered inside an offload. It ignores the standard service's known 100% stub. A 5/MG attempts the standard 2A19 read after verification. A missing or failed read can fall back to the existing battery command. Fresh live charge edges (7/8 and 5/MG pack 21/22) and the 4.0 event flag inform `isCharging`. Charge evidence expires after 15 minutes. Fresh positive evidence suspends only the low-battery delay. Hourly mode still applies. No new background task or firmware mode is introduced.

### Background connection handoff

Following 2.0.4 `BLEManager.handOffArmedReconnectForBackground` and the targeted connection path in Ryan’s `2a1de760`, an ordinary first reconnect waiting on a foreground timer hands the selected target to CoreBluetooth when the app leaves the foreground. Repeated short links and failed verification keep their delays. Only a pending connection to that target waits without a deadline in the background. Discovery and verification get a fresh 45-second deadline when the link connects, even after restoration. Foreground waits and service-filtered lookup of the selected identifier remain bounded. User disconnect, power loss and source changes retire the attempt. iOS controls when callbacks run and whether a suspended app wakes.

A fresh broadcast start requires a verified link. An earlier choice follows an automatic reconnect only within that client and selected device. Stop can supersede that choice while offline. Observe `broadcastStatus.detail` after explicit on or off requests. Only the latest request can update this receipt. A sent request has a matching ATT completion. A negative response clears the intent for subsequent reconnects. The recipient must independently verify actual broadcast. Explicit disconnect clears the receipt.

Behavior references include the pinned 2.0.4 `BLEManager.isOffloadFrame`, `FrameRouter.dispatchLiveBatteryIfFresh` and `Whoop4LiveBatteryEventTests`, plus Ryan's `BackfillPolicy`, `FrameRouter` and transport contract. The synthetic radio checks delayed range replies, reconnect generation, retry and callback ordering. It does not validate physical delivery, firmware-specific reply variants, real charge accuracy or the remaining depth of an interrupted backlog.

### Connected without live heart rate

The family windows follow the BLEManager silence thresholds in Ryan’s `2a1de760` and 2.0.4 `7130e770`. Here the advisory measures time since verification or the last live pulse without an explicit off-wrist flag. It appears after two minutes on WHOOP 4 and ten minutes on 5/MG. A single continuous-clock deadline rechecks the latest reading on wake, including after suspension. Wall-clock changes do not affect it. iOS suspension can delay display.

The advisory never forces a disconnect. The app hides it during sync and known off-wrist periods. An explicit retry requests realtime data once on the verified owner when history is idle and no equivalent command is queued. Only a new pulse confirms recovery. After 15 seconds without one the advisory returns. Routine stream maintenance remains independent. Diagnostics recognize timeout, connection failure and disconnect by fixed labels and discard system descriptions and identifiers.

### Power and workload replay

Run `Benchmarks/power.sh` from this package in a checkout containing `3b7d0f7`. It compares that revision and the working tree sequentially with the same Release Swift host fixture and no Bluetooth hardware. It leaves temporary builds and logs at the printed scratch path.

A workout start reuses an in-flight request or the same verified link's proprietary pulse received within two seconds. Standard HR alone cannot suppress the request. Off-wrist and reconnect clear the evidence. No sync interval, battery schedule, stale-stream retry, stored setting or strap mode changed. The app can distinguish a blocked history wake from an eligible link via `backgroundHistoryEligible`.

The fixture verifies the full command sequence for connect, fresh pulse, workout start, drop, reconnect, new pulse, late old-link callback and a maintenance tick with stale live HR and battery due. Both versions stored both valid samples and sent the same battery refresh and recovery request. Only the duplicate realtime enable disappeared.

| Host workload | Baseline | Candidate |
| --- | ---: | ---: |
| WHOOP 4 mock writes / payload bytes | 17 / 234 | 16 / 222 |
| WHOOP 5/MG mock writes / payload bytes | 15 / 256 | 14 / 240 |
| Standard HR, 2 bytes, CPU ms per 32,768 | 2.429 / 2.312 | 1.144 / 1.145 |
| Standard HR with two RR intervals, 6 bytes, CPU ms per 32,768 | 3.377 / 3.414 | 2.047 / 2.057 |

The last two rows show one run's medians for the 4 and 5/MG device labels respectively (same standard parser). Each median uses 15 measured trials after 4 warmups and checks summed BPM and RR. A preceding run also improved in all four cases. Direct reading of the notification avoids an intermediate byte array. A separate frame-buffer experiment slowed split packets and was discarded. Timings are local process CPU for this small parser alone. Payload bytes exclude Bluetooth overhead. Neither metric measures battery life or app-wide CPU.

### Measure daily traffic without activating the radio

`client.workload` is a main-actor snapshot. Read it on demand. `resetWorkload()` clears only the counters. No payloads, identifiers, wall dates or measurements are retained in this ledger. There is no persistence, timer, notification or observable per-frame update. Automatic reconnect keeps the totals. Choosing another device, reconnecting manually after disconnect, or replacing the client starts a new series.

- Elapsed time includes offline periods. Connected time covers the verified link. Syncing time is a subset spanning transfer setup through completion, including any wait for storage and acknowledgement. Short intervals accumulate before truncating to whole seconds. These are app-observed intervals, including time before iOS reports a suspended link's loss.
- Writes and written bytes count application command submissions, including retries and ACKs, before confirmation. Realtime requests are a subset. Standard battery reads count actual 2A19 read calls separately. Received values and bytes count current-link characteristic payloads reaching the client after identification, including invalid data and partial packets. Standard values and bytes are the 2A37 subset. These totals exclude discovery, subscriptions, Bluetooth packet headers, radio retransmits and other applications.
- Live samples count accepted observations before storage. Historical samples and blocks count distinct confirmed tokens within each transfer after durable commit and write completion. Neither total deduplicates observations across different streams or transfers. Failures include interrupted transfers and lost links. An explicit disconnect is not a failure. Event counts are since reset, so an open sync can finish without a matching start in that window.
- For actual discharge comparisons, use separate matching periods on the same strap and firmware, noting the start and end charge, elapsed and connected time, workout time, reconnects, and delivered sample counts. Avoid charging across either period. Compare several windows with similar usage. A restarted process breaks the series. The counters cannot attribute battery usage to NOOP alone.

#### Repeatable modeled day

Run `bash Benchmarks/day.sh` in a checkout containing `225ccb5`. It compares a pre-instrumentation build and the current sources with the same Release host harness. Both variants use default background cadence and force one interrupted history attempt followed by reconnect, a retired-link callback and a retry. The harness advances due-state inputs directly, assuming iOS permits every maintenance opportunity. A streaming day sends a synthetic 2A37 and proprietary pulse each second in 100-second bursts and a history block per poll with one repeated published fixture per elapsed second. A silent day has no pulses or historic observations and exercises the existing empty-transfer delay and stale-stream requests. 5/MG advertises a mock battery profile. The harness counts profile calls without fabricating battery replies. Neither simulation models ATT fragmentation, actual RSSI, OS suspension, the database or real time spent on air.

| Scenario | Completed | Writes | Written bytes | Battery profile calls | Received payload bytes |
| --- | ---: | ---: | ---: | ---: | ---: |
| 4 streaming | 96 | 303 | 4,434 | 0 | 10,718,496 |
| 5/MG streaming | 96 | 300 | 5,584 | 98 | 12,974,924 |
| 4 silent | 28 | 99 | 1,218 | 0 | 308 |
| 5/MG silent | 28 | 96 | 1,552 | 30 | 3,132 |

The replay advances the quiet stream's 30-second rearm cooldown with the same clock as history and battery requests. Leaving it on host time previously suppressed 26 quiet rearms across the two links in the compressed replay. With no fresh battery notifications, every modeled interval must issue one battery check, one history request and exactly one stream rearm if silent or none if streaming. The harness also requires 96 streaming ACKs, no empty-transfer ACKs and an exact reference diff for all four scenarios.

Both versions matched completions, writes, written bytes, battery profile calls and stored sample counts (172,800 live and 86,400 historical per streaming scenario). Only the instrumented build reports incoming bytes. In one run, median process CPU for 12,800 live callbacks was 8.209 → 7.734 ms on the 4 fixture and 7.609 → 7.542 ms on 5/MG (4 warmups, 15 trials). Treat differences this small as noise. No battery improvement is inferred. A small command can initiate a large transfer.

For context, 2.0.4 `Strand/BLE/BLEManager.swift` at `7130e77` (keepAliveFire, lines 4335–4388) and Ryan's version at `2a1de760` (4820–4945) use 30-second keepalive opportunities, conditional live rearming and roughly minute-scale WHOOP 4 gauge checks outside history. These are source comparisons only. The replay preserves the existing 3.0 behavior. Dropping a stream, suppressing battery observations, omitting ACKs or delaying a sync would change coverage.

#### Battery freshness and transfer cadence

A single maintenance timer tracks separate monotonic deadlines for battery freshness and completed history. A verified battery update covers the next gauge interval. A sync cannot indefinitely postpone a due gauge, and a fresh gauge cannot postpone history. An automatic gauge check can join a history wake up to five seconds later. Active transfers defer automatic reads until completion or failure. Explicit refresh still works immediately.

Run `bash Benchmarks/cadence.sh` from this package to compare against `4addd84`. The fixture injects 12 due maintenance opportunities after startup. With no fresh readings, both revisions requested battery 12 times and wrote 36 commands on each family. With eight fresh observations, checks fell from 12 to 4. WHOOP 4 command writes fell from 36 to 28. WHOOP 5/MG used eight fewer profile reads with 36 writes unchanged. Every run completed 12 transfers with 12 ACKs and saved 12 historical and 12 live samples. This measures synthetic command volume. It does not measure iOS wake timing, radio airtime or strap battery life.

Each `StrapEvent.battery` carries a `StrapBattery` snapshot with the accepted observation date, level and charging state at acceptance. A missing or expired charge report stays unknown. Check `client.isCurrent(reading)` before presenting a reading or acting after an await. It verifies the same active link, including across reconnects to the same device. Consumers still check date order and alert freshness separately. Detached fixtures never pass the live-link check.

#### Automatic heart rate in 3.6.0

A verified WHOOP 5.0 or MG starts each connection live. Before NOOP can pause the proprietary stream it requires two completed transfers. Each must have at least a minute of continuous pulse data with usable beat intervals, end within a minute of the phone clock, and continue the prior transfer when there is one. Coverage advances only after storage succeeds and Bluetooth confirms the block acknowledgement. Empty transfers and repeated ENDs cannot establish coverage.

An eligible connection requests a timed wake opportunity every three minutes for two hours. NOOP waits for both a matching successful command response and an on-time event on the event channel. The [command layout](https://github.com/OpenStrap/protocol/blob/cb4248de416ff69ab2513e6367776eb2fe49338d/lib/src/commands.dart#L198-L231) and [event numbers](https://github.com/OpenStrap/protocol/blob/cb4248de416ff69ab2513e6367776eb2fe49338d/lib/src/constants.dart) come from OpenStrap. A prompt does not acknowledge data or advance the existing sync schedule. The default background interval remains 15 minutes. Renewal requires fresh evidence with live capture on.

A missed prompt, failed save or loss of coverage during a pause restores live requests for that link. iOS can defer timers until the next wake. Workouts, spot checks, app requests for live readings and Always Live override automatic pauses. WHOOP 4 and isolated libraries stay live. Standard Bluetooth heart rate remains subscribed, and all incoming readings still reach the writer. Bluetooth activity measures observed traffic, including overlapping streams, without inferring power consumption.

For hardware validation, compare matched days in Always Live and Automatic on the same strap. Record sync starts, completions, interruptions, heart rate and beat coverage, overnight gaps, live seconds, standard updates and battery decline. Include a locked phone, a disconnect and catch-up, a workout and a manual refresh. Verify saved history after relaunch. Check coverage before comparing drain. Simulator tests cannot prove firmware behavior, locked-phone delivery or savings.
