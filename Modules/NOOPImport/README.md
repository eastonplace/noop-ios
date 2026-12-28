# NOOPImport

Local Swift 6 package for iOS 17. The macOS host builds the parsers and tests. DataManagementView belongs inside the app’s Settings NavigationStack. Pass an active SourceSession, isTraining closure and a refresh callback. The app can inject WorkbookZIP.xmlFiles into NOOPTraining for routine spreadsheets.

## Behavior

- The user picks a single document in Files. Access is security-scoped for the read. A preview shows the origin, day range and counts by category. The user selects categories and confirms before storage. Discarding the preview does not stage or persist any parsed health record.
- File bytes are hashed during the read. The source token, fingerprint and approved categories travel with the exact preview contents. Editing a provider file after preview cannot change the records written. Stale sessions and failure during insertion roll back. Duplicate imports, corrected sleep, dismissed days, existing journal days, workouts and historical scores stay protected.
- WHOOP ZIP and CSV use normalized English headers, independent of file names. A localized filename works when headers are supported. ZIP uses the platform zlib decoder and validates directory offsets, lengths and CRC. No member is extracted to a path. Cycles use the local wake day, then cycle end, then start. Journal rows use the matching cycle’s wake day where available. Strain is rescaled once from 0–21 to 0–100, efficiency to a fraction. Only completed historical days receive sealed scores.
- GPX, TCX and single-session FIT create workout records with deterministic identities. Route segments, available pulse samples and session totals remain in workout attachments. Imported heart rates never replace WHOOP sensor history. Pulse charts are decimated to 2,000 points. Unsupported multi-session FIT, encrypted archives and malformed timestamps fail explicitly.
- Apple Health accepts the unzipped export.xml. A streaming XML parser handles step counts, energy, body mass and workout records. Competing daily step or energy sources use the highest source total per measure. Weight uses the latest reading. Apple Watch records identified by source or device are skipped. XML imports do not grant permissions, write to HealthKit, change pairing or create workout completion jobs.
- WHOOP-style CSV export writes four summary files plus import_provenance.csv when there are matching imported records for up to 366 local days in a newly created folder. Fields are quoted and formula-like text gets an apostrophe. Dates retain elapsed time over daylight-saving changes. CSV is a portable summary. Use the full verified database backup for raw records and route attachments.
- Backup, restore and switching use NOOPStorage’s user-selected library APIs. Restore requires confirmation and applies on restart. Neither an active training draft nor sharing consent is carried into the selected copy. Library switching is blocked during a workout. CSV and backup folders contain sensitive unencrypted health data.
- Hevy CSV and Liftosaur JSON preserve completed working sets as Lift sessions. Weight converts from pounds when specified. Explicit time offsets are honored. Hevy wall clock times use the local zone. Skip warmups, template sets and sets without completed reps. Unavailable end times appear as zero measured seconds with an explicit note and a one-millisecond storage interval. File imports never infer strain, calories or elapsed time from lifting volume.
- The Imported files section lists reversible batches for the selected WHOOP. Undo requires confirmation, compares the current data with the inserted bytes and keeps edited or previously deleted rows. It does not remove any Apple Health records, previous scores or original history. Provenance export supplies record keys, import time, format, file digest and selected scope for unchanged inserted records in the selected range.
- Archived WHOOP profiles offer read-only 30-day pages and date-range CSV export without source activation. The profile picker defaults to the active WHOOP.
- Daily backups are off until the user chooses a local folder and confirms. App maintenance can save changed data once per day. Failed attempts are visible and retry after six hours. Choose a private folder in On My iPhone. The app never prunes user archives. See NOOPStorage for protection and restore details.

## Boundaries

Direct CSV and activity files are limited to 24 MiB. Liftosaur JSON is limited to 12 MiB and 150,000 sets. Either lifting format supports up to 2,000 sets per session. ZIP input is limited to 48 MiB with at most 16 retained CSV members, 24 MiB per member and 32 MiB total expansion. Workbooks use a separate 8 MiB input and 16 MiB expansion budget with an XML path allow-list. Archive members use standard stored or DEFLATE encoding. ZIP64 is unsupported. Apple Health XML is capped at 8 GiB and 12 million records, with no XML entity declarations. A preview can commit up to 60,000 records, with at most 100,000 route points per track. Unknown columns and unsupported Apple Health record types are omitted.

## Verification

Run swift test -j 2 in this package and swift test -j 2 in NOOPStorage. Tests use synthetic inputs including zipped CSV, checksums, malformed dates, unsupported XML entities, scoped imports, source changes, duplicate replays, GPX and FIT round trips through the training module, paused route segments, TCX, and export across a daylight-saving boundary. The iOS simulator build validates the SwiftUI interface at compile time. Files provider behavior, device-sized imports and real iPhone presentation require separate checks.

For a small parser and storage timing check, run the following command in this package.

```sh
NOOP_IMPORT_BENCHMARK=1 swift test -j 1 --filter syntheticWorkoutImportTiming
```

A Debug host run for 82 synthetic WHOOP CSV workouts used 4.807 ms of CPU for the preview, 5.161 ms to commit with per-record provenance and 0.049 ms for a replay. It verified 82 distinct workouts and no completion jobs. This fixture has no GPS payloads and uses an empty library.

### Restore a NOOP 2.0.4 backup

Choose **Restore 2.0.4 file (.noopbak)** in Your data. This supports the iOS v62 ZIP32 export with an active WHOOP and a self-contained noop-backup.sqlite. The only other recognized member is settings.json. Its integrity is checked and its contents are ignored. Stored and DEFLATE members are streamed in 128 KiB chunks. Limits are 1 GiB compressed, under 4 GiB of database, 1 MiB of settings and 200× expansion per member. No ZIP64, loose WAL or earlier schema is accepted. These limits apply to file restore only. An existing in-place v62 installation does not pass through ZIP extraction.

Confirmation creates a new library for the next launch. The current library and selected backup stay intact. A manual connection is required afterwards. Protected data, cancellation, invalid checksums, incomplete cleanup or insufficient space can stop the operation. Synthetic tests cover stored and compressed input, CRC errors, duplicate or unexpected names, excess expansion, a detached v62 snapshot and switching back without lost edits. Real Files permissions and the resulting screen still require iPhone verification.
