# NOOP Upstream Improvements Implementation Plan

> **For agentic workers:** Execute the independent work groups in this shared branch. Coordinate edits to common files and review the combined diff before publishing.

**Goal:** Deliver all ten requested improvements in one unmerged draft PR.

**Architecture:** Port each change into this fork's existing source ownership, durable scheduling, and external publication system. Use shared pure helpers for changed numerical decisions and retain the current iPhone screens.

**Tech Stack:** Swift 6, SwiftPM, SwiftUI, GRDB, CoreBluetooth, HealthKit, ActivityKit, MetricKit, XcodeGen.

**Spec:** `docs/superpowers/specs/2026-11-29-upstream-improvements-design.md`

## Global constraints

- Draft PR only; leave it unmerged.
- iOS 17.0 minimum, no signing changes, no live device operations.
- All data ownership and privacy checks remain effective.
- Version 2.1.0, build 257, subject to concurrent release rebasing.

## Review focus

- Routine background deferral retains pending work across relaunch.
- Baselines use preceding days relative to the scored day.
- GPS retries are idempotent and ownership-aware.
- Edited and quarantined sleep rows survive cleanup.
- Lock Screen switches operate independently.

## Work groups

### 1. Analytics and sleep persistence

Files: `Packages/StrandAnalytics`, `Packages/WhoopStore`, `Strand/Data/IntelligenceEngine.swift`, and baseline consumers in `Strand`.

- [x] Pin HRV output equivalence and boundary cases, then replace repeated filtering with one scan.
- [x] Verify the upstream deep prior and adjust the model with a regression test.
- [x] Implement one calendar-day Charge baseline rule for current and historical consumers.
- [x] Verify readiness with missing/invalid inputs and imported calibration handoff.
- [x] Heal duplicate sleep separately per registered device while preserving user edits and atomic writes.
- [x] Run the portable analytics checks and add store/application regressions. Native execution remains a CI requirement.

### 2. Charts and background scoring

Files: chart components under `Strand`, `Strand/App/AppModel.swift`, and background policy helpers/tests.

- [x] Compare binary-search selection with the existing selection for endpoints, ties, and dense series.
- [x] Hoist identical per-render gradient construction without changing colors.
- [x] Add routine background offload spacing with retained durable debt.
- [x] Verify the 30-minute boundary, foreground bypass, explicit grants, and in-flight work.

### 3. Device and external surfaces

Files: `Packages/WhoopProtocol`, `Strand/BLE`, GPS/HealthKit integrations, settings, and existing Live Activity controllers.

- [x] Add WHOOP 4 opcode fixtures and use existing readiness/allowlist checks.
- [x] Reapply the saved broadcast setting for the correct family at reconnect.
- [x] Attach trusted GPS route segments to the matching exported workout with retry and duplicate detection.
- [x] Add independent switches for the existing live HR, workout, and Lift surfaces.
- [x] Test route identity/filtering and surface independence; document physical device checks.

### 4. MetricKit and integration

Files: `Strand/System/MetricKitLine.swift`, `StrandiOS/System/MetricKitLog.swift`, `StrandiOS/App/StrandiOSApp.swift`, `StrandiOSTests/MetricKitLineTests.swift`, `project.yml`, and changelogs.

- [x] Test missing measurements, measured zero, formatting limits, and diagnostic lines.
- [x] Subscribe once and send summaries to the existing redacted log on the main actor.
- [x] Use current MetricKit APIs where available with the deployment-floor fallback.
- [x] Add version/build and concise What's New entries for the integrated release.
- [x] Run affected audits, inspect the combined diff, and perform an independent code review.
- [ ] Complete native CI and device checks before any release.

Publication status and the exact tested commit are recorded in the draft PR. Leave the PR unmerged.

## Evidence record

See `docs/releases/2.1.0-integration.md` for source links, compatibility decisions, local test evidence and device checks. The draft PR records native CI status.
