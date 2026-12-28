# iPhone module validation

Land this policy by itself on the protected 2.0.4 base first. The loader and gate use the exact base commit. A single PR deleting the old layout and introducing this policy would still be evaluated by the old policy. Keep the current required names, event triggers and shadow gate.

The 2.0.4 app retains the original lane selection and nine source contracts plus nine native harnesses. For the rewrite, remove the retired project roots, retain `Strand/System/AppChangelog.swift` and add `Verification/Tools/guard.py` with the replacement behavior contracts. That script must run from the root using standard Python on Linux and macOS and return nonzero on incomplete or failed checks. The new layout cannot qualify until it exists.

All module-layout revisions require full validation. The protected classifier reads Git objects without evaluating Swift. It accepts literal dependency lists and the two checked local SwiftPM map expressions. Changes to the 13-module set or test declaration format require policy review. The eight retired host check names remain explicitly planned Linux skips alongside the 13 selected macOS jobs. New Swift Testing methods and XCTest UI journeys are discovered on top of a mandatory safety subset.

Source audits validate the project, permissions, privacy, test membership, release history, behavior guard and CI fixtures. The macOS job requires the guard and unsigned generic iOS Release build before simulator tests. Both result bundles must contain exactly the planned methods with no failures, skips or expected failures. Host suites check Swift Testing and XCTest counts separately. The three synthetic timing cases are enabled for qualification. Timing values do not determine success.

## Local verification

Use Python 3.10+ with PyYAML 6.0.3. Classifier fixtures need Git and no app build.

```sh
python3 Tools/qa/test_v3_bridge.py
python3 -m unittest discover -s Tools/qa -p 'test_ci_*.py'
```

On a clean committed module checkout, `python3 Tools/qa/verify_v3.py sources` runs source and behavior checks. `bash Tools/qa/validate_bundle.sh` also runs host packages. For full integration set `NOOP_SIMULATOR_UDID` to a disposable iPhone simulator and run `bash Tools/qa/run_integration_verification.sh` on macOS with Xcode and XcodeGen. Each run needs a fresh output directory. Review all evidence on the exact release revision before publication.
