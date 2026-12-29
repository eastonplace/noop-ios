<p align="center">
  <img src="App/Resources/Assets.xcassets/AppIcon.appiconset/icon_1024.png" alt="NOOP" width="88">
</p>

# NOOP 3.0 for iPhone

NOOP reads supported WHOOP signals over Bluetooth, stores history on the iPhone, and calculates daily metrics locally. Local features work without a WHOOP cloud account. The app is independent of WHOOP. Its scores are estimates and have no clinical validation.

**Review build 262** uses [2.0.4 build 256](https://github.com/eastonplace/noop-ios/commit/7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf) for compatibility and compares iPhone features with [RyanBR’s NOOP](https://github.com/ryanbr/noop/commit/2a1de7609843b095505274ad6fc811757210be80). See the [implementation comparison and remaining device checks](docs/3.0/Current-parity.md). The app targets iPhone only, starting at iOS 17.

## Around the app

| Tab | Start here |
| --- | --- |
| Today | Review Recovery, Sleep and Strain, inspect readings, open a planned workout or review a completed activity. Recorded activities appear before pending plans and pinned measurements. |
| Train | Build a weekly plan or schedule a specific workout or routine, record a run, start a Quick Lift or resume a session. A plan can stay on its local day or use a specific time. |
| Sleep | Compare time asleep with need, inspect stages, edit times, review naps and plan for tonight. |
| Trends | Compare metrics, open Coach or share a report. Use the list icon by Calendar for dated values. In Insights, tap a weekday or drag the recovery comparison cutoff. |

Coach and Journal open in context. Opt in separately to notifications, Live Activities, widget details and Apple Health. Lock Screen updates depend on iOS and fresh strap readings. [Strava](docs/3.0/Strava.md) is optional and uses an athlete’s own registration. Only new, eligible run recordings can enter the automatic queue. GPS and heart rate start off. Check visibility on the actual account before relying on it.

## Open an isolated preview

Install Xcode with an iPhone simulator runtime and XcodeGen. The build uses Swift 6, complete concurrency checking and local Swift packages. Run from the repository root.

```sh
xcodegen generate
xcodebuild -project Strand.xcodeproj -scheme NOOPiOS -configuration Debug \
  -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

Open `Strand.xcodeproj` in Xcode, select **NOOPiOS** and a disposable iPhone simulator. Add `--demo-seed --noop-qa --demo-state planned --demo-reset` to the Run arguments on the first preview. Remove `--demo-reset` before subsequent launches to retain edits. Other examples include `empty`, `onboarding`, `offline`, `nap`, `signals`, `motion` and `power`. These fixtures compile only for the simulator.

## Development and verification

Edit [project.yml](project.yml) to change targets, capabilities or the version. `App/` owns the iPhone screens, permissions and lifecycle. `Modules/` contains [13 focused Swift packages](docs/3.0/Plan.md). `Shared/` contains the app and extension models and rendering. `Extension/` owns WidgetKit and ActivityKit registration. The prior version history lives in [AppChangelog.swift](Strand/System/AppChangelog.swift).

Run a focused check while editing, then use an isolated simulator for the [complete local verification](Tools/ci/Module-transition.md). It checks the committed revision, including source safeguards, module tests, the unsigned iOS Release build, native tests and UI journeys. The full run requires Python 3.10 or newer and PyYAML 6.0.3.

```sh
swift test -j 2 --package-path Modules/NOOPLogic -Xswiftc -warnings-as-errors
python3 -B -m unittest discover -s Verification/Tools
xcrun simctl list devices available
# Set this to a disposable test iPhone simulator.
export NOOP_SIMULATOR_UDID='<simulator UDID>'
bash Tools/qa/run_integration_verification.sh
```

Preserve the signed app identity, app group and existing data when qualifying an upgrade. Keep real health records, captures, credentials, exports, generated projects and build products out of Git. An unresolved privacy operation can prevent reopening the original library. Follow the [interrupted cleanup procedure](docs/3.0/Interrupted-cleanup.md) before attempting recovery.

## Reference

- [Release checks, benchmarks and on-device acceptance](docs/3.0/Qualification.md)
- [Interface decisions](docs/3.0/Interaction-design.md) and [Shortcuts](docs/3.0/Shortcuts.md)
- [Bluetooth and measured workloads](Modules/NOOPBluetooth/README.md) and [scoring comparisons](Modules/NOOPMetrics/Verification/PAIRED.md)
- [License](LICENSE), [notices](NOTICE) and [attribution](ATTRIBUTION.md)

Easton Place leads this iPhone fork. Background formulas build on [my-whoop](https://github.com/johnmiddleton12/my-whoop), [goose](https://github.com/b-nnett/goose) and [NoopApp/noop](https://github.com/NoopApp/noop).
