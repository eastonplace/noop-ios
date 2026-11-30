#!/usr/bin/env python3
"""Compare chart selection with its previous linear scan, using the current production helper.

Run: python3 Tools/bench/chart_selection.py [--swiftc /path/to/swiftc]
The benchmark compiles in a temporary directory and prints JSON. It requires Swift and Foundation,
but not SwiftUI, an Apple SDK, or package dependencies. It measures selection, not UI rendering.
"""
from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--swiftc", default=shutil.which("swiftc"))
    args = parser.parse_args()
    if not args.swiftc:
        parser.error("Swift compiler not found. Pass --swiftc /path/to/swiftc.")

    root = Path(__file__).resolve().parents[2]
    design = root / "Packages/StrandDesign/Sources/StrandDesign"
    chart = (design / "TrendChart.swift").read_text()
    # Extract the exact Foundation-only value model; leave the SwiftUI chart implementation in place.
    start = chart.index("public struct TrendPoint:")
    end = chart.index("\npublic struct TrendChart:", start)
    model = "import Foundation\n" + chart[start:end]
    selector = (design / "TrendPointSelection.swift").read_text()
    driver = Path(__file__).with_suffix(".swift").read_text()
    flags = ["-O", "-whole-module-optimization"]

    with tempfile.TemporaryDirectory(prefix="noop-chart-selection-") as temporary:
        work = Path(temporary)
        sources = [work / "TrendPoint.swift", work / "TrendPointSelection.swift", work / "main.swift"]
        for source, contents in zip(sources, [model, selector, driver]):
            source.write_text(contents)
        binary = work / "chart-selection"
        subprocess.run([args.swiftc, *flags, *map(str, sources), "-o", str(binary)], check=True)
        run = subprocess.run([str(binary)], check=True, text=True, capture_output=True)
        report = json.loads(run.stdout)

    report["compiler"] = subprocess.check_output([args.swiftc, "--version"], text=True).strip()
    report["compile_flags"] = flags
    report["architecture"] = platform.machine()
    report["production_selector_sha256"] = hashlib.sha256(selector.encode()).hexdigest()
    report["scope"] = "Synthetic lookup timing only. No app, frame-rate, energy, or device claims."
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
