-- Empty table DDL from a synthetic WhoopStore v62, built from 7130e770. No user data.
CREATE TABLE "hrSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "bpm" INTEGER NOT NULL, "synced" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "rrInterval" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "rrMs" INTEGER NOT NULL, "seq" INTEGER NOT NULL DEFAULT 0, "synced" INTEGER NOT NULL DEFAULT 0, "source" TEXT NOT NULL DEFAULT 'legacy', "sourceOrdinal" INTEGER, "tsSuspect" INTEGER, PRIMARY KEY ("deviceId", "ts", "rrMs", "seq"));
CREATE TABLE "gravitySample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "x" DOUBLE NOT NULL, "y" DOUBLE NOT NULL, "z" DOUBLE NOT NULL, "synced" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "battery" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "soc" DOUBLE, "mv" INTEGER, "synced" INTEGER NOT NULL DEFAULT 0, "charging" BOOLEAN, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "event" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "kind" TEXT NOT NULL, "payloadJSON" TEXT NOT NULL, "synced" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("deviceId", "ts", "kind"));
CREATE TABLE "skinTempSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "raw" INTEGER NOT NULL, "synced" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "respSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "raw" INTEGER NOT NULL, "synced" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "stepSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "counter" INTEGER NOT NULL, "activityClass" INTEGER, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "sleepStateSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "state" INTEGER NOT NULL, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "ppgHrSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "bpm" DOUBLE NOT NULL, "conf" DOUBLE NOT NULL, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "ppgWaveformSample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "samples" BLOB NOT NULL, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "spo2Sample" ("deviceId" TEXT NOT NULL, "ts" INTEGER NOT NULL, "red" INTEGER NOT NULL, "ir" INTEGER NOT NULL, "synced" INTEGER NOT NULL DEFAULT 0, PRIMARY KEY ("deviceId", "ts"));
CREATE TABLE "dailyMetric" ("deviceId" TEXT NOT NULL, "day" TEXT NOT NULL, "totalSleepMin" DOUBLE, "efficiency" DOUBLE, "deepMin" DOUBLE, "remMin" DOUBLE, "lightMin" DOUBLE, "disturbances" INTEGER, "restingHr" INTEGER, "avgHrv" DOUBLE, "recovery" DOUBLE, "strain" DOUBLE, "exerciseCount" INTEGER, "spo2Pct" DOUBLE, "skinTempDevC" DOUBLE, "respRateBpm" DOUBLE, "steps" INTEGER, "activeKcalEst" DOUBLE, "spo2Red" INTEGER, "spo2Ir" INTEGER, "strainVersion" INTEGER, PRIMARY KEY ("deviceId", "day"));
CREATE TABLE "metricSeries" ("deviceId" TEXT NOT NULL, "day" TEXT NOT NULL, "key" TEXT NOT NULL, "value" DOUBLE NOT NULL, PRIMARY KEY ("deviceId", "day", "key"));
CREATE TABLE pairedDevice (
        id TEXT PRIMARY KEY NOT NULL,
        brand TEXT NOT NULL, model TEXT NOT NULL, nickname TEXT,
        sourceKind TEXT NOT NULL, capabilities TEXT NOT NULL,  -- comma-joined Metric rawValues
        status TEXT NOT NULL, addedAt INTEGER NOT NULL, lastSeenAt INTEGER NOT NULL
    , peripheralId TEXT, historyLineage TEXT, historyCursorEpoch INTEGER NOT NULL DEFAULT 0);
CREATE TABLE dayOwnership (
        day TEXT PRIMARY KEY NOT NULL,   -- "YYYY-MM-DD" local day
        deviceId TEXT NOT NULL,          -- which device owns this day's displayed/scored metrics
        locked INTEGER NOT NULL DEFAULT 0 -- 1 = explicit (import-overlap decision / user); 0 = resolver default
    );
CREATE TABLE "sleepSession" ("deviceId" TEXT NOT NULL, "startTs" INTEGER NOT NULL, "endTs" INTEGER NOT NULL, "efficiency" DOUBLE, "restingHr" INTEGER, "avgHrv" DOUBLE, "stagesJSON" TEXT, "userEdited" BOOLEAN NOT NULL DEFAULT 0, "startTsAdjusted" INTEGER, "motionJSON" TEXT, "sleepStateJSON" TEXT, PRIMARY KEY ("deviceId", "startTs"));
CREATE TABLE "journal" ("deviceId" TEXT NOT NULL, "day" TEXT NOT NULL, "question" TEXT NOT NULL, "answeredYes" INTEGER NOT NULL, "notes" TEXT, "numericValue" DOUBLE, PRIMARY KEY ("deviceId", "day", "question"));
CREATE TABLE "journalDayNote" ("deviceId" TEXT NOT NULL, "day" TEXT NOT NULL, "note" TEXT NOT NULL, PRIMARY KEY ("deviceId", "day"));
CREATE TABLE "workout" ("deviceId" TEXT NOT NULL, "startTs" INTEGER NOT NULL, "endTs" INTEGER NOT NULL, "sport" TEXT NOT NULL, "source" TEXT NOT NULL, "durationS" DOUBLE, "energyKcal" DOUBLE, "avgHr" INTEGER, "maxHr" INTEGER, "strain" DOUBLE, "distanceM" DOUBLE, "zonesJSON" TEXT, "notes" TEXT, "strainVersion" INTEGER, PRIMARY KEY ("deviceId", "startTs", "sport"));
CREATE TABLE "todayHealthSnapshotDatabase" ("id" TEXT PRIMARY KEY NOT NULL);
CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY);
CREATE TABLE "liftReceiptState" ("deviceId" TEXT PRIMARY KEY, "data" BLOB NOT NULL);
CREATE TABLE sourceTransitionJournal (
    transitionId TEXT PRIMARY KEY NOT NULL,
    version INTEGER NOT NULL,
    mutationKind TEXT NOT NULL,
    sourceDeviceId TEXT NOT NULL,
    targetDeviceId TEXT,
    previousActiveDeviceId TEXT,
    previousSinkContextId TEXT,
    previousSinkEpoch INTEGER,
    contributorIdsJSON BLOB NOT NULL,
    transitionScope TEXT NOT NULL,
    cleanupWorkId TEXT,
    historicalEpoch INTEGER,
    externalEpoch INTEGER,
    sinkEpoch INTEGER,
    stage TEXT NOT NULL,
    commitJSON BLOB,
    lastErrorCode TEXT,
    createdAt INTEGER NOT NULL,
    updatedAt INTEGER NOT NULL,
    CHECK (version > 0),
    CHECK (length(transitionId) > 0),
    CHECK (length(sourceDeviceId) > 0),
    CHECK (previousSinkEpoch IS NULL OR previousSinkEpoch >= 0),
    CHECK (transitionScope IN ('targetOnly','activeProjection')),
    CHECK (cleanupWorkId IS NULL OR length(cleanupWorkId) > 0),
    CHECK (stage IN (
        'planned','prepared','storeCommitted','sinkActivated',
        'workersResumed','complete','aborted'
    )),
    CHECK (
        stage IN ('planned','aborted') OR
        (historicalEpoch > 0 AND externalEpoch > 0 AND sinkEpoch > 0)
    )
);
CREATE TABLE sourcePrivacyCleanupWork (
    cleanupWorkId TEXT NOT NULL,
    transitionId TEXT NOT NULL,
    sourceDeviceId TEXT NOT NULL,
    category TEXT NOT NULL,
    remainingImportedIdsJSON BLOB NOT NULL,
    remainingComputedIdsJSON BLOB NOT NULL,
    firstDay TEXT NOT NULL,
    throughDay TEXT NOT NULL,
    recordedTimeZoneIdentifier TEXT NOT NULL,
    scanCursorJSON BLOB,
    cleanupCursorJSON BLOB,
    state TEXT NOT NULL,
    attemptCount INTEGER NOT NULL DEFAULT 0,
    nextAttemptAt INTEGER,
    leaseOwner TEXT,
    leaseExpiresAt INTEGER,
    lastErrorCode TEXT,
    createdAt INTEGER NOT NULL,
    updatedAt INTEGER NOT NULL, rearmCount INTEGER NOT NULL DEFAULT 0, lastRearmedAt INTEGER, authorizationBlockedAt INTEGER,
    PRIMARY KEY (cleanupWorkId, category),
    UNIQUE (transitionId, category),
    FOREIGN KEY (transitionId)
        REFERENCES sourceTransitionJournal(transitionId)
        ON DELETE RESTRICT,
    CHECK (length(cleanupWorkId) > 0),
    CHECK (length(transitionId) > 0),
    CHECK (length(sourceDeviceId) > 0),
    CHECK (length(firstDay) = 10),
    CHECK (length(throughDay) = 10),
    CHECK (firstDay <= throughDay),
    CHECK (length(recordedTimeZoneIdentifier) > 0),
    CHECK (category IN ('vitals','sleep','workouts','heartRate')),
    CHECK (state IN (
        'pending','running','retryable','complete','quarantined'
    )),
    CHECK (attemptCount >= 0),
    CHECK ((leaseOwner IS NULL) = (leaseExpiresAt IS NULL)),
    CHECK (state != 'running' OR leaseOwner IS NOT NULL),
    CHECK (state NOT IN ('complete','quarantined') OR leaseOwner IS NULL)
);
CREATE TABLE "appleDaily" ("deviceId" TEXT NOT NULL, "day" TEXT NOT NULL, "steps" INTEGER, "activeKcal" DOUBLE, "basalKcal" DOUBLE, "vo2max" DOUBLE, "avgHr" INTEGER, "maxHr" INTEGER, "walkingHr" INTEGER, "weightKg" DOUBLE, PRIMARY KEY ("deviceId", "day"));
INSERT INTO grdb_migrations VALUES('v1');
INSERT INTO grdb_migrations VALUES('v2');
INSERT INTO grdb_migrations VALUES('v3');
INSERT INTO grdb_migrations VALUES('v4');
INSERT INTO grdb_migrations VALUES('v5');
INSERT INTO grdb_migrations VALUES('v6');
INSERT INTO grdb_migrations VALUES('v7');
INSERT INTO grdb_migrations VALUES('v8');
INSERT INTO grdb_migrations VALUES('v9');
INSERT INTO grdb_migrations VALUES('v10');
INSERT INTO grdb_migrations VALUES('v11');
INSERT INTO grdb_migrations VALUES('v12');
INSERT INTO grdb_migrations VALUES('v13');
INSERT INTO grdb_migrations VALUES('v14');
INSERT INTO grdb_migrations VALUES('v15-device-registry');
INSERT INTO grdb_migrations VALUES('v16-paired-device-peripheral');
INSERT INTO grdb_migrations VALUES('v17-lab-book');
INSERT INTO grdb_migrations VALUES('v18-sleep-motion-state');
INSERT INTO grdb_migrations VALUES('v19-step-activity-class');
INSERT INTO grdb_migrations VALUES('v20-journal-numeric');
INSERT INTO grdb_migrations VALUES('v21-sleep-state-sample');
INSERT INTO grdb_migrations VALUES('v22-live-session');
INSERT INTO grdb_migrations VALUES('v23-coaching-behavior-sets');
INSERT INTO grdb_migrations VALUES('v24-coaching-stacks');
INSERT INTO grdb_migrations VALUES('v25-daily-spo2-raw');
INSERT INTO grdb_migrations VALUES('v26-rr-seq');
INSERT INTO grdb_migrations VALUES('v27-efficiency-heal');
INSERT INTO grdb_migrations VALUES('v28-ppg-waveform');
INSERT INTO grdb_migrations VALUES('v29-strain-v2-provenance');
INSERT INTO grdb_migrations VALUES('v30-rr-conflict-key');
INSERT INTO grdb_migrations VALUES('v31-healthkit-object-index');
INSERT INTO grdb_migrations VALUES('v32-today-health-snapshot');
INSERT INTO grdb_migrations VALUES('v33-today-health-snapshot-context');
INSERT INTO grdb_migrations VALUES('v34-today-health-snapshot-generation');
INSERT INTO grdb_migrations VALUES('v35-historical-data-commit-journal');
INSERT INTO grdb_migrations VALUES('v36-historical-data-receipt-hardening');
INSERT INTO grdb_migrations VALUES('v37-scoped-raw-batch-identity');
INSERT INTO grdb_migrations VALUES('v38-historical-analysis-checkpoint');
INSERT INTO grdb_migrations VALUES('v39-historical-receipt-scope-repair');
INSERT INTO grdb_migrations VALUES('v40-phase34-exact-receipt-evidence');
INSERT INTO grdb_migrations VALUES('v41-phase34-analysis-work');
INSERT INTO grdb_migrations VALUES('v42-phase34-external-publication-outbox');
INSERT INTO grdb_migrations VALUES('v43-phase34-schema-validation');
INSERT INTO grdb_migrations VALUES('v44-pr28-durable-state-root-fix');
INSERT INTO grdb_migrations VALUES('v45-pr28-durable-state-root-fix-validation');
INSERT INTO grdb_migrations VALUES('v46-pr28-followup-delivery-ordering');
INSERT INTO grdb_migrations VALUES('v47-pr28-watermark-backfill-and-sleep-ledger');
INSERT INTO grdb_migrations VALUES('v48-pr28-final-hardening');
INSERT INTO grdb_migrations VALUES('v49-pr28-immutable-artifacts-and-checkpoints');
INSERT INTO grdb_migrations VALUES('v50-pr29-replay-and-privacy-durability');
INSERT INTO grdb_migrations VALUES('v51-pr29-bounded-recovery');
INSERT INTO grdb_migrations VALUES('v52-pr29-privacy-authorization-deferral');
INSERT INTO grdb_migrations VALUES('v53-pr29-historical-content-version-receipts');
INSERT INTO grdb_migrations VALUES('v54-pr37-historical-raw-materialization');
INSERT INTO grdb_migrations VALUES('v55-pr37-historical-raw-lifecycle-repair');
INSERT INTO grdb_migrations VALUES('v56-pr37-receipt-time-frontier-and-protected-bytes');
INSERT INTO grdb_migrations VALUES('v57-rr-source-order');
INSERT INTO grdb_migrations VALUES('v40-lift-log');
INSERT INTO grdb_migrations VALUES('v41-lift-receipt-state');
INSERT INTO grdb_migrations VALUES('v58-store-index-hygiene');
INSERT INTO grdb_migrations VALUES('v59-lift-strain');
INSERT INTO grdb_migrations VALUES('v60-rr-quality-policy');
INSERT INTO grdb_migrations VALUES('v61-notification-decisions');
INSERT INTO grdb_migrations VALUES('v62-native-journal-day-note');
INSERT INTO grdb_migrations VALUES('sleep-window-recovery-v1');
INSERT INTO grdb_migrations VALUES('sleep-window-recovery-daily-v1');
INSERT INTO grdb_migrations VALUES('sleep-window-recovery-invalidation-v1');
INSERT INTO grdb_migrations VALUES('sleep-window-recovery-charge-context-v1');
INSERT INTO grdb_migrations VALUES('sleep-efficiency-integrity-v1');
CREATE TABLE "coachingStack" ("id" TEXT PRIMARY KEY, "name" TEXT NOT NULL, "description" TEXT, "scheduleLabel" TEXT, "isActive" BOOLEAN NOT NULL, "notes" TEXT, "sortIndex" INTEGER NOT NULL);
CREATE INDEX "idx_coachingStack_order" ON "coachingStack"("sortIndex");
CREATE TABLE "coachingStackItem" ("stackId" TEXT NOT NULL, "canonicalQuestion" TEXT NOT NULL, "dose" DOUBLE, "unit" TEXT, "sortIndex" INTEGER NOT NULL, PRIMARY KEY ("stackId", "canonicalQuestion"));
CREATE INDEX "idx_coachingStackItem_stack_order" ON "coachingStackItem"("stackId", "sortIndex");
CREATE TABLE "liftSession" ("id" TEXT PRIMARY KEY, "deviceId" TEXT NOT NULL, "startTs" INTEGER NOT NULL, "endTs" INTEGER, "sport" TEXT NOT NULL, "programId" TEXT, "programName" TEXT, "sessionRpe" DOUBLE, "note" TEXT);
CREATE UNIQUE INDEX "idx_liftSession_natural" ON "liftSession"("deviceId", "startTs", "sport");
