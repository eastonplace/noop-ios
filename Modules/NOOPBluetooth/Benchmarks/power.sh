#!/bin/bash
# Radio-free replay. One immutable workload, built twice outside the checkout.
set -euo pipefail
cd "$(dirname "$0")/.."
base=3b7d0f799782b736d303b29ea8c8884c39273877
scratch=$(mktemp -d "${TMPDIR:-/tmp}/noop-power.XXXXXXXX")
echo "$base → working tree. Temporary build: $scratch"
git archive --output="$scratch/reference.tar" "$base" Sources Package.swift
tar -xf "$scratch/reference.tar" -C "$scratch"
tests="$scratch/Tests/NOOPBluetoothTests"
mkdir -p "$tests"
sed '/^struct WireTests/,$d' Tests/NOOPBluetoothTests/WireTests.swift > "$tests/Captures.swift"
sed '/^struct SessionTests/,$d' Tests/NOOPBluetoothTests/SessionTests.swift > "$tests/Replay.swift"
cat >> "$tests/Replay.swift" <<'SWIFT'
@Test func powerReplay() async throws {
    for family in [StrapFamily.whoop4, .whoop5] {
        let f = Fixture(family)
        f.verify()
        let frame = Wire.encode(family, [40, 0, 0, 0, 0, 0, 0, 0, 81, 0])
        f.radio.notify(frame)
        f.client.setWorkout(true)
        f.drain()
        let old = f.radio.link
        f.client.setBackground(true)
        f.radio.send(.lost(old, "test drop"))
        f.verify()
        f.radio.notify(frame)
        f.radio.send(.value(old, 5, Data(frame)))
        let c = try #require(f.client.ready)
        c.lastLive = .now.advanced(by: .seconds(-31))
        c.lastBatteryRequest = .now.advanced(by: .seconds(-181))
        f.client.maintain(c)
        f.drain()
        try #require(await f.client.flushLive())
        let samples = f.store.batches.flatMap(\.samples)
        try #require(samples.compactMap(\.bpm) == [81, 81] && f.radio.links.count == 2)
        let startup: [UInt8] = family == .whoop4 ? [26, 10, 10, 63, 11, 26, 3] : [145, 145, 146, 147, 26, 3]
        #if REFERENCE
        let expected = startup + [3] + startup + [26, 3]
        #else
        let expected = startup + startup + [26, 3]
        #endif
        try #require(f.writes == expected)
        let bytes = f.radio.writes.reduce(0) { $0 + $1.0.count }
        print("POWER", family, "writes", f.writes, "count", f.writes.count, "bytes", bytes, "samples", samples.count)
        f.client.disconnect()

        let count = 32768
        for payload in [Data([0, 81]), Data([16, 81, 0, 3, 0, 4])] {
            var cpu: [Double] = []
            for trial in 0..<19 {
                var beats = 0, intervals = 0
                let start = clock()
                for _ in 0..<count {
                    #if REFERENCE
                    let row = Sensors.standard(Array(payload), device: f.device, now: Captures.now)
                    #else
                    let row = Sensors.standard(payload, device: f.device, now: Captures.now)
                    #endif
                    beats += row?.bpm ?? 0
                    intervals += row?.rr.reduce(0, +) ?? 0
                }
                let ms = Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC)
                try #require(beats == 81 * count && intervals == (payload.count == 2 ? 0 : 1750 * count))
                if trial >= 4 { cpu.append(ms) }
            }
            print("POWER", family, "2A37 bytes", payload.count, count, "readings median process CPU ms", cpu.sorted()[7])
        }
    }
}
SWIFT
for variant in reference current; do
    echo "$variant"
    if [[ "$variant" == current ]]; then cp Sources/NOOPBluetooth/*.swift "$scratch/Sources/NOOPBluetooth/"; fi
    swift test --package-path "$scratch" -j 2 -c release -Xswiftc "-D$(echo "$variant" | tr a-z A-Z)" --filter powerReplay | tee "$scratch/$variant.log"
    [[ $(grep -c 'POWER ' "$scratch/$variant.log") -eq 6 ]]
done
