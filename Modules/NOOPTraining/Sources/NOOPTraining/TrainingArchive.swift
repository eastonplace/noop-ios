import Foundation

/// Read-only check of the files Train needs at startup. Only staged restores
/// pay this cost. Normal launches continue to decode their timeline once.
public enum TrainingArchive {
    public static func validateRestore(
        load: @Sendable (String) async throws -> Data?,
        legacy: @Sendable () async throws -> Data?
    ) async throws {
        if let data = try await load(TrainingPersistence.indexKey) {
            _ = try PropertyListDecoder().decode(TrainingIndex.self, from: data).validated()
            // The restore scrubber empties every draft without discarding a
            // timeline. A missing draft is a damaged commit, not an idle one.
            guard let draft = try await load(TrainingPersistence.activeKey),
                  try PropertyListDecoder().decode([String: String].self, from: draft).isEmpty else {
                throw TrainingProblem.missing
            }
        } else if let data = try await legacy() {
            // Legacy lifting state is converted for validation only. No writes,
            // draft recovery or side effects run against the source archive.
            _ = try LiftUpgrade.convert(data, maxHR: 190).0.validated()
        }
        try Task.checkCancellation()
    }
}
