#!/usr/bin/env python3
"""Count checked-out Swift lines under app, shared, widget and local library roots.

Compare clean checkouts. Separate production, test and old Oura library totals.
Exclude generators, measurement and verification utilities and package manifests.
"""
from pathlib import Path
from subprocess import check_output
import argparse
import collections

def measure(root, new):
    app = {"App", "Shared", "Extension", "Strand"} if new else {"Strand", "StrandiOS", "StrandiOSShared", "StrandiOSWidgets"}
    package = "Modules" if new else "Packages"
    tests = {"Tests"} if new else {"StrandiOSTests", "StrandiOSUITests"}
    files = check_output(["git", "ls-files", "-z", "*.swift"], cwd=root).decode().split("\0")
    counts = collections.defaultdict(collections.Counter)
    for path in map(Path, filter(None, files)):
        parts = path.parts
        if parts[0] in app or (parts[0] == package and len(parts) >= 4 and parts[2] == "Sources"):
            bucket = "source"
        elif parts[0] in tests or (parts[0] == package and parts[2] == "Tests"):
            bucket = "tests"
        else:
            continue
        lines = (root / path).read_bytes().splitlines()
        counts[bucket].update(files=1, lines=len(lines), nonblank=sum(bool(line.strip()) for line in lines))
        if bucket == "source" and parts[:2] == ("Packages", "OuraProtocol"):
            counts["oura"].update(files=1, lines=len(lines))
    return counts

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path, help="2.0.4 worktree")
    parser.add_argument("candidate", type=Path, nargs="?", default=Path.cwd(), help="3.0 worktree")
    args = parser.parse_args()
    for path, new in [(args.reference, False), (args.candidate, True)]:
        print(check_output(["git", "rev-parse", "HEAD"], cwd=path).decode().strip())
        for kind, values in sorted(measure(path, new).items()):
            print(kind, dict(values))
