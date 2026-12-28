#!/bin/bash
# Synthetic maintenance opportunities, no device or live commands.
set -euo pipefail
cd "$(dirname "$0")/.."
base=4addd845325745d1ba3ecf4d4e60ad2a6c8f2977
scratch=$(mktemp -d /private/tmp/noop-cadence.XXXXXXXX)
echo "$base vs working tree in $scratch"
git archive --output="$scratch/base.tar" "$base" Sources Package.swift
tar -xf "$scratch/base.tar" -C "$scratch"
tests="$scratch/Tests/NOOPBluetoothTests"
mkdir -p "$tests"
sed '/^struct WireTests/,$d' Tests/NOOPBluetoothTests/WireTests.swift > "$tests/Captures.swift"
sed '/^struct SessionTests/,$d' Tests/NOOPBluetoothTests/SessionTests.swift > "$tests/Cadence.swift"
cat >> "$tests/Cadence.swift" <<'SWIFT'
@Test func matchedCadence() async throws {
    for family in StrapFamily.allCases {
        for notifications in [false, true] {
            let f = Fixture(family), radio = f.radio, client = f.client
            radio.hasBatteryProfile = family == .whoop5
            client.setBackground(true)
            f.verify()
            let c = try #require(client.ready)
            c.autoSync = nil
            let initial = radio.writes.count, reads = radio.batteryReads.count
            for index in 0..<12 {
                let old = ContinuousClock.now.advanced(by: .seconds(-900))
                c.lastHistory = old
                c.lastBatteryRequest = old
                #if CURRENT
                // Advance the observation clock too, when modeled.
                if c.lastBatteryObservation != nil { c.lastBatteryObservation = old }
                #endif
                if notifications && index % 3 != 2 {
                    if family == .whoop5 { radio.notify([63], 19) }
                    else {
                        var event: [UInt8] = [48, 1, 3, 0]
                        event.appendLE(UInt32(1_799_999_980 + index))
                        event += [0, 0, 0, 0, 0, 118, 2, 0, 0, 216, 14, 0, 0, 0, 0]
                        radio.notify(Wire.encode(family, event))
                    }
                    try #require(c.level == 63)
                }
                radio.notify([0, 80], 37)
                client.maintain(c)
                f.drain()
                if family == .whoop5 { f.response(34, [1] + Array(repeating: 0, count: 64)); f.drain() }
                try #require(c.history?.startedOnWire == true)
                radio.notify(Wire.encode(family, [49, 1, 1]))
                radio.notify(family == .whoop4 ? Captures.old : Captures.new)
                radio.notify(Wire.encode(family, [49, 1, 2] + Array(repeating: 0, count: 10) + [1,2,3,4,5,6,7,8]))
                try await eventually { f.writes.last == 23 }
                radio.written()
                radio.notify(Wire.encode(family, [49, 1, 3]))
                try #require(client.status == .ready(f.device))
            }
            try #require(await client.flushLive())
            let live = f.store.batches.filter { !$0.historical }.flatMap(\.samples).count
            let saved = f.store.batches.filter(\.historical).flatMap(\.samples).count
            let commands = f.writes.dropFirst(initial)
            let checks = commands.filter { $0 == 26 }.count + radio.batteryReads.count - reads
            let acks = commands.filter { $0 == 23 }.count
            try #require(acks == 12 && saved == 12 && live == 12 && client.workload.syncCompletions == 12)
            #if CURRENT
            try #require(checks == (notifications ? 4 : 12))
            #else
            try #require(checks == 12)
            #endif
            print("CADENCE", family, "fresh", notifications ? 8 : 0, "battery", checks,
                  "writes", commands.count, "acks", acks, "live", live, "history", saved)
            client.disconnect()
        }
    }
}
SWIFT
for variant in reference current; do
    echo "$variant"
    if [[ "$variant" == current ]]; then cp Sources/NOOPBluetooth/*.swift "$scratch/Sources/NOOPBluetooth/"; fi
    swift test --package-path "$scratch" -j 2 -Xswiftc -warnings-as-errors \
        -Xswiftc "-D$(echo "$variant" | tr a-z A-Z)" --filter matchedCadence | tee "$scratch/$variant.log"
    [[ $(grep -c 'CADENCE ' "$scratch/$variant.log") -eq 4 ]]
done
