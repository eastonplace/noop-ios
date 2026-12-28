"""Offline fixtures for the protected v2 to module transition."""
import copy
import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import yaml
import verify_v3 as verify
import validate_gate as gate

ci = verify.policy


class TransitionTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "Fixture")
        self.git("config", "user.email", "fixture@example.invalid")
        self.write(ci.POLICY_PATH, Path(ci.__file__).read_text())
        self.write("Packages/WhoopProtocol/Package.swift", self.manifest("WhoopProtocol"))
        self.write("project.yml", "name: Strand")
        self.base = self.commit()
        self.git("rm", "-qr", "Packages")
        self.write("Verification/Tools/guard.py", "raise RuntimeError('do not execute during planning')")
        self.write("App/Resources/PrivacyInfo.xcprivacy", "fixture")
        for module in ci.V3_MODULES:
            self.write(f"Modules/{module}/Package.swift", self.manifest(module))
            self.write(f"Modules/{module}/Sources/{module}/File.swift", "struct File {}")
            self.write(f"Modules/{module}/Tests/{module}Tests/File.swift", "@Test func run() {}")
        for selector in ci.V3_UI:
            cls, method = selector.split("/")
            self.write(f"Tests/UI/{method}.swift", f"class {cls}: XCTestCase {{ func {method}() {{}} }}")
        for method in ci.V3_NATIVE:
            self.write(f"Tests/Native/{method}.swift", f"@MainActor @Test func {method}() {{}}")

    @staticmethod
    def manifest(name):
        return ('import PackageDescription\nlet package = Package(name: "' + name +
                '", platforms: [.iOS(.v17), .macOS(.v14)], targets: [.testTarget(name: "' + name + 'Tests")])')

    def write(self, path, value):
        target = self.root / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(value)

    def git(self, *args):
        return subprocess.check_output(["git", *args], cwd=self.root, text=True).strip()

    def commit(self):
        self.git("add", "-A")
        self.git("commit", "-qm", "fixture")
        return self.git("rev-parse", "HEAD")

    def test_protected_base_runs_every_module_and_preserves_contexts(self):
        self.write(ci.POLICY_PATH, "raise RuntimeError('untrusted head')")
        head = self.commit()
        output = self.root / "plan.json"
        subprocess.run([sys.executable, "-I", str(verify.ROOT / "Tools/ci/load_plan.py"),
                        "--repo", str(self.root), "--base", self.base, "--head", head,
                        "--event", "pull_request", "--output", str(output)], check=True)
        plan = json.loads(output.read_text())
        self.assertEqual(plan["mode"], "full")
        self.assertEqual(plan["native_tests"], ["NOOPiOSTests"])
        self.assertEqual(set(plan["native_inventory"]), ci.V3_NATIVE)
        self.assertEqual(len(plan["ui_tests"]), len(ci.V3_UI))
        self.assertEqual(set(plan["host_packages"]), ci.V3_MODULES)
        self.assertEqual({x["package"] for x in plan["host_matrix"] if not x["run"]}, set(ci.LEGACY_HOST_PACKAGES))
        self.assertEqual(gate.validate_plan(plan, head_sha=head, tested_sha=head), [])
        for field in ("package_validation", "native_inventory", "host_packages", "ui_tests"):
            bad = copy.deepcopy(plan)
            bad[field].pop()
            bad["plan_hash"] = gate.plan_digest(bad)
            self.assertTrue(gate.validate_plan(bad, head_sha=head, tested_sha=head), field)
        self.assertTrue(gate.validate_plan(plan, head_sha=head, tested_sha=self.base))

    def test_additive_coverage_and_unknown_selectors(self):
        self.write("Tests/UI/Extra.swift", "final class Extra: XCTestCase { func testOneMore() {} }")
        self.write("Tests/Native/Extra.swift", "@Test @MainActor func oneMore() {}")
        head = self.commit()
        plan = ci.classify(self.root, self.base, head)
        self.assertIn("NOOPCoachUITests/Extra/testOneMore", plan["ui_tests"])
        self.assertIn("oneMore", plan["native_inventory"])
        self.write("Tests/UI/Extra.swift", "struct Unknown { func testOneMore() {} }")
        with self.assertRaises(ci.PlanError):
            ci.classify(self.root, head, self.commit())

    def test_incomplete_and_mixed_sources_rejected(self):
        paths = ["Verification/Tools/guard.py", "App/Resources/PrivacyInfo.xcprivacy",
                 "Modules/NOOPLogic/Package.swift", "Modules/NOOPLogic/Tests/NOOPLogicTests/File.swift",
                 "Tests/UI/testEmptyStateIsActionable.swift", "Tests/Native/aLateReadingAfterOffWristCannotBringBackALiveNumber.swift"]
        for path in paths:
            original = (self.root / path).read_text()
            (self.root / path).unlink()
            with self.subTest(path=path), self.assertRaises(ci.PlanError):
                ci.classify(self.root, self.base, self.commit())
            self.write(path, original)
        self.write("Packages/Old/Package.swift", self.manifest("Old"))
        with self.assertRaises(ci.PlanError):
            ci.classify(self.root, self.base, self.commit())

    def test_only_literal_local_module_shorthand(self):
        text = '''import PackageDescription
let modules = ["NOOPLogic", "NOOPStorage"]
let package = Package(name: "NOOPPipeline", platforms: [.iOS(.v17), .macOS(.v14)],
    dependencies: modules.map { .package(path: "../" + $0) },
    targets: [.target(name: "NOOPPipeline", dependencies: modules.map { .product(name: $0, package: $0) }),
              .testTarget(name: "NOOPPipelineTests")])'''
        self.assertEqual(ci.module_manifest(text, "NOOPPipeline")["dependencies"], ["NOOPLogic", "NOOPStorage"])
        for bad in (text.replace("NOOPLogic", "Outside"), text.replace("../", "/tmp/"),
                    text.replace("modules.map", "other.map"), text.replace("NOOPLogic", "NOOPStorage"),
                    text.replace("modules =", "modules = dynamic() +")):
            with self.assertRaises(ci.PlanError):
                ci.module_manifest(bad, "NOOPPipeline")


class EvidenceTests(unittest.TestCase):
    def test_swiftpm_requires_both_runners_and_no_skips(self):
        log = "Executed 4 tests, with 0 failures (0 unexpected)\n✔ Test run with 6 tests in 1 suite passed after 0.05 seconds."
        verify.package_results(log, 6, 4)
        for bad in ("", log.splitlines()[0], log.splitlines()[1], log.replace("6 tests", "5 tests"),
                    log + "\nTest run skipped", log + "\nTest failed"):
            with self.assertRaises(ValueError):
                verify.package_results(bad, 6, 4)

    def test_generated_products_are_both_iphone_only(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        bundle = Path(temp.name) / "NOOP.app"
        widget = bundle / "PlugIns/NOOPWidgets.appex"
        widget.mkdir(parents=True)
        def product(target, family, build="258"):
            info = dict(CFBundleIdentifier="com.eastonplace.noop" + (".widgets" if target == widget else ""),
                        UIDeviceFamily=family, CFBundleSupportedPlatforms=["iPhoneOS"],
                        CFBundleShortVersionString="3.0.0", CFBundleVersion=build)
            (target / "Info.plist").write_bytes(plistlib.dumps(info))
        product(bundle, [1])
        product(widget, [1])
        verify.release_bundle(bundle)
        for target in (widget, bundle):
            product(target, [1, 2])
            with self.assertRaisesRegex(ValueError, "iPhone only"):
                verify.release_bundle(bundle)
            product(target, [1])
        product(widget, [1], build="257")
        with self.assertRaisesRegex(ValueError, "releases differ"):
            verify.release_bundle(bundle)

    def test_xcresult_requires_test_identity_and_complete_counts(self):
        plan = dict(mode="full", layout="Modules", native_inventory=["safety"], ui_tests=["NOOPCoachUITests/HistoryTests/testSleep"])
        summary = dict(result="Passed", passedTests=1, totalTestCount=1, failedTests=0, skippedTests=0)
        node = dict(nodeType="Test Case", result="Passed", nodeIdentifier="AppTests/safety()")
        tree = {"testNodes": [dict(nodeType="Test Plan", children=[node])]}
        verify.result_bundle(plan, "native", summary, tree)
        for field in ("skippedTests", "failedTests", "expectedFailures"):
            with self.assertRaises(ValueError):
                verify.result_bundle(plan, "native", dict(summary, **{field: 1}), tree)
        with self.assertRaises(ValueError):
            verify.result_bundle(plan, "ui", summary, tree)
        node["nodeIdentifier"] = "HistoryTests/testSleep()"
        verify.result_bundle(plan, "ui", summary, tree)
        node["result"] = "Skipped"
        with self.assertRaises(ValueError):
            verify.result_bundle(plan, "ui", summary, tree)

    def test_workflows_require_behavior_and_execution_proof(self):
        def steps(file, job):
            workflow = yaml.load((verify.ROOT / ".github/workflows" / file).read_text(), Loader=yaml.BaseLoader)
            return workflow["jobs"][job]["steps"]
        app = {item.get("id"): item.get("run", "") for item in steps("app-build.yml", "build-and-test")}
        self.assertIn("generic/platform=iOS'", app["safety"])
        self.assertIn("Verification/Tools/guard.py", app["safety"])
        self.assertIn("verify_v3.py release", app["safety"])
        self.assertIn("verify_v3.py release", (verify.ROOT / "Tools/qa/verify_modules.sh").read_text())
        for kind in ("native", "ui"):
            self.assertIn(f"verify_v3.py {kind}", app[kind])
        package = next(s for s in steps("swift-packages.yml", "test") if s["name"] == "Test selected package")
        self.assertIn("verify_v3.py package", package["run"])
        self.assertIn("set -euo pipefail", package["run"])
        subprocess.run(["bash", "-n"], input=package["run"], text=True, check=True)


if __name__ == "__main__":
    unittest.main()
