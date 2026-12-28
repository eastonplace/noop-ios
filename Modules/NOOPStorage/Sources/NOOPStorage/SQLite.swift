import Foundation
import SQLite3

// Internal, single-owner handles. Statements cannot escape the actor through the public API.
enum Value {
    case text(String), integer(Int64), number(Double), blob(Data), null
    static func optional(_ value: String?) -> Self { value.map(Self.text) ?? .null }
    static func optional(_ value: Data?) -> Self { value.map(Self.blob) ?? .null }
    static func optional(_ value: Double?) -> Self { value.map(Self.number) ?? .null }
}

private func check(_ code: Int32) throws {
    guard code == SQLITE_OK else { throw StorageError.sqlite(code) }
}

final class Rows {
    private let handle: OpaquePointer
    init(_ db: OpaquePointer, _ sql: String) throws {
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw StorageError.invalid("statement") }
        handle = statement
    }

    deinit { sqlite3_finalize(handle) }

    @discardableResult func bind(_ values: [Value]) throws -> Rows {
        guard Int(sqlite3_bind_parameter_count(handle)) == values.count else { throw StorageError.invalid("bindings") }
        try check(sqlite3_reset(handle))
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            switch value {
            case let .text(s):
                let count = s.utf8.count
                guard count <= Int(Int32.max) else { throw StorageError.invalid("text size") }
                try check(sqlite3_bind_text(handle, index, s, Int32(count), transient))
            case let .blob(d):
                if d.isEmpty { try check(sqlite3_bind_zeroblob(handle, index, 0)) }
                else {
                    try d.withUnsafeBytes { bytes in
                        try check(sqlite3_bind_blob64(handle, index, bytes.baseAddress, UInt64(bytes.count), transient))
                    }
                }
            case let .integer(n): try check(sqlite3_bind_int64(handle, index, n))
            case let .number(n):
                guard n.isFinite else { throw StorageError.invalid("nonfinite") }
                try check(sqlite3_bind_double(handle, index, n))
            case .null: try check(sqlite3_bind_null(handle, index))
            }
        }
        return self
    }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case let error: throw StorageError.sqlite(error)
        }
    }

    func execute(_ bindings: [Value]) throws {
        try bind(bindings)
        guard try !next() else { throw StorageError.invalid("unexpected row") }
    }

    func empty(_ i: Int32) -> Bool { sqlite3_column_type(handle, i) == SQLITE_NULL }
    func isNumeric(_ i: Int32) -> Bool {
        let type = sqlite3_column_type(handle, i)
        return type == SQLITE_INTEGER || type == SQLITE_FLOAT
    }
    func int(_ i: Int32) -> Int64 { sqlite3_column_int64(handle, i) }
    func integer(_ i: Int32) -> Int? { empty(i) ? nil : Int(int(i)) }
    func requiredNumber(_ i: Int32) -> Double { sqlite3_column_double(handle, i) }
    func number(_ i: Int32) -> Double? { empty(i) ? nil : requiredNumber(i) }
    func string(_ i: Int32) -> String? {
        guard let bytes = sqlite3_column_text(handle, i) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(handle, i))), as: UTF8.self)
    }
    func data(_ i: Int32) -> Data? {
        guard !empty(i) else { return nil }
        guard let bytes = sqlite3_column_blob(handle, i) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(handle, i)))
    }
    func decoded<T: Decodable>(_ i: Int32, as: T.Type = T.self) throws -> T {
        guard let payload = data(i) else { throw StorageError.invalidDatabase }
        return try JSONDecoder().decode(T.self, from: payload)
    }
}

final class Database {
    private(set) var handle: OpaquePointer?

    convenience init(_ url: URL, readOnly: Bool = false) throws {
        guard url.isFileURL else { throw StorageError.invalid("database URL") }
        try self.init(path: url.path, readOnly: readOnly)
    }

    convenience init() throws {
        try self.init(path: ":memory:", readOnly: false)
    }

    private init(path: String, readOnly: Bool) throws {
        var opened: OpaquePointer?
        let mode = readOnly ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        let result = sqlite3_open_v2(path, &opened, mode | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil)
        guard result == SQLITE_OK, let opened else {
            if let opened { sqlite3_close_v2(opened) }
            throw StorageError.sqlite(result)
        }
        handle = opened
        try check(sqlite3_busy_timeout(opened, 2_000))
        try exec("PRAGMA trusted_schema=OFF; PRAGMA foreign_keys=ON; PRAGMA temp_store=MEMORY;")
    }

    deinit { close() }

    func close() {
        if let handle { sqlite3_close_v2(handle) }
        handle = nil
    }

    func raw() throws -> OpaquePointer {
        guard let handle else { throw StorageError.closed }
        return handle
    }

    func exec(_ sql: String) throws {
        try check(sqlite3_exec(try raw(), sql, nil, nil, nil))
    }

    func prepare(_ sql: String) throws -> Rows { try Rows(raw(), sql) }
    func rows(_ sql: String, _ args: [Value] = []) throws -> Rows { try prepare(sql).bind(args) }
    func run(_ sql: String, _ args: [Value] = []) throws { try prepare(sql).execute(args) }

    func scalar(_ sql: String, _ args: [Value] = []) throws -> String? {
        let stmt = try rows(sql, args)
        return try stmt.next() ? stmt.string(0) : nil
    }

    func bytes(_ sql: String, _ args: [Value] = []) throws -> Data? {
        let stmt = try rows(sql, args)
        return try stmt.next() ? stmt.data(0) : nil
    }

    func transaction<T>(_ work: () throws -> T) throws -> T {
        try exec("BEGIN IMMEDIATE")
        do {
            let result = try work()
            try exec("COMMIT")
            return result
        } catch {
            do { try exec("ROLLBACK") } catch { close() }
            throw error
        }
    }
}

func key(_ value: String) throws {
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          value.utf8.count <= 512, !value.utf8.contains(0) else { throw StorageError.invalid("identifier") }
}

func encoded<T: Encodable>(_ value: T) throws -> Data {
    let data = try JSONEncoder().encode(value)
    try checkSize(data)
    return data
}

func checkSize(_ data: Data?) throws {
    guard (data?.count ?? 0) <= 32 << 20 else { throw StorageError.invalid("record size") }
}

func dayKey(_ value: String) throws {
    let parts = value.utf8
    guard parts.count == 10 else { throw StorageError.invalid("day") }
    var y = 0, m = 0, d = 0
    for (i, b) in parts.enumerated() {
        if i == 4 || i == 7 {
            guard b == 45 else { throw StorageError.invalid("day") }
            continue
        }
        guard (48...57).contains(b) else { throw StorageError.invalid("day") }
        let digit = Int(b - 48)
        if i < 4 { y = 10 * y + digit }
        else if i < 7 { m = 10 * m + digit }
        else { d = 10 * d + digit }
    }
    let leap = y.isMultiple(of: 400) || (y.isMultiple(of: 4) && !y.isMultiple(of: 100))
    guard y > 0, (1...12).contains(m), (1...[31,leap ? 29 : 28,31,30,31,30,31,31,30,31,30,31][m-1]).contains(d)
    else { throw StorageError.invalid("day") }
}

extension Date {
    var unix: Double { timeIntervalSince1970 }
}
