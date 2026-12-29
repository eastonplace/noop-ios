import Foundation
import NOOPLogic

/// Keep the installed widget identifiers across upgrades.
enum GlanceKind: String, CaseIterable, Sendable {
    case today = "NOOPWidget", strain = "NOOPStrainAccessoryWidget"
    case stress = "NOOPStressWidget", coach = "NOOPCoachBriefWidget", pulse = "HeartRateWidget"
}

/// An app-group snapshot is readable only while the matching source, generation
/// and sharing permissions are active. Remove its authorization first on cutover.
struct WidgetCache {
    struct Scope: Codable, Equatable, Sendable {
        let owner: String
        let generation: Int64
        let vitals: Bool
        let coach: Bool
    }

    enum Failure: Error { case expiredScope, excessiveData }

    private struct Record: Codable {
        let scope: Scope
        let value: Glance
    }

    let url: URL
    var permission: URL { url.appendingPathExtension("scope") }
    private let protection: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]

    @discardableResult func prepare(_ scope: Scope?, reset: Bool = false) throws -> Bool {
        if !reset, let scope, scope == current { return false }
        let revoked = try removeIfPresent(permission)
        let cleared = try removeIfPresent(url)
        if let scope { try PropertyListEncoder().encode(scope).write(to: permission, options: protection) }
        return revoked || cleared
    }

    /// fileExists can also return false for protected or inaccessible files.
    /// Only a confirmed missing file counts as a successful no-op.
    private func removeIfPresent(_ file: URL) throws -> Bool {
        do {
            try FileManager.default.removeItem(at: file)
            return true
        } catch let error as CocoaError where [.fileNoSuchFile, .fileReadNoSuchFile].contains(error.code) {
            return false
        }
    }

    private var current: Scope? {
        guard let data = try? Data(contentsOf: permission) else { return nil }
        return try? PropertyListDecoder().decode(Scope.self, from: data)
    }

    func save(_ value: Glance, for scope: Scope) throws {
        guard scope == current else { throw Failure.expiredScope }
        guard scope.vitals || !value.includesVitals,
              scope.coach || value.coach == nil else { throw Failure.excessiveData }
        let payload = try PropertyListEncoder().encode(Record(scope: scope, value: value))
        try payload.write(to: url, options: protection)
    }

    func read(at now: Date) -> Glance? {
        guard let data = try? Data(contentsOf: url),
              let record = try? PropertyListDecoder().decode(Record.self, from: data),
              record.scope == current, record.scope.vitals || !record.value.includesVitals,
              record.scope.coach || record.value.coach == nil, record.value.day == DayClock().key(now),
              (-5...86_400).contains(now.timeIntervalSince(record.value.updated)) else { return nil }
        return record.value
    }
}

private extension Glance {
    var includesVitals: Bool {
        sessions != nil || sleepMinutes != nil || trace != nil || history != nil || bpm != nil || measured != nil || hrv != nil || resting != nil
    }
}
