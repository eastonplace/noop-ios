#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/noop-bench.XXXXXX")"
swiftc -O -whole-module-optimization -parse-as-library Modules/NOOPLogic/Sources/NOOPLogic/SignalSeries.swift Verification/Tools/ChartBenchmark.swift -o "$scratch/charts"
"$scratch/charts"
