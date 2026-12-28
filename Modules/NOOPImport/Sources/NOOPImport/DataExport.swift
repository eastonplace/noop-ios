import Foundation
import NOOPPipeline
import NOOPStorage
import NOOPLogic

public enum DataExport {
    /// WHOOP-style, user-requested CSV bundle. Scope is based on local days in the supplied zone.
    public static func csv(_ session: SourceSession, from start: Date, through last: Date, to folder: URL,
                           zone: TimeZone = .current, archivedSource: Source? = nil) async throws {
        let clock = DayClock(zone)
        let first = clock.start(of: start)
        let upper = clock.shifted(clock.start(of: last), by: 1)
        guard first < upper, upper <= clock.shifted(first, by: 366) else { throw ImportIssue.bounds }
        guard folder.isFileURL, !FileManager.default.fileExists(atPath: folder.path) else { throw ImportIssue.noDestination }
        try await session.check()
        let store = session.store
        if let archivedSource {
            guard archivedSource.archived, archivedSource.brand.uppercased() == "WHOOP",
                  ["liveBLE","historyBLE"].contains(archivedSource.kind),
                  try await store.sources().contains(archivedSource) else { throw StorageError.staleSource }
        }
        let source = archivedSource?.id ?? session.id
        let revision = try await store.editRevision(source: source)
        let days = try await store.days(from: clock.key(first), through: clock.key(last), source: source)
        let nights = try await store.sleep(from: first.addingTimeInterval(-1), to: upper, source: source, limit: 4000)
        let workouts = try await store.workouts(from: first, to: upper, source: source, includePayload: false, limit: 10_000)
        guard nights.count < 4000, workouts.count < 10_000 else { throw ImportIssue.tooMany }

        let temp = folder.deletingLastPathComponent().appending(path: ".noop-csv-\(UUID().uuidString)")
        let manager = FileManager.default
        try manager.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temp) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = clock.calendar
        formatter.timeZone = zone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        func stamp(_ date: Date, relativeTo anchor: Date? = nil) -> String {
            // One offset applies to a WHOOP row. Keep instants exact across spring and fall transitions.
            let seconds = zone.secondsFromGMT(for: anchor ?? date)
            if formatter.timeZone.secondsFromGMT(for: date) != seconds {
                formatter.timeZone = TimeZone(secondsFromGMT: seconds)
            }
            return formatter.string(from: date)
        }
        func offset(_ date: Date) -> String {
            let seconds = zone.secondsFromGMT(for: date)
            return String(format: "UTC%@%02d:%02d", seconds < 0 ? "-" : "+", abs(seconds)/3600, abs(seconds)/60 % 60)
        }
        func instant(_ seconds: Double?, relativeTo anchor: Date) -> String? {
            guard let seconds, (0...4_133_980_800).contains(seconds) else { return nil }
            return stamp(Date(timeIntervalSince1970: seconds), relativeTo: anchor)
        }
        func value<T>(_ raw: T?) -> String? { raw.map { String(describing: $0) } }
        func percent(_ number: Double?) -> String? { value(number.map { $0 <= 1 ? $0 * 100 : $0 }) }
        func save(_ data: String, _ name: String) throws {
            try Data(data.utf8).write(to: temp.appending(path: name + ".csv"), options: .withoutOverwriting)
        }
        var contents = "Cycle start time,Cycle timezone,Recovery score %,Day Strain,Heart rate variability (ms),Resting heart rate (bpm),Sleep performance %,Sleep efficiency %,Asleep duration (min),Deep (SWS) duration (min),Light sleep duration (min),REM duration (min),Sleep onset,Wake onset,Sleep need (min),Sleep debt (min),Energy burned (cal),Blood oxygen %,Respiratory rate (rpm),Skin temp (celsius),Source,Model\r\n"
        for day in days {
            guard let anchor = clock.start(day.day) else { throw ImportIssue.malformed }
            let cells = [stamp(anchor), offset(anchor), value(day.recovery), value(day.strain.map { $0 * 0.21 }),
                         value(day.hrv), value(day.restingHR), value(day.sleepScore), percent(day.efficiency),
                         value(day.totalSleepMin),value(day.deepMin),value(day.lightMin),value(day.remMin),
                         instant(day.metrics["bedtime"], relativeTo: anchor),instant(day.metrics["wake"], relativeTo: anchor),
                         value(day.read(.sleepNeed) ?? day.metrics["sleep_need_min"]), value(day.read(.sleepDebt)),
                         value(day.calories),value(day.spo2),value(day.respiration),value(day.metrics["temperatureC"]),
                         day.sourceID,day.model]
            try append(cells, to: &contents)
        }
        try save(contents, "physiological_cycles")
        contents = "Cycle start time,Cycle timezone,Sleep onset,Wake onset,Nap,Sleep efficiency %,Source\r\n"
        for night in nights where night.end >= first && night.end < upper {
            try append([stamp(clock.start(of: night.end)), offset(night.end), stamp(night.adjustedStart ?? night.start, relativeTo: night.end),
                        stamp(night.end), night.origin == "nap" ? "true" : "false", percent(night.efficiency),night.origin],
                       to: &contents)
        }
        try save(contents, "sleeps")
        contents = "Cycle start time,Cycle timezone,Workout start time,Workout end time,Activity name,Activity Strain,Energy burned (cal),Average HR (bpm),Max HR (bpm),Distance (meters),Notes,Source\r\n"
        for item in workouts {
            try append([stamp(clock.start(of: item.start)),offset(item.start),stamp(item.start),stamp(item.end, relativeTo: item.start),item.sport,
                        value(item.strain.map { $0 * 0.21 }),value(item.energyKcal),value(item.averageHR),value(item.maxHR),
                        value(item.distanceM),item.notes,item.origin], to: &contents)
        }
        try save(contents, "workouts")
        contents = "Cycle start time,Cycle timezone,Question text,Answered yes/no,Quantity,Notes,Day note\r\n"
        let entries = try await store.journals(from: clock.key(first), through: clock.key(last), source: source)
        for entry in entries {
            guard let cursor = clock.start(entry.day) else { throw ImportIssue.malformed }
            var note = entry.note
            for key in entry.answers.keys.sorted() {
                guard let answer = entry.answers[key] else { continue }
                try append([stamp(cursor),offset(cursor),key,answer.yes ? "yes" : "no",value(answer.value),answer.note,note],
                           to: &contents)
                note = nil
            }
            if let note { try append([stamp(cursor),offset(cursor),nil,nil,nil,nil,note], to: &contents) }
        }
        try save(contents, "journal_entries")
        let origins = try await store.provenance(source: source, from: clock.key(first), through: clock.key(last),
                                                 instants: DateInterval(start: first, end: upper))
        if !origins.isEmpty {
            contents = "Source,Record type,Record key,Import origin,Import time UTC,File digest and selection\r\n"
            for item in origins {
                try append([source,item.category,item.key,item.batch.receipt.origin,
                            item.batch.receipt.date.ISO8601Format(),item.batch.id], to: &contents)
            }
            try save(contents, "import_provenance")
        }
        guard try await store.editRevision(source: source) == revision else { throw StorageError.concurrentChange }
        try await session.check()
        try manager.moveItem(at: temp, to: folder)
    }

    private static func append(_ cells: [String?], to buffer: inout String) throws {
        try Task.checkCancellation()
        for (i, cell) in cells.enumerated() {
            if i > 0 { buffer.append(",") }
            guard var raw = cell else { continue }
            guard raw.utf8.count <= 65536 else { throw ImportIssue.bounds }
            if let first = raw.first(where: { !$0.isWhitespace }), "=+-@".contains(first), Double(raw) == nil {
                raw = "'" + raw
            }
            buffer += "\"" + raw.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        buffer += "\r\n"
        guard buffer.utf8.count < 24 << 20 else { throw ImportIssue.bounds }
    }
}
