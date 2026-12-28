import Foundation

struct FIT {
    private struct Definition {
        let number: Int
        let big: Bool
        var fields = [(key: Int, size: Int)]()
    }

    static func read(_ data: Data, now: Date) throws -> Parsed {
        guard data.count >= 14, data[8..<12].elementsEqual(".FIT".utf8) else { throw ImportIssue.malformed }
        let header = Int(data[0])
        let end = try header + data.little(4, 4)
        guard [12,14].contains(header), end + 2 == data.count else { throw ImportIssue.malformed }
        guard try checksum(data) == 0 else { throw ImportIssue.checksum }

        var position = header
        var definitions = [Int: Definition]()
        var track = Track()
        var timestamp: Int?
        var messages = 0
        var sessionSeen = false
        func next(_ size: Int = 1, big: Bool = false) throws -> Int {
            guard size > 0, position + size <= end else { throw ImportIssue.malformed }
            defer { position += size }
            if size > 4 { return 0 }
            if !big { return try data.little(position, size) }
            var result = 0
            for i in 0..<size { result = (result << 8) | Int(data[position + i]) }
            return result
        }
        while position < end {
            messages += 1
            guard messages < 500_000 else { throw ImportIssue.tooMany }
            if messages.isMultiple(of: 512) { try Task.checkCancellation() }
            let record = try next()
            let compressed = record & 128 != 0
            let local = compressed ? (record >> 5) & 3 : record & 15
            if !compressed && record & 64 != 0 {
                _ = try next()
                let architecture = try next()
                guard architecture == 0 || architecture == 1 else { throw ImportIssue.malformed }
                let big = architecture == 1
                var definition = Definition(number: try next(2, big: big), big: big)
                for developer in [false, true] where !developer || record & 32 != 0 {
                    let count = try next()
                    for _ in 0..<count {
                        let key = try next()
                        let size = try next()
                        _ = try next()
                        guard size > 0 else { throw ImportIssue.malformed }
                        definition.fields.append((developer ? -1 : key, size))
                    }
                }
                guard !definition.fields.isEmpty else { throw ImportIssue.malformed }
                definitions[local] = definition
                continue
            }
            guard let definition = definitions[local] else { throw ImportIssue.malformed }
            var values = [Int: Int]()
            if compressed {
                guard let prior = timestamp, definition.fields.first?.key == 253 else { throw ImportIssue.malformed }
                let offset = record & 31
                values[253] = prior + ((offset - (prior & 31)) & 31)
            }
            for (key, size) in definition.fields {
                if key == 253 && compressed { continue }
                let value = try next(size, big: definition.big)
                guard key >= 0, size <= 4 else { continue }
                let signed = definition.number == 20 && (key == 0 || key == 1)
                if value != (signed ? 0x7fffffff : (1 << (size * 8)) - 1) { values[key] = value }
            }
            if let time = values[253] { timestamp = time }
            func fitDate(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds) + 631_065_600) }
            func coordinate(_ raw: Int) -> Double { Double(Int32(truncatingIfNeeded: raw)) * 180 / 2_147_483_648 }
            switch definition.number {
            case 21:
                if values[0] == 0, values[1] == 4 { track.segment += 1 }
            case 20:
                guard let seconds = values[253] else { continue }
                try track.add(at: fitDate(seconds), lat: values[0].map(coordinate), lon: values[1].map(coordinate),
                              altitude: (values[78] ?? values[2]).map { Double($0) / 5 - 500 }, bpm: values[3])
            case 18:
                guard !sessionSeen else { throw ImportIssue.unsupported }
                sessionSeen = true
                track.start = values[2].map(fitDate)
                track.end = values[253].map(fitDate)
                if track.end == nil, let elapsed = values[7] { track.end = track.start?.addingTimeInterval(Double(elapsed) / 1000) }
                track.duration = values[8].map { Double($0) / 1000 }
                track.meters = values[9].map(Double.init).map { $0 / 100 }
                track.energy = values[11].map(Double.init)
                track.averageHR = values[16]
                track.peakHR = values[17]
                let sports = [1:"Running",2:"Cycling",4:"Fitness equipment",5:"Swimming",10:"Training",11:"Walking",
                              13:"Strength training",14:"Cardio",15:"Rowing",17:"Hiking"]
                track.sport = sports[values[5] ?? 0] ?? "Workout"
            default: break
            }
        }
        var output = Parsed(origin: "FIT")
        output.history.workouts = [try track.stored("fit", now: now)]
        return output
    }

    static func checksum(_ bytes: Data) throws -> UInt16 {
        var sum: UInt16 = 0
        for (offset, byte) in bytes.enumerated() {
            if offset.isMultiple(of: 65536) { try Task.checkCancellation() }
            sum ^= UInt16(byte)
            for _ in 0..<8 { sum = (sum >> 1) ^ (sum & 1 == 1 ? 0xa001 : 0) }
        }
        return sum
    }
}
