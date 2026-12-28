import CryptoKit
import Foundation

extension TrainingSet {
    /// History imports reuse a catalog ID only when the full exercise name is unambiguous.
    public static func imported(
        exercise: String, kg: Double, reps: Int, rpe: Double?, warmup: Bool, at: Date, note: String
    ) -> TrainingSet? {
        let name = exercise.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty, name.count <= 256, note.count <= 4096, at.timeIntervalSinceReferenceDate.isFinite else {
            return nil
        }
        let key = name.lowercased().precomposedStringWithCanonicalMapping
        let move: Movement
        if let choices = exactNames[key], choices.count == 1, let only = choices.first {
            move = only
        } else {
            // Stable, app-specific UUIDv8. Preserve qualifiers, equipment, punctuation and digits.
            var b = Array(SHA256.hash(data: Data("NOOP.exercise.v1/\(key)".utf8)).prefix(16))
            b[6] = (b[6] & 0x0f) | 0x80
            b[8] = (b[8] & 0x3f) | 0x80
            let id = UUID(
                uuid: (
                    b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15]
                ))
            move = Movement(id: id, name: name, muscle: "Other", equipment: "Other")
        }
        let set = TrainingSet(movement: move, kg: kg, reps: reps, rpe: rpe, warmup: warmup, at: at, note: note)
        return set.valid ? set : nil
    }

    private static let exactNames = Dictionary(grouping: Movement.catalog) {
        $0.name.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
            .precomposedStringWithCanonicalMapping
    }
}
