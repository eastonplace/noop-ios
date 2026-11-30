import Foundation

/// Compact summaries for the existing redacted strap log. A missing measurement stays missing;
/// these reports never create a network request or retain raw call stacks and device metadata.
enum MetricKitLine {
    struct Exit: Equatable, Sendable {
        let reason: String
        let count: Int
    }

    struct Day: Equatable, Sendable {
        var begin: Date
        var end: Date
        var appVersion: String
        var includesMultipleAppVersions = false
        var foreground: TimeInterval?
        var background: TimeInterval?
        var cpu: TimeInterval?
        var peakMemoryBytes: Double?
        var diskWriteBytes: Double?
        var hangs: Int?
        /// nil means iOS did not report exits; an empty array means it reported none.
        var exits: [Exit]?
    }

    static func day(_ day: Day, timeZone: TimeZone = .current) -> String {
        var parts: [String] = []
        if let value = day.foreground { parts.append("foreground \(duration(value))") }
        if let value = day.background { parts.append("background \(duration(value))") }
        if let value = day.cpu { parts.append("CPU \(duration(value))") }
        if let value = day.peakMemoryBytes { parts.append("peak memory \(bytes(value))") }
        if let value = day.diskWriteBytes { parts.append("disk writes \(bytes(value))") }
        if let value = day.hangs { parts.append("hangs \(value)") }
        if let exits = day.exits {
            let reported = exits.filter { $0.count > 0 }
            parts.append("exits: " + (reported.isEmpty ? "none" : reported.map { "\($0.reason) \($0.count)" }
                .joined(separator: ", ")))
        }
        let versions = day.includesMultipleAppVersions ? ", multiple app versions" : ""
        return "MetricKit day \(stamp(day.begin, timeZone)) → \(stamp(day.end, timeZone)) "
            + "(NOOP \(day.appVersion)\(versions)): "
            + (parts.isEmpty ? "no metrics reported" : parts.joined(separator: ", "))
    }

    static func diagnostic(_ kind: String, appVersion: String, at: Date, detail: String,
                           timeZone: TimeZone = .current) -> String {
        let singleLine = detail.replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
        return "MetricKit \(kind) (NOOP \(appVersion), reported \(stamp(at, timeZone))): "
            + String(singleLine.prefix(512))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0, seconds.rounded() < Double(Int.max) else { return "?" }
        if seconds < 10 {
            let tenths = (seconds * 10).rounded() / 10
            return tenths == tenths.rounded() ? "\(Int(tenths))s"
                : String(format: "%.1fs", locale: Locale(identifier: "en_US_POSIX"), tenths)
        }
        let total = Int(seconds.rounded())
        let hours = total / 3600, minutes = (total % 3600) / 60, remainder = total % 60
        if hours > 0 { return "\(hours)h \(minutes)m" }
        if minutes > 0 { return "\(minutes)m \(remainder)s" }
        return "\(remainder)s"
    }

    static func bytes(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "?" }
        let megabytes = value / 1_048_576
        if megabytes >= 1000 {
            return String(format: "%.1f GB", locale: Locale(identifier: "en_US_POSIX"), megabytes / 1024)
        }
        return "\(Int(megabytes.rounded())) MB"
    }

    private static func stamp(_ date: Date, _ timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
