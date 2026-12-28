#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
reference=97542191c93ba7ba3b7acc5bd2ce1b1b004345ca
root=$(mktemp -d "${TMPDIR:-/tmp}/noop-launch.XXXXXXXX")
printf 'Fixture root %s\n' "$root"
for revision in before after; do
    package="$root/$revision/NOOPTraining"
    mkdir -p "$package/Tests/NOOPTrainingTests" "$package/Sources/NOOPTraining/Resources/Moves"
    # Same dependencies and catalog in both variants. No image or UI work.
    git -C .. archive "$reference" NOOPMetrics/Package.swift NOOPMetrics/Sources NOOPMetrics/Tests > "$root/metrics.tar"
    tar -xf "$root/metrics.tar" -C "$root/$revision"
    git archive "$reference" Package.swift 'Sources/NOOPTraining/*.swift' Sources/NOOPTraining/Resources/library.json > "$root/training.tar"
    tar -xf "$root/training.tar" -C "$package"
    cp Benchmarks/LaunchComparison.swift "$package/Tests/NOOPTrainingTests/"
    if [[ "$revision" == after ]]; then
        cp Sources/NOOPTraining/*.swift "$package/Sources/NOOPTraining/"
        sed -i '' 's/await model.restore() \/\/ launch/await model.prepareForLaunch() \/\/ launch/' "$package/Tests/NOOPTrainingTests/LaunchComparison.swift"
    fi
    if [[ "${1:-}" != "--prepare-only" ]]; then
        printf '%s\n' "$revision"
        swift test --package-path "$package" -c release -j 2 --filter compareTrainingLaunch
    fi
done
