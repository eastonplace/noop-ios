import Foundation
import NOOPStorage
import SQLite3

/// 2.0.4 varies the workout schedule with the calendar. Read the original
/// synthetic rows directly, before the upgrade ever opens the private copy.
struct WorkoutIdentity: Hashable {
    let start, end: Double
    let sport, origin: String

    static func originalRows(in copy: URL) throws -> Set<Self> {
        var sqlite: OpaquePointer?
        let status = sqlite3_open_v2(copy.absoluteString + "?immutable=1", &sqlite,
                                     SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil)
        defer { sqlite3_close(sqlite) }
        guard status == SQLITE_OK else { throw Verify.Failure.source }
        var query: OpaquePointer?
        let sql = "SELECT startTs, endTs, sport, source FROM workout WHERE deviceId = 'my-whoop'"
        guard sqlite3_prepare_v2(sqlite, sql, -1, &query, nil) == SQLITE_OK else { throw Verify.Failure.source }
        defer { sqlite3_finalize(query) }
        var result = Set<Self>()
        while true {
            let step = sqlite3_step(query)
            if step == SQLITE_DONE { return result }
            guard step == SQLITE_ROW, let sport = sqlite3_column_text(query, 2),
                  let origin = sqlite3_column_text(query, 3) else { throw Verify.Failure.source }
            let row = Self(start: sqlite3_column_double(query, 0), end: sqlite3_column_double(query, 1),
                           sport: String(cString: sport), origin: String(cString: origin))
            try Verify.require(result.insert(row).inserted, "unique reference workouts")
        }
    }
}

extension WorkoutIdentity {
    init(_ saved: StoredWorkout) {
        self.init(start: saved.start.timeIntervalSince1970, end: saved.end.timeIntervalSince1970,
                  sport: saved.sport, origin: saved.origin)
    }
}
