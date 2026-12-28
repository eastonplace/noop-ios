#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
reference=7130e7705c1ad68a9ec5f17ff04bc76e8bc906bf
scratch=$(mktemp -d "${TMPDIR:-/tmp}/noop-replay.XXXXXXXX")
echo "Reference $reference. Scratch output in $scratch"
swift --version
git -C ../.. archive --output="$scratch/reference.tar" "$reference" Packages/WhoopProtocol
tar -xf "$scratch/reference.tar" -C "$scratch"
swift build --package-path "$scratch/Packages/WhoopProtocol" --scratch-path "$scratch/reference" --target WhoopProtocol -j 3 -c release
swift build --scratch-path "$scratch/current" -j 3 -c release
a="$scratch/reference/release"
b="$scratch/current/release"
if [[ -f "$a/WhoopProtocol.o" ]]; then
    objects=(-I "$a" -I "$b" "$a/WhoopProtocol.o" "$b/NOOPBluetooth.o")
else
    objects=(-I "$a/Modules" -I "$b/Modules" "$a/WhoopProtocol.build/"*.swift.o "$b/NOOPBluetooth.build/"*.swift.o)
fi
swiftc -O -parse-as-library "${objects[@]}" Benchmarks/Compare.swift -o "$a/compare"
"$a/compare"
