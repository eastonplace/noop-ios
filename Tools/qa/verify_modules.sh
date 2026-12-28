#!/bin/bash
# Local 3.0 qualification. A failed stage, absent tool or empty suite is fatal.
set -euo pipefail
cd "$(dirname "$0")/../.."
out="${2:-$(mktemp -d "${TMPDIR:-/tmp}/noop-checks.XXXXXXXX")}"
mkdir -p "$out"
out="$(cd "$out" && pwd)"
echo "Verification output at $out"
revision=$(git rev-parse HEAD)
if [[ -n "$(git status --porcelain --untracked-files=normal -- App Shared Extension Tests Modules project.yml Verification Strand Tools/ci Tools/qa)" ]]; then
  echo "Qualification requires committed sources, tests and checks" >&2
  exit 1
fi
python3 -I Tools/ci/load_plan.py --base "$revision" --head "$revision" --tested-sha "$revision" \
  --event workflow_dispatch --full --output "$out/plan.json"
python3 Tools/qa/verify_v3.py sources
for audit in privacy_artifact_contract_audit project_hygiene_audit whats_new_release_audit test_v3_bridge test_ci_packages_workflow; do
  python3 "Tools/qa/$audit.py"
done
python3 - "$out/plan.json" > "$out/modules" <<'PYTHON'
import json, sys
with open(sys.argv[1]) as stream:
    plan = json.load(stream)
if plan["layout"] != "Modules" or not plan["host_packages"]:
    raise SystemExit("Missing module inventory")
print(*plan["host_packages"], sep="\n")
PYTHON
source Tools/qa/module_benchmarks.sh
while IFS= read -r module; do
  swift test --package-path "Modules/$module" -j 2 -Xswiftc -warnings-as-errors 2>&1 | tee "$out/$module.txt"
  python3 Tools/qa/verify_v3.py package "$module" "$out/$module.txt"
done < "$out/modules"
if [[ "$1" == bundle ]]; then exit 0; fi
[[ "$1" == integration ]]
: "${NOOP_SIMULATOR_UDID:?Choose a disposable iPhone simulator for integration verification}"
xcodegen generate
xcodebuild -scheme NOOPiOS -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath "$out/release" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO build 2>&1 | tee "$out/release.txt"
python3 Tools/qa/verify_v3.py release "$out/release/Build/Products/Release-iphoneos/NOOP.app"
for kind in native ui; do
  scheme=NOOPiOS
  if [[ "$kind" == ui ]]; then scheme=NOOPCoachUI; fi
  xcodebuild -scheme "$scheme" -configuration Debug -destination "platform=iOS Simulator,id=$NOOP_SIMULATOR_UDID" \
    -parallel-testing-enabled NO -derivedDataPath "$out/derived" -resultBundlePath "$out/$kind.xcresult" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO test 2>&1 | tee "$out/$kind.txt"
  python3 Tools/qa/verify_v3.py "$kind" "$out/plan.json" "$out/$kind.xcresult"
done
