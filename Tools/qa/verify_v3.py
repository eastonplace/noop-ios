"""Fail closed on incomplete module layouts, private artifacts or incomplete test runs."""
import json
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "Tools/ci"))
import classify_pr as policy


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def test_counts(folder):
    texts = [policy.code_only(path.read_text()) for path in folder.rglob("*.swift")]
    testing = sum(len(re.findall(r"@Test\b", text)) for text in texts)
    xctest = sum(len(re.findall(r"\bfunc\s+test\w+\s*\(", text)) for text in texts)
    require(testing + xctest > 0, f"No test declarations in {folder}")
    return testing, xctest


def sources(root):
    import yaml
    project = yaml.safe_load((root / "project.yml").read_text())
    expected = {name: {"path": "Modules/" + name} for name in policy.V3_MODULES}
    require(project["packages"] == expected, "All reviewed local packages must be present")
    for name in expected:
        folder = root / "Modules" / name
        policy.module_manifest((folder / "Package.swift").read_text(), name)
        test_counts(folder / "Tests" / (name + "Tests"))
    targets = project["targets"]
    for name, folder, scheme in [("NOOPiOSTests", "Tests/Native", "NOOPiOS"),
                                 ("NOOPCoachUITests", "Tests/UI", "NOOPCoachUI")]:
        require(targets[name]["sources"] in ([folder], [{"path": folder}]), f"Missing test root {folder}")
        require(project["schemes"][scheme]["test"]["targets"] == [name], "Expected unfiltered test target " + name)
        test_counts(root / folder)
    app = targets["NOOPiOS"]
    widget = targets["NOOPiOSWidgets"]
    require(project["settings"]["base"]["TARGETED_DEVICE_FAMILY"] == "1", "iPhone target required")
    require({d.get("package") for d in app["dependencies"] if "package" in d} == set(expected),
            "App dependency inventory changed")
    require({"target": "NOOPiOSWidgets"} in app["dependencies"], "Missing embedded extension")
    for target, suffix in ((app, ""), (widget, ".widgets")):
        require(target["settings"]["base"]["PRODUCT_BUNDLE_IDENTIFIER"] == "com.eastonplace.noop" + suffix,
                "Application identity changed")
        entitlements = target["entitlements"]["properties"]
        require(entitlements["com.apple.security.application-groups"] == ["$(APP_GROUP_ID)"], "Shared group changed")
        require(not entitlements.get("get-task-allow"), "Unexpected debug entitlement")
    require(project["settings"]["base"]["APP_GROUP_ID"] == "group.com.eastonplace.noop", "App group identity changed")
    require(app["entitlements"]["properties"]["com.apple.developer.healthkit"] is True, "Missing HealthKit entitlement")
    for key in ("NSBluetoothAlways", "NSHealthShare", "NSHealthUpdate", "NSLocationWhenInUse",
                "NSMicrophone", "NSSpeechRecognition"):
        require(app["info"]["properties"][key + "UsageDescription"].strip(), "Missing purpose string " + key)
    privacy = plistlib.loads((root / "App/Resources/PrivacyInfo.xcprivacy").read_bytes())
    require(not privacy.get("NSPrivacyTracking") and not privacy.get("NSPrivacyTrackingDomains"),
            "Tracking requires privacy review")
    reasons = {row["NSPrivacyAccessedAPIType"] for row in privacy["NSPrivacyAccessedAPITypes"]
               if row["NSPrivacyAccessedAPITypeReasons"]}
    require(all("NSPrivacyAccessedAPICategory" + category in reasons
                for category in ("UserDefaults", "FileTimestamp", "SystemBootTime", "DiskSpace")),
            "Missing privacy API declarations")
    files = policy.files_at(root, "HEAD")
    policy.module_inventory(root, "HEAD", files)
    policy.module_tests(root, "HEAD", files)
    for path in files:
        if path.startswith(("App/", "Shared/", "Extension/", "Modules/", "Tests/", "Verification/")):
            require(not path.lower().endswith((".sqlite", ".sqlite-wal", ".sqlite-shm", ".db", ".db-wal",
                                               ".db-shm", ".xcappdata", ".mobileprovision", ".p12")),
                    "Private artifact in source: " + path)
    subprocess.run([sys.executable, "Verification/Tools/guard.py"], cwd=root, check=True)


def package_results(text, testing, xctest):
    # Native XCTest and Swift Testing can coexist in a package. Both runners print
    # zero tests when the other runner owns all tests, so check each independently.
    require(testing + xctest > 0, "Empty package inventory")
    text = re.sub(r"\x1b\[[0-9;]*m", "", text)
    require(not re.search(r"\bskipped\b|\bfailed\b", text, re.I), "Skipped or failed package test")
    swift = re.findall(r"Test run with (\d+) tests?(?: in \d+ suites?)? passed", text)
    objc = re.findall(r"Executed (\d+) tests?, with 0 failures?", text)
    require(not testing or (swift and int(swift[-1]) == testing), "Swift Testing count mismatch")
    require(not xctest or (objc and int(objc[-1]) == xctest), "XCTest count mismatch")


def result_bundle(plan, kind, summary, tree):
    require(plan["layout"] == "Modules" and plan["mode"] == "full", "Missing full 3.0 plan")
    expected = plan["native_inventory"] if kind == "native" else plan["ui_tests"]
    require(expected and len(set(expected)) == len(expected), "Missing or duplicate test selectors")
    require(summary["result"] == "Passed" and summary["passedTests"] == summary["totalTestCount"] == len(expected)
            and summary["failedTests"] == summary["skippedTests"] == 0
            and not summary.get("expectedFailures"), "Missing, skipped or failed tests")
    cases = []
    def visit(node):
        if node["nodeType"] == "Test Case":
            require(node["result"] == "Passed", "Incomplete case")
            cases.append(node["nodeIdentifier"].removesuffix("()"))
        for child in node.get("children", []):
            visit(child)
    for root in tree["testNodes"]:
        visit(root)
    width = 1 if kind == "native" else 2
    def normalize(items):
        return sorted("/".join(item.split("/")[-width:]) for item in items)
    require(normalize(cases) == normalize(expected), "Executed test identifiers differ from plan")


def main(args):
    if args == ["sources"]:
        sources(ROOT)
    elif len(args) == 3 and args[0] == "package":
        require(args[1] in policy.V3_MODULES, "Unreviewed package")
        folder = ROOT / "Modules" / args[1] / "Tests" / (args[1] + "Tests")
        package_results(Path(args[2]).read_text(), *test_counts(folder))
    elif len(args) == 3 and args[0] in {"native", "ui"}:
        plan = json.loads(Path(args[1]).read_text())
        policy.validate_plan(plan)
        require(plan["tested_sha"] == policy.git(ROOT, "rev-parse", "HEAD").decode().strip(), "Wrong tested revision")
        def read(kind):
            return json.loads(subprocess.check_output(["xcrun", "xcresulttool", "get", "test-results",
                                                       kind, "--path", args[2]]))
        result_bundle(plan, args[0], read("summary"), read("tests"))
    else:
        raise ValueError("Use sources, package NAME LOG or native/ui PLAN RESULT")
    print("Verified 3.0", args[0])


if __name__ == "__main__":
    main(sys.argv[1:])
