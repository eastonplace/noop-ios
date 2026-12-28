#!/bin/sh
# Run against an independent, clean checkout of the release baseline. Does not edit it.
set -eu
if [ "$#" != 1 ]; then
    echo 'Usage: sh Tools/compare-reads.sh /path/to/2.0.4-checkout' >&2
    exit 2
fi
reference=$(cd "$1" && pwd)
here=$(CDPATH='' cd "$(dirname "$0")"/.. && pwd)
test "$(git -C "$reference" rev-parse HEAD)" = '7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf'
git -C "$reference" diff --quiet HEAD -- Packages
scratch=$(mktemp -d)
mkdir -p "$scratch"/Sources/Fixture
ln -s "$reference"/Packages/WhoopStore "$scratch"/WhoopStore
for name in NoopPhase34Core WhoopProtocol OuraProtocol; do
    ln -s "$reference"/Packages/"$name" "$scratch"/"$name"
done
ln -s "$here" "$scratch"/NOOPStorage
cp "$here"/Tools/ReadComparison.swift "$scratch"/Sources/Fixture/main.swift
cat > "$scratch"/Package.swift <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "Fixture",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "WhoopStore"), .package(path: "NOOPStorage")],
    targets: [.executableTarget(name: "Fixture", dependencies: ["WhoopStore", "NOOPStorage"])]
)
SWIFT
echo "Temporary benchmark package: $scratch"
cd "$scratch"
swift run -c release -j 3 Fixture
