#!/bin/bash
# Compare the original 3.0 queue with the current source. No radio or local database.
set -euo pipefail
cd "$(dirname "$0")/.."
reference=1d4bab4e65f52b0ca8c7617b9df1f72ca107f26a
scratch=$(mktemp -d "${TMPDIR:-/tmp}/noop-delivery.XXXXXXXX")
echo "Reference $reference. Scratch output in $scratch"
git archive --output="$scratch/reference.tar" "$reference" Sources Package.swift
tar -xf "$scratch/reference.tar" -C "$scratch"
tests="$scratch/Tests/NOOPBluetoothTests"
mkdir -p "$tests"
sed '/^struct WireTests/,$d' Tests/NOOPBluetoothTests/WireTests.swift > "$tests/Captures.swift"
sed -e '/^struct SessionTests/,$d' \
    -e 's/var batches:/let receipt = AsyncStream<Void>.makeStream(); var batches:/' \
    -e 's/batches.append(batch)/batches.append(batch); receipt.continuation.finish()/' \
    Tests/NOOPBluetoothTests/SessionTests.swift > "$tests/Replay.swift"
cat >> "$tests/Replay.swift" <<'SWIFT'
@Test(.timeLimit(.minutes(1))) func syntheticBursts() async throws {
    for history in [false, true] {
        let count = history ? 4094 : 128
        var cpu = [Double](), wall = [Double](), receive = [Double]()
        for trial in 0..<35 {
            let f = Fixture(), clockStart: clock_t
            f.verify()
            if history { f.sync() }
            let frame = history ? Captures.new : [16, 80, 0, 3]
            let start = ContinuousClock.now
            clockStart = clock()
            if history { f.radio.notify(Captures.start) }
            for _ in 0..<count { f.radio.notify(frame, history ? 5 : 37) }
            if history { f.radio.notify(Captures.end) }
            let initial = start.duration(to: .now).components
            var iterator = f.store.receipt.stream.makeAsyncIterator()
            _ = await iterator.next()
            let cpuDuration = Double(clock() - clockStart) * 1000 / Double(CLOCKS_PER_SEC)
            let duration = start.duration(to: .now).components
            try #require(f.store.batches.count == 1 && f.store.batches.first?.samples.count == count)
            if trial >= 4 {
                receive.append(Double(initial.seconds) * 1000 + Double(initial.attoseconds) / 1e15)
                cpu.append(cpuDuration)
                wall.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            }
            f.client.disconnect()
        }
        print(history ? "4094 history frames" : "128 live readings",
              "median ms receipt", receive.sorted()[15], "wall", wall.sorted()[15], "process CPU", cpu.sorted()[15])
    }
}
SWIFT
for variant in original current; do
    echo "$variant"
    if [[ "$variant" == current ]]; then cp Sources/NOOPBluetooth/*.swift "$scratch/Sources/NOOPBluetooth/"; fi
    swift test --package-path "$scratch" -j 2 -c release --filter syntheticBursts
done
