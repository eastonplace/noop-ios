import Foundation
import Testing

@testable import NOOPTraining

private func route() -> TrainingRecord {
    var result = TrainingRecord(
        id: UUID(), title: "Private title", sport: "Running", start: noon, end: plus(90), note: "Private notes")
    result.route = [
        fix(0, 0), fix(1, 0.00001),
        TrainingPoint(date: plus(80), latitude: 10, longitude: 42, segment: 1, accuracy: 5),
        TrainingPoint(date: plus(90), latitude: 10, longitude: 42.00001, segment: 1, accuracy: 4),
    ]
    result.heartRate = [TrainingPulse(date: plus(1), bpm: 123, segment: 0)]
    return result
}

@Test func gpxPreservesPauseAndMatchingPulseOnly() throws {
    var record = route()
    record.sport = "Rock & roll <test>"
    let file = try TrainingRouteExport.data(for: record, format: .gpx)
    let xml = String(decoding: file, as: UTF8.self)
    #expect(XMLParser(data: file).parse())
    #expect(xml.components(separatedBy: "<trkseg>").count == 3)
    #expect(xml.contains("<ele>65.0</ele>"))
    #expect(xml.contains("Rock &amp; roll &lt;test&gt;"))
    #expect(xml.contains("<gpxtpx:hr>123</gpxtpx:hr>"))
    #expect(xml.components(separatedBy: "<gpxtpx:hr>").count == 2)
    #expect(!xml.contains("Private"))
}

@Test func fitHasValidChecksumsAndExcludesGapDistanceAndPausedTime() throws {
    let file = try TrainingRouteExport.data(for: route(), format: .fit)
    func crc(_ bytes: Data) -> UInt16 {
        var result: UInt16 = 0
        for byte in bytes {
            result ^= UInt16(byte)
            for _ in 0..<8 {
                let bit = result & 1
                result >>= 1
                if bit != 0 { result ^= 0xa001 }
            }
        }
        return result
    }
    #expect(file[8..<12].elementsEqual(".FIT".utf8))
    #expect(crc(file.prefix(14)) == 0)
    #expect(crc(file) == 0)
    func read(_ cursor: Int, _ count: Int) -> Int {
        (0..<count).reduce(0) { $0 | (Int(file[cursor + $1]) << ($1 * 8)) }
    }
    #expect(read(4, 4) == file.count - 16)
    var pos = 14
    var definitions: [UInt8: (Int, [(Int, Int)])] = [:]
    var pauses = 0
    var points = 0
    var sessions = 0
    while pos < file.count - 2 {
        let tag = file[pos]
        pos += 1
        if tag & 64 != 0 {
            let id = read(pos + 2, 2)
            let count = Int(file[pos + 4])
            pos += 5
            definitions[tag & 15] = (id, (0..<count).map { (Int(file[pos + $0 * 3]), Int(file[pos + $0 * 3 + 1])) })
            pos += count * 3
        } else {
            let (message, fields) = try #require(definitions[tag])
            var row: [Int: Int] = [:]
            for (id, width) in fields {
                row[id] = read(pos, width)
                pos += width
            }
            if message == 21 && row[1] == 4 { pauses += 1 }
            if message == 20 {
                points += 1
                #expect(row[3] == (points == 2 ? 123 : 255))
            }
            if message == 18 {
                sessions += 1
                #expect(row[7] == 90_000)
                #expect(row[8] == 11_000)
                #expect((219...222).contains(row[9] ?? -1))
                #expect(row[5] == 1)
            }
        }
    }
    #expect(pos == file.count - 2)
    #expect(pauses == 2 && points == 4 && sessions == 1)
}

@Test func malformedRoutesAreRejectedBeforeSharing() {
    for format in TrainingRouteExport.Format.allCases {
        var record = route()
        record.route = []
        #expect(throws: TrainingRouteExport.Failure.missing) {
            try TrainingRouteExport.data(for: record, format: format)
        }
        record.route = [fix(0, 0), fix(1, .nan)]
        #expect(throws: TrainingRouteExport.Failure.invalid) {
            try TrainingRouteExport.data(for: record, format: format)
        }
        record.route = [fix(0, 0), fix(0, 10)]
        #expect(throws: TrainingRouteExport.Failure.invalid) {
            try TrainingRouteExport.data(for: record, format: format)
        }
    }
}
