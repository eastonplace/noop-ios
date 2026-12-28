import Foundation
import NOOPLogic
import NOOPPipeline
import NOOPStorage

struct BehaviorImpact: Identifiable, Sendable, Equatable {
    let question: Question
    let yes, no: Int
    let meanYes, meanNo, difference: Double
    let standardizedDifference: Double?
    let approximateP: Double?
    var id: String { question.id }
    var strong: Bool { (approximateP ?? 1) < 0.05 }

    init?(question: Question, with: [Double], without: [Double]) {
        guard min(with.count, without.count) >= 5 else { return nil }
        self.question = question
        yes = with.count
        no = without.count
        let m = Double(yes)
        let n = Double(no)
        let y = with.reduce(0, +) / m
        let z = without.reduce(0, +) / n
        meanYes = y
        meanNo = z
        difference = y - z
        let sy = with.reduce(0) { $0 + ($1 - y) * ($1 - y) }
        let sn = without.reduce(0) { $0 + ($1 - z) * ($1 - z) }
        let pooled = sqrt((sy + sn) / (m + n - 2))
        standardizedDifference = pooled > 0 ? difference / pooled : nil
        let se = sqrt(sy / ((m - 1) * m) + sn / ((n - 1) * n))
        approximateP = se > 0 ? erfc(abs(difference) / (sqrt(2) * se)) : nil
    }
}

struct JournalInsights: Sendable {
    var comparisons: [Measure: [BehaviorImpact]]
    var matchingDays: Int

    static func compare(_ rows: [(DaySummary, JournalEntry)], questions: [Question]) -> Self {
        var result = Self(comparisons: [:], matchingDays: 0)
        let valid = rows.filter { $0.0.day == $0.1.day && !$0.1.answers.isEmpty }
        for (measure, get) in [(Measure.recovery, \DaySummary.recovery), (.hrv, \.hrv), (.sleep, \.sleepScore)] {
            var samples: [String: (yes: [Double], no: [Double])] = [:]
            for (summary, entry) in valid {
                guard let score = summary[keyPath: get], score.isFinite else { continue }
                for (key, answer) in entry.answers where !key.hasPrefix(JournalKeys.prefix) {
                    if answer.yes {
                        samples[key, default: ([], [])].yes.append(score)
                    } else {
                        samples[key, default: ([], [])].no.append(score)
                    }
                }
            }
            result.comparisons[measure] = questions.compactMap { question -> BehaviorImpact? in
                guard let pair = samples[question.id] else { return nil }
                return BehaviorImpact(question: question, with: pair.yes, without: pair.no)
            }.sorted {
                if $0.strong != $1.strong { return $0.strong }
                let l = abs($0.standardizedDifference ?? 0)
                let r = abs($1.standardizedDifference ?? 0)
                return l == r ? $0.id < $1.id : l > r
            }
        }
        result.matchingDays = valid.count
        return result
    }

    static func load(session: SourceSession, clock: DayClock, end: Date, questions: [Question]) async throws -> Self {
        let first = clock.key(clock.shifted(end, by: -89))
        let last = clock.key(end)
        let days = try await session.store.days(from: first, through: last, source: session.id)
        let entries = try await session.store.journals(from: first, through: last, source: session.id)
        let answers = Dictionary(entries.map { ($0.day, $0) }, uniquingKeysWith: { _, newest in newest })
        let pairs = days.compactMap { day in answers[day.day].map { (day, $0) } }
        try await session.check()
        return compare(pairs, questions: questions)
    }
}

enum QuickReview {
    static func unanswered(_ questions: [Question], entry: JournalEntry, previous: JournalEntry?) -> [String:
        JournalAnswer]
    {
        var results: [String: JournalAnswer] = [:]
        for q in questions where entry.answers[q.id] == nil {
            if let previous {
                guard let old = previous.answers[q.id], !q.numeric || old.value != nil else { continue }
                results[q.id] = JournalAnswer(yes: old.yes, value: old.value)
            } else {
                results[q.id] = JournalAnswer(yes: false, value: q.numeric ? 0 : nil)
            }
        }
        return results
    }

    private static let phrases = [
        ["alcohol", "wine", "beer", "cocktail", "alcoholic drink"],
        ["late coffee", "late caffeine", "coffee late", "caffeine late"],
        ["screen in bed", "phone in bed"],
        ["late meal", "late dinner", "ate late", "ate close to bedtime"],
        ["stressed", "stress"],
        ["sauna"],
        ["shared my bed", "shared bed"],
        ["sick", "ill", "felt unwell"],
        ["magnesium"],
        ["read before bed", "reading before bed"],
    ]

    /// Local, deliberately conservative suggestions. Ambiguous clauses and conflicting statements are skipped.
    static func parse(_ text: String, questions: [Question]) -> [String: JournalAnswer] {
        var answers: [String: JournalAnswer] = [:]
        var conflicts = Set<String>()
        let clean = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: " and ", with: "\n").replacingOccurrences(of: " but ", with: "\n")
            .replacingOccurrences(of: #"(?<![0-9])\.|\.(?![0-9])"#, with: "\n", options: .regularExpression)
        for part in clean.components(separatedBy: CharacterSet(charactersIn: "\n,;!?")).prefix(64)
        where !part.trimmed.isEmpty {
            let clause = " " + part.trimmed + " "
            let negative = [" no ", " not ", " didn't ", " wasn't ", " without ", " skipped ", " never "].contains {
                clause.contains($0)
            }
            for q in questions {
                var names = [q.title.lowercased().trimmingCharacters(in: .punctuationCharacters)]
                if let index = JournalBook.starters.firstIndex(where: { $0.id == q.id }) { names += phrases[index] }
                guard
                    names.contains(where: {
                        !$0.isEmpty && clause.replacingOccurrences(of: ":", with: " ").contains(" " + $0 + " ")
                    })
                else { continue }
                var answer = JournalAnswer(yes: !negative)
                if q.numeric {
                    let numbers = clause.split(separator: " ").compactMap { Double($0) }
                    guard numbers.count == 1, let number = numbers.first, number.isFinite, number >= 0, !negative,
                        q.unit.isEmpty || clause.contains(" " + q.unit.lowercased() + " ")
                    else { continue }
                    answer = JournalAnswer(yes: number > 0, value: number)
                }
                if let existing = answers[q.id], answer != existing { conflicts.insert(q.id) }
                answers[q.id] = answer
            }
        }
        return answers.filter { !conflicts.contains($0.key) }
    }
}
