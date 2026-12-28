import Foundation

public enum DictationTarget: Sendable {
    case journal, coach

    /// Attach only the reviewed words to the latest draft. No saved snapshots
    /// of the original text, and no clipping to fit Coach's input limits.
    func appending(_ words: String, to draft: String) -> String? {
        let clean = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return nil }
        let separator = self == .journal ? "\n" : " "
        let merged = draft + (draft.isEmpty || draft.last?.isWhitespace == true ? "" : separator) + clean
        if self == .coach, merged.count > 1200 || merged.utf8.count > 5000 { return nil }
        return merged
    }
}

/// Permission and recognition callbacks may outlive a sheet or a previous take.
struct Transcript {
    enum Phase { case idle, requesting, ready, listening, finishing, review }
    private(set) var phase = Phase.idle
    private(set) var token: UUID?
    var text = ""
    var notice: String?
    var hasWords: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    mutating func begin() -> UUID? {
        guard token == nil, !hasWords else { return nil }
        let id = UUID()
        token = id
        notice = nil
        phase = .requesting
        return id
    }

    mutating func authorize(_ id: UUID) {
        if id == token, phase == .requesting { phase = .ready }
    }

    mutating func listen() {
        if phase == .ready { phase = .listening }
    }

    mutating func finish(limit: Bool) {
        guard phase == .listening else { return }
        phase = .finishing
        if limit { notice = "One-minute recording limit reached. Check the last words." }
    }

    mutating func receive(_ words: String?, id: UUID) {
        guard id == token, phase == .listening || phase == .finishing,
              let words, !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        text = words
    }

    mutating func stop(_ reason: String? = nil) {
        guard token != nil else { return }
        token = nil
        phase = .review
        notice = reason ?? notice ?? (hasWords ? nil : "No speech recognized. Try again or type instead.")
    }
}
