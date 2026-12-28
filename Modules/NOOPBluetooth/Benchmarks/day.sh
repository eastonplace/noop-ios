#!/bin/bash
# Compare the same modeled callbacks and writes with/without traffic accounting.
set -euo pipefail
cd "$(dirname "$0")/.."
base=225ccb5d767bc2faece842dd7055da1eaf9009c0
scratch=$(mktemp -d "${TMPDIR:-/tmp}/noop-day.XXXXXXXX")
echo "$base vs working tree in $scratch"
git archive --output="$scratch/base.tar" "$base" Sources Package.swift
tar -xf "$scratch/base.tar" -C "$scratch"
tests="$scratch/Tests/NOOPBluetoothTests"
mkdir -p "$tests"
sed '/^struct WireTests/,$d' Tests/NOOPBluetoothTests/WireTests.swift > "$tests/Captures.swift"
sed '/^struct SessionTests/,$d' Tests/NOOPBluetoothTests/SessionTests.swift > "$tests/Day.swift"
cat >> "$tests/Day.swift" <<'SWIFT'
@Test func modeledDay() async throws {
    for family in StrapFamily.allCases {
        let frame = Wire.encode(family, [40, 0, 0, 0, 0, 0, 0, 0, 81, 0])
        let sample = family == .whoop4 ? Captures.old : Captures.new
        let marker = Wire.encode(family, [49, 1, 1])
        let end = Wire.encode(family, [49, 1, 2] + Array(repeating: 0, count: 10) + [1,2,3,4,5,6,7,8])
        let done = Wire.encode(family, [49, 1, 3])
        for quiet in [false, true] {
            let f = Fixture(family), r = f.radio, client = f.client
            r.hasBatteryProfile = family == .whoop5
            client.setBackground(true)
            f.verify()
            var elapsed = 0, completed = 0
            while elapsed + client.backgroundMinutes * 60 <= 86400 {
                let seconds = client.backgroundMinutes * 60
                elapsed += seconds
                let c = try #require(client.ready)
                c.autoSync = nil // verify() cancels the initial timer. Drive it manually.
                if quiet {
                    c.lastLive = .now.advanced(by: .seconds(-seconds))
                } else {
                    for second in 1...seconds {
                        r.notify([0, 80], 37)
                        r.notify(frame)
                        if second.isMultiple(of: 100) { try #require(await client.flushLive()) }
                    }
                }
                c.lastHistory = .now.advanced(by: .seconds(-seconds))
                c.lastBatteryRequest = c.lastHistory // No battery notifications in either profile.
                #if CURRENT
                // The rearm cooldown also runs on ContinuousClock. Our host
                // replay executes many hours of quiet maintenance in < 1s.
                c.lastRearm = c.lastRearm?.advanced(by: .seconds(-seconds))
                let instant = ContinuousClock.now
                try #require(client.maintenanceDeadline(c, at: instant) == instant)
                #endif
                let before = r.writes.count, reads = r.batteryReads.count
                client.maintain(c)
                f.drain()
                if family == .whoop5 { f.response(34, [1] + Array(repeating: 0, count: 64)); f.drain() }
                try #require(c.history?.startedOnWire == true)
                let commands = r.writes.dropFirst(before).map { $0.0[family.headerSize + 2] }
                try #require(commands.count { $0 == 3 } == (quiet ? 1 : 0))
                try #require(commands.count { $0 == 22 } == 1)
                try #require(commands.count { $0 == 26 } == (family == .whoop4 ? 1 : 0))
                try #require(r.batteryReads.count - reads == (family == .whoop5 ? 1 : 0))
                if completed == 3 {
                    let old = r.link
                    r.send(.lost(old, "simulated outage"))
                    f.verify()
                    r.send(.value(old, 37, Data([0, 45])))
                    f.sync()
                }
                if !quiet {
                    r.notify(marker)
                    for _ in 0..<seconds { r.notify(sample) }
                    r.notify(end)
                    try await eventually { r.writes.last?.0[family.headerSize + 2] == 23 }
                    r.written()
                }
                r.notify(done)
                try #require(client.status == .ready(f.device))
                completed += 1
            }
            try #require(await client.flushLive())
            try #require(completed == (quiet ? 28 : 96))
            try #require(f.writes.count { $0 == 23 } == (quiet ? 0 : completed))
            let live = f.store.batches.filter { !$0.historical }.reduce(0) { $0 + $1.samples.count }
            let saved = f.store.batches.filter { $0.historical }.reduce(0) { $0 + $1.samples.count }
            let bytes = r.writes.reduce(0) { $0 + $1.0.count }
            try #require(live == (quiet ? 0 : 172800) && saved == (quiet ? 0 : 86400) && r.links.count == 2)
            #if CURRENT
            let stats = client.workload
            try #require(stats.liveSamples == live && stats.historicalSamples == saved)
            try #require(stats.syncCompletions == completed && stats.syncFailures == 1 && stats.linkFailures == 1)
            try #require(stats.writtenBytes == bytes && stats.writes == r.writes.count)
            print("INPUT", family, quiet, "notifications", stats.receivedValues, "bytes", stats.receivedBytes, "standard", stats.standardBytes)
            #endif
            print("DAY", family, quiet, "completed", completed, "writes", r.writes.count, "bytes", bytes,
                  "batteryProfileCalls", r.batteryReads.count, "live", live, "history", saved)
            client.disconnect()
        }
        let f = Fixture(family)
        f.verify()
        var times = [Double]()
        for trial in 0..<19 {
            let start = clock()
            for _ in 0..<64 {
                for _ in 0..<100 {
                    f.radio.notify([0, 80], 37)
                    f.radio.notify(frame)
                }
                try #require(await f.client.flushLive())
            }
            let ms = Double(clock() - start) * 1000 / Double(CLOCKS_PER_SEC)
            if trial >= 4 { times.append(ms) }
            try #require(f.store.batches.reduce(0) { $0 + $1.samples.count } == 12800)
            f.store.batches.removeAll()
        }
        print("CPU", family, "12800 mixed live callbacks, median process ms", times.sorted()[7])
        f.client.disconnect()
    }
}
SWIFT
for variant in reference current; do
    echo "$variant"
    if [[ "$variant" == current ]]; then cp Sources/NOOPBluetooth/*.swift "$scratch/Sources/NOOPBluetooth/"; fi
    swift test --package-path "$scratch" -j 2 -c release -Xswiftc "-D$(echo "$variant" | tr a-z A-Z)" --filter modeledDay | tee "$scratch/$variant.log"
    grep '^DAY ' "$scratch/$variant.log" > "$scratch/$variant.day"
    [[ $(wc -l < "$scratch/$variant.day") -eq 4 ]]
done
diff -u "$scratch/reference.day" "$scratch/current.day"
