import Foundation

struct CSVRow {
    let columns: [String: Int]
    let cells: [String]

    func has(_ key: String) -> Bool { columns[key] != nil }
    func text(_ keys: String...) -> String? { match(keys) }
    private func match(_ keys: [String]) -> String? {
        for key in keys {
            if let i = columns[key], i < cells.count, !cells[i].isEmpty { return cells[i] }
        }
        return nil
    }

    func number(_ keys: String..., within bounds: ClosedRange<Double> = 0...1_000_000) throws -> Double? {
        guard let raw = match(keys) else { return nil }
        let value = raw.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: ",", with: ".")
        guard let number = Double(value), number.isFinite, bounds.contains(number) else { throw ImportIssue.malformed }
        return number
    }

    func bool(_ keys: String...) throws -> Bool? {
        guard let raw = match(keys) else { return nil }
        switch raw.lowercased() {
        case "yes", "true", "1", "y": return true
        case "no", "false", "0", "n": return false
        default: throw ImportIssue.malformed
        }
    }

    static func read(_ bytes: Data, _ visit: (CSVRow) throws -> Void) throws {
        let prefix = bytes.prefix(8192).prefix { $0 != 10 && $0 != 13 }
        let delimiter: UInt8 = prefix.contains(59) && !prefix.contains(44) ? 59 : 44
        var columns = [String: Int]()
        var cells = [String]()
        var field = [UInt8]()
        var quoted = false
        var closed = false
        var index = bytes.starts(with: [239,187,191]) ? 3 : 0
        var lines = 0
        while index <= bytes.count {
            if index.isMultiple(of: 32768) { try Task.checkCancellation() }
            let byte = index == bytes.count ? 10 : bytes[index]
            index += 1
            guard byte != 0, field.count <= 65_536 else { throw ImportIssue.bounds }
            if quoted {
                if byte == 34 {
                    if index < bytes.count, bytes[index] == 34 { field.append(byte); index += 1 }
                    else { quoted = false; closed = true }
                } else { field.append(byte) }
            } else if byte == delimiter || byte == 13 || byte == 10 {
                guard let value = String(bytes: field, encoding: .utf8), cells.count < 128 else { throw ImportIssue.malformed }
                cells.append(value.trimmingCharacters(in: .whitespacesAndNewlines))
                field.removeAll(keepingCapacity: true)
                closed = false
                if byte == delimiter { continue }
                defer { cells.removeAll(keepingCapacity: true) }
                guard cells.contains(where: { !$0.isEmpty }) else { continue }
                lines += 1
                guard lines <= 150_000 else { throw ImportIssue.tooMany }
                if columns.isEmpty {
                    for (i, cell) in cells.enumerated() {
                        let name = cell.lowercased().filter { $0.isNumber || $0.isLetter }
                        guard !name.isEmpty else { continue }
                        guard columns.updateValue(i, forKey: name) == nil else { throw ImportIssue.duplicate }
                    }
                    guard !columns.isEmpty else { throw ImportIssue.unsupported }
                } else { try visit(CSVRow(columns: columns, cells: cells)) }
            } else if byte == 34 && field.isEmpty && !closed {
                quoted = true
            } else {
                guard !closed, byte != 34 else { throw ImportIssue.malformed }
                field.append(byte)
            }
        }
        guard !quoted else { throw ImportIssue.malformed }
    }
}

enum Timestamp {
    static func offset(_ raw: String?) throws -> TimeZone {
        var zone = (raw ?? "").uppercased()
        if zone.hasPrefix("UTC") || zone.hasPrefix("GMT") { zone.removeFirst(3) }
        if zone.isEmpty || zone == "Z" { return .gmt }
        zone.removeAll(where: { $0 == ":" })
        guard let sign = zone.first, sign == "+" || sign == "-", zone.count == 5,
              zone.dropFirst().allSatisfy(\.isNumber),
              let hour = Int(zone.dropFirst().prefix(2)), let minute = Int(zone.suffix(2)),
              minute < 60, hour <= 18, let value = TimeZone(secondsFromGMT: (hour * 60 + minute) * (sign == "-" ? -60 : 60))
        else { throw ImportIssue.malformed }
        return value
    }

    static func parse(_ raw: String?, _ zone: TimeZone = .gmt) throws -> Date? {
        guard let raw else { return nil }
        let value = Array(raw.utf8)
        guard (19...40).contains(value.count), value[4] == 45, value[7] == 45, value[10] == 32 || value[10] == 84,
              value[13] == 58, value[16] == 58 else { throw ImportIssue.malformed }
        func number(_ i: Int, _ count: Int = 2) throws -> Int {
            var result = 0
            for b in value[i..<i+count] {
                guard b >= 48, b <= 57 else { throw ImportIssue.malformed }
                result = 10 * result + Int(b - 48)
            }
            return result
        }
        var index = 19
        var fraction = 0.0
        if value.count > index && value[index] == 46 {
            index += 1
            let start = index
            while index < value.count, (48...57).contains(value[index]) { index += 1 }
            guard (1...9).contains(index-start) else { throw ImportIssue.malformed }
            fraction = try Double(number(start, index-start)) / pow(10, Double(index-start))
        }
        let suffix = String(decoding: value[index...], as: UTF8.self).trimmingCharacters(in: .whitespaces)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try suffix.isEmpty ? zone : offset(suffix)
        let parts = try DateComponents(year: number(0, 4), month: number(5), day: number(8),
                                       hour: number(11), minute: number(14), second: number(17))
        guard (1970...2100).contains(parts.year ?? 0), parts.isValidDate(in: calendar),
              let date = calendar.date(from: parts) else { throw ImportIssue.malformed }
        return date.addingTimeInterval(fraction)
    }
}
