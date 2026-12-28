// Built by compare-reads.sh against both the pinned v62 WhoopStore and this package.
// Only a fresh temporary synthetic database is ever opened.
import Foundation
import WhoopStore
import NOOPStorage
import SQLite3
import Darwin

let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
defer { try? FileManager.default.removeItem(at: directory) }

let raw = directory.appendingPathComponent("whoop.sqlite")
let device = "my-whoop"
let begin = 1_728_000_000
let count = 86_400

func seed() throws {
    var db: OpaquePointer?
    guard sqlite3_open_v2(raw.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { throw StorageError.invalidDatabase }
    defer { sqlite3_close_v2(db) }
    let sql = """
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<\(count-1))
        INSERT INTO hrSample(deviceId,ts,bpm) SELECT 'my-whoop',\(begin)+i,50+i%100 FROM n
        """
    guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw StorageError.invalidDatabase }
}

func unix(_ time: Int) -> Date { Date(timeIntervalSince1970: Double(time)) }
func cpu() -> Double { Double(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID))/1e6 }
func wall() -> Double { Double(clock_gettime_nsec_np(CLOCK_MONOTONIC))/1e6 }

let initial = try await WhoopStore(path: raw.path)
try await initial.close()
try seed()
let old = try await WhoopStore(path: raw.path)
let migrated = try HealthStore(url: directory.appendingPathComponent("overlay.sqlite"), legacyURL: raw)
let fresh = try HealthStore(url: directory.appendingPathComponent("new.sqlite"))
let token = try await fresh.activate(.init(id: device, model: "WHOOP 4.0"))
let fixture: [SensorSample] = (0..<count).map {
    SensorSample(.heartRate, at: unix(begin + $0), value: Double(50 + $0 % 100), transport: "historical")
}
let t0 = wall(), c0 = cpu()
try await fresh.ingest(SensorBatch(id: "batch", samples: fixture), for: token)
print("Native ingest incl. receipt, \(count) points, wall ms \(wall()-t0), CPU ms \(cpu()-c0)")

@MainActor func chart(_ implementation: Int, offset: Int) async throws -> [Double] {
    let start = begin + offset
    let end = begin + count - offset
    if implementation == 0 {
        return try await old.hrBuckets(deviceId: device, from: start, to: end - 1, bucketSeconds: 300).map(\.bpm)
    }
    return try await (implementation == 1 ? migrated : fresh)
        .buckets(.heartRate, from: unix(start), to: unix(end), interval: 300, source: device).map(\.mean)
}

@MainActor func load(_ implementation: Int) async throws -> [Double] {
    if implementation == 0 {
        return try await old.hrSamples(deviceId: device, from: begin, to: begin + count - 1, limit: count)
            .map { Double($0.bpm) }
    }
    return try await (implementation == 1 ? migrated : fresh)
        .samples(.heartRate, from: unix(begin), to: unix(begin + count), source: device, limit: count).map(\.value)
}

for implementation in 0...2 {
    let t = wall(), c = cpu()
    let result = try await chart(implementation, offset: 0)
    precondition(result == [Double](repeating: 99.5, count: 288))
    print("First full day query (0=v2, 1=legacy, 2=native) \(implementation) ms wall \(wall()-t) CPU \(cpu()-c)")
}
for test in ["overlapping-chart-window", "repeated-chart-window", "read-all-HR"] {
    var elapsed = [[Double]](repeating: [], count: 3)
    var cycles = elapsed
    for trial in 0...15 {
        let offset = test == "overlapping-chart-window" ? (trial + 1) * 300 : 0
        let expected = test == "read-all-HR" ? fixture.map(\.value)
            : [Double](repeating: 99.5, count: (count - 2 * offset) / 300)
        for i in 0...2 {
            let impl = (trial + i) % 3
            let t = wall(), c = cpu()
            let result = try await (test == "read-all-HR" ? load(impl) : chart(impl,offset: offset))
            let dt = wall()-t, dc = cpu()-c
            precondition(result == expected, "values or coverage differ")
            if trial != 0 { elapsed[impl].append(dt); cycles[impl].append(dc) }
        }
    }
    for (i, name) in ["v2.0.4","v3-legacy","v3-native"].enumerated() {
        print("\(test) \(name) ms p50 \(elapsed[i].sorted()[7]) p95 \(elapsed[i].max()!) CPU p50 \(cycles[i].sorted()[7])")
    }
}

try await old.close()
await migrated.close()
await fresh.close()
