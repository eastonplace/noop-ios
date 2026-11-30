# Upstream improvements for NOOP iPhone

## Intent

Easton requested one draft PR with the ten improvements in the prior audit. Adapt each change to this fork, retain its current design and data ownership, and leave the PR unmerged. The base is `7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf`.

## Approach

Apply focused ports of the upstream behavior. A full upstream merge would replace this fork's scheduler, publication pipeline, app targets, and custom screens. Direct cherry-picks would also miss the fork's current route format and sleep edit protections. Reuse the current interfaces and add deterministic checks at the changed boundaries.

| Requested improvement | Integration decision |
| --- | --- |
| MetricKit diagnostics | Subscribe once at app launch; put compact reports through the existing redacted local strap log. Distinguish missing measurements from measured zero. Support the iOS 17 deployment floor and current iOS APIs. |
| Single-pass HRV processing | Scan sorted intervals once while retaining window boundaries, valid interval filtering, output order, and minimum sample rules. |
| Chart performance | Use binary search for selection on sorted full-resolution samples and reuse identical gradient values within each render. Preserve displayed readings and tie behavior. |
| Background scoring frequency | Apply a 30-minute interval to routine background offload work. Keep durable pending work, foreground updates, explicit execution grants, and user edits. |
| Deep-sleep calibration | Change the V2 deep prior from 0.18 to 0.15. Invalidate the analysis cache and keep the fork's score provenance rules. Accuracy requires device validation. |
| Charge baseline corrections | Resolve each day's preceding 21 calendar days. Exclude that day and future values. Retire imported calibration after 14 qualifying own nights. Use the source's valid labelled WHOOP 5 HRV cutoff and activate manual reset epochs relative to the scored day. |
| WHOOP 4 direct HR broadcast | Use the family-specific opcode and existing command allowlist. Reapply the saved choice only after connection readiness. |
| Apple Health GPS routes | Reuse trusted timestamped route segments and attach them to the matching workout. Require matching source, lineage and cursor epoch. Keep older unowned routes available for maps and manual export. Support retry and source cleanup after partial writes. |
| Cross-device sleep deduplication | Run cleanup for each active registered device separately. Keep archived namespaces outside routine cleanup. Preserve edited and quarantined rows within the same atomic write. |
| Separate Lock Screen controls | Provide independent switches for this fork's existing live HR, workout, and Lift banners. Apply changes immediately and preserve current defaults. |

## Constraints

- One draft PR; no merge, release, deployment, phone installation, or live strap commands.
- Retain the iOS 17.0 deployment target and Swift 6 language mode.
- Keep biometric data local and use existing privacy/source ownership fences.
- Do not change signing, branch protection, CI coverage, or unrelated open PRs.
- Follow the repository version policy: a minor feature release, `2.1.0`, and build `257` against the current base. Rebase and increment the build if another release merges first.
- Preserve prior What's New and changelog entries.

## Validation

Use package tests for portable algorithms and protocol frames. Add app tests for integration behavior. Run the existing source audits and change classifier. Use GitHub's existing macOS/iPhone CI for the native build and applicable simulator tests. This Linux workspace cannot establish physical device, Bluetooth, MetricKit delivery, or HealthKit permissions behavior; record those limits in the PR.

## Review focus

1. Background spacing must not consume or lose unprocessed durable receipts.
2. Historical Charge must not use future observations or mix source ownership.
3. Repeated GPS export must not create duplicate routes or attach another source's data.
4. Sleep cleanup must preserve user edits and malformed rows awaiting repair.
5. Turning one Lock Screen surface off must leave the other enabled surfaces usable.
