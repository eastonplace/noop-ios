# Active work
- [x] Build 268 · Live charging and PowerPack readings on WHOOP 5 and MG. Verified simulated radio events and device screens at standard and accessibility sizes.
- [x] Build 267 · Automatic mode ends the standalone heart rate Live Activity. Verified dismissal and settings in Simulator.
- [x] Build 266 · Automatic live heart rate, history safeguards and battery diagnostics. Tested with a simulated radio and iPhone.
- [ ] Compare locked-phone sync coverage, overnight gaps and battery drain on a physical WHOOP MG before claiming savings.
- [x] Build 265 · Medium Today widget with Recovery, HRV and two workout links.
- [x] Build 264 local review. Added the [brand guide](docs/3.0/Brand.md), monochrome screens, maps linked to splits, strength comparisons and monthly Highlights. On `391e583b`, the unsigned iPhone build and 997 product tests passed. The 263 and 264 simulator comparison confirmed a saved tap returning to Today. Phone testing and release remain separate.
- [x] Build 263 local preview. Added feature choices, sleep and trend comparisons, daily context and a weekly training breakdown. Kept Fitness age and VO₂ max directly accessible with separate charts. Verified the unsigned Release build, 767 package tests, 148 native tests and all 65 UI journeys at `52508024`. Captured 23 simulator screenshots.
- [x] Trends and interactive Insights review, build 262. Verified header actions, weekly comparison, recovery groups, and larger text in Simulator.
- [x] NOOP 3.1 review build · Today, flexible training weeks, workout strain and Strava setup. Simulator and synthetic scoring checks only.

- [x] Connect outdoor run recording, GPS preview, split pace and time in heart rate zones. Test pauses, interrupted recordings, incomplete data, old imports and the routes to and from saved activity details.
- [x] Restore the 7-day and 42-day Training Load comparison on Train. Align historical readings across views, mark Recovery bands on the Trends calendar and link Fitness Age and VO₂ max by date. Check limited histories and larger text.

- [x] Review Today, Train, Sleep, Trends and their detail screens in the iPhone simulator. Use original activity drawings for plans and routines, reserve anatomical figures for individual exercises, and check large text, empty states, search, setup and sharing previews. See [interaction design](docs/3.0/Interaction-design.md).

- [x] NOOP 3.0 local implementation for iPhone and WHOOP. New app, widgets, storage, Bluetooth, native opt-in Strava uploads and matched sync measurements. See [scope](docs/3.0/Plan.md) and [remaining differences](docs/3.0/Current-parity.md).
- [~] Qualify NOOP 3.0 build 259 on hardware before release. Real history, signed upgrades, protected data, strap runtime, background delivery and account interactions need separate [physical and account checks](docs/3.0/Qualification.md).

- [x] Repair Coach navigation and general-chat regressions: restored Quick Actions, reserved composer space, corrected source invalidation and reply-completion timing. Build 205 installed and launched on the iPhone 18 Pro. All 64 focused tests and the physical full-shell UI test passed, including a READY reply. Live personal-record coaching remains pending the app's record update. See `docs/local-coach-phone-fix-20260926.md`.

- [~] Local Apple-model Coach, September 26, 2026: native screens, 14 tools, reviewed Lift plans, memory, Siri routes, voice input, and testing/reporting implemented. Current build 205 passed 64 focused tests and a real-iPhone UI test, with physical screenshots inspected. General on-device chat is verified; live personal-record coaching, WHOOP connection, Siri/voice flows, and broader parity remain open. See `docs/local-coach-phone-fix-20260926.md`; `docs/local-coach-verification-20260926.md` is historical build-204 evidence.

- [x] Polish approved workout screens: red heart-rate charts, clearer zone selection, and simplified controls and summary chrome.
  - Debug build, rendered views, zone selection/reset, scrolling, and large-text checks passed. Screenshots saved with the review.
  - Local review only. Normal HealthKit startup and physical/background checks remain open; no push, merge, or phone installation.


- [x] Refine workout reliability and UI from main 1051ccb5 on feat/main-refinement-20260907.
  - Unify session heart rate, hide inactive GPS metrics, share a continuous zone rail, and link summary zone selection to recorded heart-rate intervals.
  - Debug and arm64 Release builds passed; iOS 588 passed, affected rerun 32 passed, StrandDesign 108 passed. Visual scrolling and relaunch checked.
  - Ready for review. Physical phone/WHOOP background, reconnect, and energy checks remain. No merge or phone installation.


- [~] Start a brand-new draft PR for the correctness, simplification, Settings, and WHOOP-only audit.
  - Base: `b72ff860660915f5e709d106649820b8a4d284f3`.
  - Branch: `codex/noop-audit-p0-settings-whoop-20260816`.
  - Isolated worktree: `/private/tmp/noop-audit-p0-settings-whoop-20260816`.
  - Preserve the installed app, bundle identity, App Group, keychain, database, and phone data.
  - [x] Read the handoff package and required audit documents in the requested order.
  - [x] Run four bounded read-only `gpt-5.6-luna` / max-reasoning audit lanes; no other subagent model was used.
  - [x] Implement and test Stress presentation modes and dated Home skin-temperature selection.
  - [x] Add the verified-sink bootstrap decision seam and tests without integrating an unproven phone repair.
  - [x] Add searchable Settings and More filtering with stable catalog IDs and preserved closures/actions.
  - [x] Run XcodeGen, the NOOPiOS simulator build, simulator tests, all eight package suites, and source audits.
  - [x] Complete the coverage inventory, root-cause report, migration boundaries, performance evidence, and audit-of-audit.
  - [x] Package reports and copied simulator logs under `docs/audit/2026-08-16/`.
  - [ ] Confirm the installed App Group verified-sink token and current phone trace before changing launch bootstrap.
  - [ ] Identify the first failed skin-temperature pipeline stage from a current database copy and device logs.
  - [ ] Run physical WHOOP, energy, background, radio, thermal, and migration gates.
  - [ ] Commit evidence by scope, push, and create one draft PR; do not merge.
  - [~] Integrate the 2026-08-18 PR #45 Settings/RyanBR handoff from exact source SHA
    `25f64b1cc91d587e784cfc20c1fdc779f7aff806` on local branch
    `integrate/pr45-settings-ryanbr`; preserve local `main` and untracked `outputs/`, run local
    validation only, and keep hosted workflows disabled until user approval.
    - [~] Modernize the integrated Settings, Test Centre, Trends Explore, Quick Actions, About NOOP,
      Sleep/Rhythm, and Stress surfaces with StrandDesign components and Apple HIG behavior; rerun
      local automated and simulator visual gates before any commit or push.
      - [x] Merge the Devices summary and Command Centre into one command-centre-styled route while
        preserving pairing, device management, diagnostics, Test Centre, and protected actions.
      - [x] Derive a live battery-runway estimate from timestamped battery drain observations, with
        bounded confidence and truthful fallback states when the sample is insufficient or charging.
      - [x] Rework the complete Settings route hierarchy into searchable native grouped lists/forms,
        remove decorative row icons, and preserve every existing control and destination through deep routes.
      - [x] Re-run zero-warning audits, warnings-as-errors package/app gates, full simulator tests, and
        visual QA of Devices, Command Centre, Settings search, and representative deep Settings routes.
      - [x] Repair Command Centre contrast, rebuild Test Centre with live command components and focused
        drill-ins, add PaperToast action feedback, then run local tests and Simulator QA before merging.

- [~] #37 Apply the packaged simplifications and high-confidence open-issue root slices at exact
  SHA `439ac11321650920908ee611ad044ecd95a9cc63`.
  - Keep PR #37 draft, open, and unmerged.
  - Preserve the installed app, bundle identity, database, App Group, phone data, schema, scoring,
    BLE commands, and save-before-ACK ordering.
  - [x] Verified both guarded package results byte-for-byte against the exact-source synthetic tree;
    the task changes were already present, so neither package was reapplied.
  - [x] Run the eight Swift package suites, repository source audits, XcodeGen, and NOOPiOS tests:
    2,468 package tests and 472 NOOPiOS tests passed, with one expected skip in each layer.
  - [~] Issue-specific automated and read-only data gates pass. The rejected-history copy contains
    1,513 records, not the expected 154, so no duplicate issue was closed. Hosted CI, signed physical
    WHOOP 5/MG proof, and the small/large-iPhone lifecycle and route visual gates remain required.
  - [~] Physical WHOOP 5/MG QA on Easton's iPhone reproduced a secure-session regression at
    `16eae200`: an owned, CRC-valid GET_HELLO response returned command-specific byte `2`, while
    `Whoop5SecureSession` incorrectly required generic success value `1` and paused recovery after six
    failures. The bounded fix preserves current-session, command, sequence, ATT, notification, and CRC
    gates while treating only GET_HELLO's byte as non-authoritative. No BLE command, notification order,
    ACK order, schema, or phone data changed. NoopPhase34Core passed 120 tests, WhoopProtocol passed 328,
    and NOOPiOS passed 471 with one expected skip. The signed in-place build reached `Active · Full Bond`
    on Easton's WHOOP 5.0/MG, resumed history with received chunks, reported a healthy current packet,
    and executed a user-confirmed protected vibration command. The app container and phone data remained intact.

- [x] #37 Repair WHOOP 5/MG secure-session ownership from exact SHA `93d563d` and close the
  exact-head QA findings reported against `8a833cfa`, `96f4d10a`, and `19353da`.
  - Keep PR #37 draft, open, and unmerged.
  - Preserve bundle identity, phone data, in-place install behavior, and the existing BLE/history pipeline.
  - Require current peripheral, connection generation, secure-attempt epoch, confirmed-write ownership,
    CRC-valid protocol proof, and secure-session history ownership before proprietary work or progress.
  - [x] Close order-independent GET_HELLO proof,
    bounded secure lifecycle, restored-notify rearm, frozen fd4b instances, issued-only callback owners,
    fail-closed WHOOP 5 history admission, truthful pre-proof UI, and exact response-ledger cleanup.
  - [x] Run all eight Swift packages plus the complete iOS suite: 2,368 XCTest cases and 93 Swift
    Testing cases across the packages, plus 457 NOOPiOS tests with one expected skip and zero failures.
    Migration/SQL, query-plan/store, lifecycle, source-contract, and focused audit gates pass.
  - [x] Pass the unsigned generic-iPhone Simulator Release build under Swift 6 warnings-as-errors.
  - [x] Preserve the bundle/project identity and V54/V55/V56 migration sources; add no migration or
    background pipeline.
  - [x] Commit, push, and verify the exact remote PR head without merging or removing draft status.
  - [x] Close the exact-head QA findings reported against `96f4d10a`: connection-bound discovery
    deadline, bounded cross-connection secure recovery, pre-proof protected-frame quarantine,
    result-before-next-write ordering with authentication revocation, and stale standard-HR UI teardown.
  - [x] Close the exact-head QA findings reported against `19353da`: count direct pre-proof disconnects,
    bind restored discovery to one request owner and absolute deadline, classify every documented
    transport-authorization loss, give WHOOP 5 retry timing one owner, and make terminal standard-only
    fallback subscription and status state truthful.
  - [ ] Remaining external gates: restore hosted Actions after the account billing/spend restriction,
    restore signing for team `479HYY24G2`, then run the signed physical-device secure-session and
    Release/background/restoration/radio/energy/memory/thermal qualification on the final SHA.

- [~] #36 Make WHOOP history ingestion durable and UI-responsive.
  - PR #37 remains draft and must not merge before every external gate passes.
  - Preserve the PR #29 shared database pool and save-before-ACK contract.
  - Keep Recovery, Sleep, Strain, SpO2, phone data, and bundle identity unchanged.
  - Required proof: per-frame single-pass classification, durable mapped-raw retention,
    p50/p95/max fixture timing, full package/iOS tests, and separate physical-device gates.
  - Implemented: strict protocol gates; source-scoped trusted progress; one-job queue draining with
    due-work/retry state; restore generation fences; receipt-time V56 repair; mapped-only protected
    capacity; quarantined-archive export/retry/explicit-delete recovery; and six radio-bounded passes.
  - Verified locally during the current repair: WhoopProtocol 326/326, WhoopStore 447/447, and NOOPiOS
    438 tests with one expected skip and zero failures; the unsigned Release compile passes; 47 focused
    queue/restore/radio/frontier/raw-capture tests pass; V54 and V55 source blobs remain unchanged.
  - [x] Local code, regression, Release-compile, recovery-UI visual, and diff gates pass.
  - [ ] Remaining external gates: restore hosted CI after the account billing/spend restriction; add a
    valid Xcode account and provisioning profiles for team 479HYY24G2; then complete the physical-iPhone
    Release/background/restoration/radio/energy/memory/thermal trace. Keep the PR draft and unmerged.

## Sleep repair, 2026-09-06

- [x] Approved Sleep state, data refresh, alarm, and night-detail changes in isolated checkout.
- [x] Verified simulator build, 19 iOS tests, 11 analytics tests, three source audits, and rendered Sleep/alarm surfaces.
- [ ] Review and physical-device validation. Push, merge, and physical install remain separate gates.
