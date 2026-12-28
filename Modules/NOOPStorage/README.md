# NOOPStorage

Swift 6, iOS 17 and macOS 14. One HealthStore actor owns the SQLite connection. Use a dedicated Application Support directory named NOOP3 for the new database and pass the optional original OpenWhoop/whoop.sqlite separately. Never use an empty fallback on an open error. A missing legacy file on a previously migrated store is an error.

## Recovery and continuity

- The v62 database from 2.0.4 (7130e770) stays authoritative for older data. Open uses SQLite mode=ro with WAL awareness. The new database has application ID 0x4E4F4F33 and user version 1. Initialization checks legacy identity, version, migration marker and pending transition or erasure work. An unsupported file, duplicate active device, identity mismatch or a detected concurrent legacy writer fails closed. Do not run the older app as a writer once upgraded. The quick open checks do not scan billions of bytes for damage.
- Only the small registry is migrated in restartable 64-row transactions. A source and its continuation commit together. The final transaction verifies counts and selects only the old active WHOOP. There is no inferred first device and no rewritten sensor history. Back up before a real upgrade. A rollback can reopen 2.0.4 with its original data but cannot see later 3.0 additions.
- The original device namespace and its -noop computed namespace remain distinct. A computed daily score wins when both exist. Use legacyDays for the exact namespace including metricSeries. Storage preserves the original 0–100 strain scale, version and local Gregorian day. New date keys retain the supplied zone ID. Historical rows with no zone stay unzoned. Sealed days, legacy days and a different scoring model cannot be silently overwritten.
- Edited sleep uses the original start key plus the corrected start. Detection cannot replace a correction or exact deletion. A dismissed day can also be suppressed using the sleep.dismissed namespace. Publication can replace prior generated main nights by explicit start only. A deleted workout has a tombstone. Attachments such as GPS data are separate from list headers. Use includePayload=false for lists.
- All source writes check store identity, active ID and generation in the transaction. Delayed callbacks from an earlier connection, including A → B → A, cannot write with an old token. Receipt ID collisions with different contents fail. An ACK is valid only after ingest returns. Pending receipts, raw packets and cursors survive relaunch. publish checks the user edit revision, writes the scoring result and clears only its input receipts together. Short-lived analyzed receipts without raw data or a cursor can be pruned separately.
- Sensor bounds are half open. RR retains transport, beat ordinal and suspect flags. WHOOP 4 selection uses complete UTC hours before clipping. WHOOP 5 uses the requested window and can flag filler beats when HR arrives later. Raw values stay available. Heart chart buckets keep one valid, non-suspect observation per second in 30…240 bpm, preferring measured historical data over optical estimates. They report count, min, max and weighted mean. Whole-minute bins starting on minute boundaries use indexed rollups with an exact trailing edge. New writes recompute only touched minutes, legacy-only minutes use a bounded single-source RAM cache. Empty bins are omitted.
- The SQLite connection uses WAL, FULL synchronization and secure deletion. iOS uses completeUntilFirstUserAuthentication. deleteSource cascades native data only. Legacy devices are protected against misleading partial erasure. A complete device wipe must account for both files, their journals, exports, backups, app preferences and any linked HealthKit records. Secure deletion cannot revoke user-saved copies or promise physical flash sanitization.

## Interrupted 2.0.4 upgrades

Use `HealthStore.inspectLegacy(at:)` for a standalone diagnosis on a local APFS volume. It inspects private copy-on-write clones of the main file and any WAL, checks file identity and change times across cloning, then discards them. It fails if the files are changing or cloning is unavailable. It neither creates sidecars beside the original nor starts a migration. First launch runs this private check before creating a sidecar. After a successful check, it independently verifies the live read-only SQLite attachment. The private review and attached store must agree on database ID, device registry and transition resolution before creating the 3.0 schema. An already-open library also verifies the selection file still identifies its store before updating reconnect consent or publishing a restored library. SQLite can create a shared-memory index and a missing empty WAL while opening a checkpointed original. No v2 table is updated.

`openSelected` returns a store with `legacyUpgrade` when an archive is attached. On unsafe states both APIs throw `LegacyUpgradeIssue`. Show its `title` and `guidance` with a retry option. Keep the installed app and both libraries intact. `categories` and `retryAt` describe legacy Health cleanup and its recorded eligibility, without scheduling new work. On a device already running 3.0, a separate compatible recovery build may be needed to finish v2 deletion. Retrying in 3.0 only checks again.

| Previous state | Upgrade behavior |
| --- | --- |
| No unfinished mutation | Retain the registry's active WHOOP, its logical ID and optional peripheral UUID. The registry is authoritative. A nil UUID requires an explicit binding decision. |
| Version 2 planned or prepared device change | Require agreement with the prior active ID, keep that selection, and require an explicit reconnect. |
| Version 2 committed change with old workers still pending | Validate commit payload, active selection, lineage, cursor epoch and archive status. Use the committed owner and require an explicit reconnect. |
| Uncommitted deletion or ambiguous, conflicting or incomplete evidence | Block opening and exporting. Leave all records in place. |
| Committed deletion | Require all four matching Health categories complete, including after a transition was marked complete. Pending work, leases, authorization deferrals and quarantine each block opening. |

The 2.0.4 SourcePrivacyCleanupBackgroundTaskRegistrar drove bounded Apple Health work separately from the transition journal. Version 3 does not consume these jobs, mark them finished, or grant Health access. Archive verification checks the actual exported snapshot again before publishing or restoring it. `requiresReconnect()` stays true after a recovered transition until `allowReconnect(for:)` follows a deliberate connection request. A persistent digest of the original device identities, status, peripheral UUIDs, lineages and cursor epochs prevents accidental reuse if 2.0.4 changes a source between launches.

### Starting separately after an interrupted deletion

When `issue.canStartIsolated` is true, the UI may offer a separate empty library with explicit confirmation. `HealthStore.startIsolated(under:confirming:)` requires a first upgrade with no native sidecar or selection, repeats the private preflight and checks the reported issue again. Conflicting transitions, damaged schema and ambiguous device ownership stay blocked. This does not finish the original deletion or change Apple Health.

A fresh store UUID and selection that requires manual reconnection publish together by an exclusive rename to `NOOP3-Isolated`. A crash before publication can leave an ignored empty staging directory. After publication, startup only accepts the isolated store. A missing pointer, unexpected legacy reference or identity mismatch fails closed. Switching and restoration are unavailable. Keep the original database, sidecars and cleanup instructions intact for a compatible recovery build.

Use `isolatedLibraryExists(under:)` before loading preferences and `store.isIsolated` after opening. The host must keep defaults separate, disable legacy imports and Health access, and leave external sharing off until explicitly authorized. Use `swift test -j 2 --filter 'isolatedRecovery|v62Preflight'` for synthetic v62 startup, correction, Lift payload, WAL and interruption checks.

## Access to all 2.0.4 domains

The HealthStore typed APIs cover the sources, streams, events, daily series, sleep, workouts, Lift receipt envelope and journal. Extra tables stay in their original schema. For an offline investigation, verify a user-authorized backup first and open only its whoop.sqlite using sqlite3 -readonly. Use .tables and .schema TableName to discover the exact fields. Preserve device IDs and original composite keys when reading. No production SQL console is exposed.

| Domain | Read path |
| --- | --- |
| Original sensor and raw history | samples, scoringRR and events plus hrSample, ppgHrSample, ppgWaveformSample, rrInterval, battery, gravitySample, respSample, skinTempSample, sleepStateSample, spo2Sample, stepSample, rawBatch, event and historicalMappedRawFrame |
| Readiness, sleep and training | legacyDays, legacyMetric, sleep and workouts plus dailyMetric, metricSeries, workout, sleepSession, sleepRecoveryDailyOverride, sleepRecoveryAttempt, strainV2Shadow, labMarker and liveSession |
| Journal, water and coaching | journal and journalDayNote with noop-journal fallback, hydration in metricSeries, coachingBehaviorMembership, coachingBehaviorSet and coachingStack tables |
| Lift | legacyLiftState reads liftReceiptState. The original liftExercise, liftProgram, liftProgramItem, liftSession, liftSet and liftStrain tables remain intact |
| Ownership, Apple and sync | device, pairedDevice, dayOwnership, source transition and privacy journals, appleDaily, healthKit tables, externalPublicationOutbox, cursors and historical receipt tables |
| Processing and notifications | Original analysis, durable maintenance, snapshot, verified projection, notification and delivery tables remain available for inspection. Old side effects are never replayed automatically |

A database backup does not include UserDefaults, paired OS authorization, Keychain values or external files. A raw historical table being preserved does not imply a corresponding new screen.

## Backup contract

Use backup(to:) with a new private directory. The explicit export includes a full independent copy of each attached database and may need substantial free space. It snapshots via SQLite online backup, verifies checksums, quick_check, source identity and native foreign keys, and publishes only after verification. restoreBackup(from:to:) requires a fresh destination and rotates identity to reject callbacks from before the restore. It does not overwrite the active database. SHA-256 detects accidental damage. It cannot authenticate the owner of a modified backup. Backups contain sensitive unencrypted health information. Keep them in protected locations. Launch migration never triggers a full copy.

## Verification

Run swift test -j 3 in this package. Schema/v62.sql contains the relevant original DDL and migration identifiers extracted from a new empty database created by the 2.0.4 initializer. Tests generate synthetic data in temporary directories, exercise interrupted migration and write rollback, read committed WAL data, test invalid archives, replay conflicts, alternate transports, late data, source switching and deleted records.

Run sh Tools/compare-reads.sh /path/to/clean/2.0.4 with an independent reference checkout. The tool creates a temporary Swift package and compares 86,400 synthetic one-second HR samples against WhoopStore. It checks outputs, rotates the three readers and prints wall and CPU times. Local verification used the same source with cached GRDB. One release-mode Apple Silicon host run under concurrent build load produced these CPU times in milliseconds. Repeated rows report medians.

| Workload | 2.0.4 | 3.0 reading v62 | 3.0 native |
| --- | ---: | ---: | ---: |
| First day chart | 5.945 | 8.986 | 0.255 |
| Overlapping day charts | 4.613 | 0.210 | 0.250 |
| Repeated day chart | 4.699 | 0.141 | 0.190 |
| All raw HR rows | 21.409 | 11.737 | 12.656 |

The first legacy chart incurs a cache fill. The native write path pays for rollups at ingestion. This result measures storage only. No claim follows about whole-app speed, iPhone battery life, physical-device migration or Bluetooth reliability.

Use HealthStore.openSelected(under:) with the app's Application Support root. A user-confirmed restore creates a distinct, verified data directory and writes an atomic selection file. New data continues to land in the open library until restart. The prior library remains selectable. Never auto-connect when requiresReconnect() is true or throws. Only call allowReconnect(for:) following an explicit reconnect. Stored files and the app-private pointer are all required for this selection. Restoring an archived or inactive WHOOP for browsing should use the lower-level restoreBackup API in an isolated directory.

A second release run after the concurrent Xcode build completed measured the following CPU times in milliseconds. The 4.761 and 6.503 ms figures time the first chart query after opening the database. Migration and reopening are timed separately below.

| Workload | 2.0.4 | 3.0 reading v62 | 3.0 native |
| --- | ---: | ---: | ---: |
| First day chart | 4.761 | 6.503 | 0.165 |
| Overlapping day charts | 3.285 | 0.047 | 0.124 |
| Repeated day chart | 3.470 | 0.051 | 0.135 |
| All raw HR rows | 17.758 | 7.803 | 8.598 |

Native ingestion of the 86,400 observations including the receipt and minute rollups took 78.826 ms CPU time. This bulk operation does not represent one-at-a-time radio writes.

On restoreOnRestart only, the selected copy keeps approved data namespaces, drops opt-ins and delivery jobs, and replaces any active training draft with an empty state. Selected restored libraries also omit the active Lift session and its timer and overrides when reading 2.0.4 receipts. In-place upgrades retain the draft. The source archive and previous library remain intact. Low-level restoreBackup keeps opaque preferences for inspection and still clears the 3.0 draft and consent grants.

For a cleanly checkpointed WAL-mode file with no WAL companion, Apple SQLite may reject the initial read-only open. After checking the SQLite header the loader creates only the missing empty log with exclusive-create semantics. It cannot truncate a racing or existing WAL. SQLite manages shared memory and recovery. The database itself stays mode=ro. No immutable-mode shortcut is used, including in backup. The directory must allow SQLite sidecars. A missing, inaccessible or mismatched database never becomes a blank library.

## Daily scoring and wake checks

The Scoring SPI reads compact second-level slots and ordered RR values in UTC-hour blocks. This keeps the original subsecond beat timestamps and ordinals. A WHOOP 4 interval chooses a winner across each complete hour before clipping. A WHOOP 5 interval selects once over the requested range. Beat values outside physiological thresholds survive for the metric engine’s gap checks. Explicit wear-off observations suppress measured heart rate, derived signals and RR during that second. Late packets invalidate overlapping blocks, including after a late 500 ms filler correction. The gravity derivative across block boundaries is recomputed when joining pages.

The single-source memory cache retains at most 68 complete hours and up to 24 MiB of frame and beat arrays. A source transition, closure or detected database generation change invalidates reuse. Only complete hours are cacheable. Partial first and last hours are read with exact time bounds. The wake view can use a daily block but a daily computation must reload a wake-only block. Nothing is precomputed during migration. The final scoring pass still uses the unmodified metrics engine.

Run the following inside Modules/NOOPPipeline on an otherwise idle host.

```sh
NOOP_SIGNAL_BENCHMARK=1 swift test -c release -j 2 --filter benchmarkSignalPreparation
```

The baseline here is the initial 3.0 raw-storage workflow, distinct from the 2.0.4 chart comparison above. The harness generates 42 consecutive hours in one-hour batches with pulses, gravity, wear state, multiple RR observations per second, counter and activity class, temperature, oxygen and respiration. For the full window, 332,472 metric samples and the step result matched exactly. Seven overlapping reads include the current civil day and 18 prior hours. Each projected result is compared directly to a raw read before reporting. A separate test exercises first and last clipping, timezone transitions, corrections, transport precedence, a late packet and source switching.

| Local Apple Silicon Release workload | Raw CPU ms | Projected CPU ms |
| --- | ---: | ---: |
| First full window after ingestion | 248.195 | 84.473 |
| Overlapping day preparation, median | 201.510 | 5.186 |
| Short wake input, median | 51.797 | 1.724 |

The projected column also includes reading the day page and preparing inputs. For wake it includes the evidence calculation. The raw column measures sensor preparation alone. The first window was 66% lower in CPU time, short of 75%. Overlapping preparation was 97.4% lower. Median projected day wall time was 5.252 ms versus 204.172 ms for raw preparation. Metrics evaluation alone took 25.308 ms median CPU. The dashboard read took 0.347 ms median CPU. Bulk ingestion took 825.085 ms CPU. Fetching 42 pending receipts took 0.124 ms CPU. These isolated host measurements exclude UI rendering, real radio cadence, battery impact and device performance.

The application's independent Replay204 verification also read 120 score days, 120 staged nights, 82 WHOOP workouts and 40,389 heart samples from a synthetic 2.0.4 iOS demo. The underlying database bytes stayed identical across a sleep correction and reopen. Explicit Apple Health workouts remain available by namespace. A Lift workout reuses the historical session UUID only when its original owner, start, end, manual Strength Training sport and title all match.

## Import ownership and undo

New gap-only imports record the source, batch, category, key, day or instant and a digest of each inserted record. A workout digest also covers its route or Lift attachment. The receipt and these rows commit together. No existing daily score is updated by import, including unsealed scores. `provenance` returns matching records for a date range without exporting the record bodies. Only batches with this evidence appear in `reversibleImports`.

Call `undoImport` only after the user selects a batch and confirms removal. The source token, receipt and record count must still match. Removal and scoring invalidation share a transaction. The operation keeps changed records, tombstones, other imports, prior scores and original history. A removed batch can be explicitly imported again. No Apple Health or BLE actions run. Train reads `removedImportWorkouts` on startup and after imports. Undo keeps each removed workout ID until `reconcileRemovedWorkouts` atomically updates the cached training pages and timeline for exactly that set of IDs. Re-importing a workout first invalidates the old cleanup request. A stale cleanup must reload the current set and retry.

Scoring reads the imported sleep and workout intervals together with exact calendar keys. `historyDays` invalidates dependent baselines and `editedDays` requests direct evaluation. Undoing a score schedules both. An edit or time zone change invalidates a partial analysis plan and carries its unfinished days forward. The current source, model and seal determine which dependent days can change.

Read phone-local 2.0.4 defaults only when `ownsLegacyDefaults` succeeds. A restored library can read its own shared journal when `ownsSharedLegacy` succeeds. The active v2 WHOOP alone receives the shared journal and imported activity aliases. A separate paired or archived my-whoop registry row never aliases another live strap. The 2.0.4 historical scope includes device ID, so matching lineage strings on distinct IDs do not establish ownership. A canonical namespace with no separate registry row retains its original active WHOOP mapping. A restored copy cannot claim the phone’s previous Coach history file.

## Optional local folder

The default is off. `setBackupFolder` accepts an explicitly chosen writable local folder, or nil to stop and forget the grant. The security-scoped bookmark and throttling state live outside the library, keyed to the store identity. On iOS the app requests complete file protection and excludes this configuration and automatic backup folders from system backup. The picker rejects known ubiquitous and remote destinations. Choose a private On My iPhone folder. Files providers may sync files independently. These archives are portable SQLite and JSON files with no separate password or archive encryption.

Call `backUpIfDue` during an existing maintenance opportunity. There is no timer or daemon. A successful save is eligible again after 24 hours. An interrupted or failed attempt backs off for six hours. Pending reconnect and library switches pause work. Repeated calls skip unchanged database and WAL file stamps when the previous archive files still exist. Changed databases receive a fresh SQLite snapshot. On a compatible local filesystem the unchanged v2 component can use a copy-on-write clone of the previous snapshot, checked against its digest stored inside the app. Each result is independently restorable. Validation still reads the files. A checkpoint can trigger an extra eligible snapshot. Keep enough free space and manage old archives in Files. Disabling or changing destination never removes completed copies.

macOS tests use temporary local folders. A physical iPhone still needs validation of Files bookmark survival, lock and unlock behavior, backup interruption, disk usage and a full device-sized restore.

### Upgrade and restore verification

First launch binds the selected path to its NOOP 3 library UUID, even without a prior backup. A missing, empty or mismatched selected database stops startup. If the v62 file moves while open, SQLite’s file identity check fences reads and writes on platforms supporting it. Validation checks the v62 columns used by sensors, corrections, Lift and privacy recovery. A completed v2 deletion also requires its durable lineage change and all four cleanup categories.

Before allowing writes, the app checks the native schema against its own definitions, including optional import and registry tables, and verifies source IDs, active ownership and generation. The restore operation clears sharing and pending publication, resets the training draft, preserves local scoring edits and rotates the database UUID and generation. Low-level extraction keeps opaque preferences for inspection. Selecting a restored copy discards those preferences too.

The v62 registry fingerprint commits with the initial schema. Source records still migrate in restartable pages. Registry migration finishes on the last short page instead of opening an extra transaction. To time this path in isolation use `NOOP_OPEN_TIMING=1 swift test -j 2 --filter syntheticRegistryOpenTiming`. A Debug macOS host run across 11 temporary v62 libraries with one WHOOP and 2,000 pulse samples measured median wall times of 4.33 ms for first open including private preflight and 1.46 ms for reopen. This excludes seeding, rendering and full archive checks. It does not establish an iPhone startup speedup.

#### First open and first chart

Two Release macOS runs compared the storage changes with NOOP 3 at `d1725c0`. Each alternated both versions over 24 fresh library pairs after one warm-up pair. Each open included private preflight, creation of the new database, device migration and selection. Each first query read one aligned day in five-minute buckets, followed by the same query and then a close and reopen. The benchmark checked all bucket times, counts, minima, maxima and means across versions. Fixture creation and the demo lookup of the latest sample were outside the timed sections.

| Synthetic fixture | Median CPU ms before → after, run 1 | Run 2 |
| --- | ---: | ---: |
| v62, 86,400 samples, first open | 3.6815 → 3.6100 | 3.7085 → 3.6340 |
| First day chart | 6.4020 → 5.6335 | 6.3575 → 5.6390 |
| Reopen | 1.5630 → 1.3865 | 1.5045 → 1.3655 |
| 120-day 2.0.4 demo, first open | 5.1835 → 5.1395 | 5.3085 → 5.1595 |
| First day chart, 7,033 observations | 0.9550 → 0.8795 | 0.9555 → 0.8790 |
| Reopen | 2.0300 → 1.7585 | 1.9940 → 1.8325 |

First-open wall time varied from 3.5% faster to 1.0% slower. Treat migration latency as unchanged. Reopening avoids normalizing every matching schema definition. A long legacy-only chart skips merging optical estimates only after an indexed probe confirms their absence for that device and interval. These measurements compare two builds of the storage layer on a warm host. They do not establish a cold iPhone launch improvement.

See [Recording after an interrupted deletion](../../docs/3.0/Interrupted-cleanup.md) for the supported separate-library path. It rejects strap history at ingestion even after reconnect. Standard, realtime and event observations are allowed only in live or battery batches without a cursor. File imports and historical score review are unavailable there.

### Reviewed history

A user-confirmed historical preview may insert one to seven missing, pre-adoption days as sealed summaries. The transaction checks the active source, edit revision, intervening receipts, the bounded baseline and every day against native and original owners. A missing receipt after pruning requires a new preview. The operation leaves import provenance, sleep rows, analysis cursors, pending work and the edit revision unchanged.
