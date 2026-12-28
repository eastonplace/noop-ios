# Recording after an interrupted 2.0.4 deletion

If 2.0.4 is gone, 3.0 can start recording separately while the original cleanup remains pending. **Do not uninstall NOOP or remove its files.** The original history remains inaccessible and the separate library cannot switch back in this release.

1. Unlock the iPhone and open NOOP. **Check again** repeats a private review. It does not run Health cleanup.
2. Review the outstanding categories if shown. For an uncommitted deletion there may be no Health jobs yet. If ownership or schema checks fail, leave the installation intact for a compatible repair build.
3. To record separately, choose **Start a separate library** and confirm **Create empty library**. The fresh library has its own settings. Pair deliberately to record live readings. Apple Health, strap history, file imports, switching libraries and backup restoration are disabled.
4. Open **Settings → Original library → Check Original** from the separate library. NOOP compares a protected local fingerprint captured at separation against a single committed cleanup. You can see pending categories or a recorded completion. A missing fingerprint, ambiguous incident or changed identity keeps the original locked. The check reads a private copy and never asks for Health access, starts deletion, merges libraries or changes your selection.
5. Keep the prior installation data intact. A future recovery build must verify the original privacy obligations before allowing old history to reopen. Neither waiting nor granting Health permissions in 3.0 completes them.

## Why the original stays locked

In 2.0.4, `SourcePrivacyCleanupCoordinator` leased category work, processed exact deletion and rebuild batches, and persisted progress or authorization deferrals. `SourcePrivacyCleanupBackgroundTaskRegistrar` scheduled later attempts. A completed transition can still have independent pending work for vitals, sleep, workouts or heart rate. Version 3.0 neither consumes these jobs nor marks them complete.

`HealthStore.startIsolated` rechecks the issue on private APFS clones and publishes a blank root with an exclusive rename. Missing or damaged isolated selection files stop startup. Live recording rejects historical, mixed, cursor-bearing, unrecognized and opaque-only packets before persistence. A timestamp cutoff alone cannot reliably distinguish old strap data or safely acknowledge a mixed batch.

## Synthetic verification

Run `swift test -j 2 --package-path Modules/NOOPStorage --filter 'isolatedRecovery|cleanupDiagnosis'`. The v62 fixtures cover planned and prepared deletion, committed and completed transitions, running leases, retries, authorization deferral, quarantine, abandoned staging, changed evidence and missing pointers. Tests compare the original database, WAL and shared memory byte for byte. They also verify empty startup, explicit pairing, relaunch, rejected imports and blocked history even after reconnect. Host fixtures cannot establish actual device behavior, background execution or completion of the earlier Health deletion.
