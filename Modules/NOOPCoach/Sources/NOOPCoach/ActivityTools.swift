import Foundation
import NOOPLogic
@_spi(Coach) import NOOPPipeline
import NOOPStorage
import NOOPTraining

extension LocalTools {
    static func nutrition(_ rows: [String: [String: Double]], range: String) -> Reply {
        let fields = [("calories_in", "Food energy", "kcal"), ("protein_g", "Protein", "g"),
                      ("carbs_g", "Carbohydrates", "g"), ("fat_g", "Fat", "g")]
        let lines = fields.compactMap { key, name, unit -> String? in
            let values = rows.keys.sorted().compactMap { rows[$0]?[key] }.filter { (0...100_000).contains($0) }
            guard let mean = values.mean else { return nil }
            return "\(name) · \(mean.formatted(.number.precision(.fractionLength(0...1)))) \(unit) from \(values.count) days"
        }
        guard !lines.isEmpty else { return missing(.nutrition, "No nutrition import for \(range)", .training) }
        return Reply(text: "Daily averages from your import\n" + lines.joined(separator: "\n") +
                        "\nOnly logged values count. Food energy is separate from calories burned.",
                     evidence: [.init(title: "Nutrition CSV · \(range)", detail: "Local import shared across straps")])
    }

    // Match whole words in the saved question, never notes or hidden metadata.
    // Keep qualifiers such as “late” so morning and evening habits stay distinct.
    private static let framing: Set<Substring> = Set("""
        a an the did do does you i my me your have had has any can is are was were and or s
        how what which who when why if about on at from to of with for in between vs versus
        show give tell compare check see analyze journal habits habit answers entries patterns
        recovery next wake score scores effect effects impact affects affect change intake consumption
        correlation correlations correlate correlates associated association relate relates related
        line up best worst most least help hurt improve lower higher better worse
        """.split(whereSeparator: \.isWhitespace))

    private static func habitTerms(_ phrase: String) -> Set<String> {
        let words = phrase.lowercased().replacingOccurrences(of: "next morning", with: "next wake")
            .split { !$0.isLetter && !$0.isNumber }
        var terms = Set<String>()
        for word in words where !framing.contains(word) {
            switch word {
            case "coffee", "espresso": terms.insert("caffeine")
            case "wine", "beer", "cocktail": terms.insert("alcohol")
            case "drink", "drank", "drinking": continue
            default: terms.insert(String(word))
            }
        }
        if terms.isEmpty && words.contains("drinking") { terms.insert("alcohol") }
        return terms
    }

    static func journal(_ entries: [JournalEntry], days: [DaySummary], key: String, text: String) -> Reply {
        var table = [String: (yes: [Double], no: [Double])]()
        var recovery: [String: Double] = [:]
        for row in days {
            if let value = row.recovery, (0...100).contains(value) { recovery[row.day] = value }
        }
        var seen = Set<String>()
        for entry in entries {
            guard seen.insert(entry.day).inserted, let score = recovery[entry.day] else { continue }
            for (name, answer) in entry.answers where !name.hasPrefix("noop.3/journal/") {
                if answer.yes { table[name, default: ([], [])].yes.append(score) }
                else { table[name, default: ([], [])].no.append(score) }
            }
        }
        let terms = habitTerms(text)
        var matches = table.keys.filter { terms.isEmpty || terms.isSubset(of: habitTerms($0)) }
        if matches.count > 1 {
            // A complete question can distinguish, for example, coffee from caffeine.
            let exact = matches.filter { name in
                let label = name.lowercased().replacingOccurrences(of: "’", with: "'")
                return text == label || text == "journal: " + label
            }
            if !exact.isEmpty { matches = exact }
        }
        let citation = Citation(title: "Journal and Recovery", detail: "90 days through \(key) · unanswered entries excluded")
        if !terms.isEmpty, matches.count != 1 {
            let hint = matches.isEmpty
                ? "I couldn’t match that to a saved habit with next-wake Recovery. Try one question from your Journal."
                : "Which habit did you mean? Ask again using one of these lines.\n" +
                    matches.sorted().prefix(3).map { "Journal: " + $0.prefix(90) }.joined(separator: "\n")
            return Reply(text: hint, evidence: [citation], destination: .journal(key))
        }
        let candidates = matches.sorted { a, b in
            func support(_ key: String) -> Int {
                guard let counts = table[key] else { return 0 }
                return min(counts.yes.count, counts.no.count)
            }
            return support(a) == support(b) ? a < b : support(a) > support(b)
        }
        let lines = candidates.lazy.compactMap { name -> String? in
            guard let pair = table[name], min(pair.yes.count, pair.no.count) >= 5,
                  let y = pair.yes.mean, let n = pair.no.mean else { return nil }
            return "\(name.prefix(90))\nYes · \(Measure.recovery.display(y)) (\(pair.yes.count) days)    No · \(Measure.recovery.display(n)) (\(pair.no.count) days)"
        }.prefix(3)
        let content = lines.isEmpty ? "For a comparison I need at least five explicit yes days and five no days for the same question, each with a Recovery score at the next wake." :
            "Next-wake Recovery averages\n\n" + lines.joined(separator: "\n\n") +
            "\n\nThese are associations. They can’t show what caused the difference."
        return Reply(text: content, evidence: [citation], destination: .journal(key))
    }

    func workout(_ rows: [StoredWorkout], zones: Bool, range: String, truncated: Bool = false) -> Reply {
        guard let latest = rows.first else {
            return Reply(text: "No saved workouts · \(range)",
                         evidence: [.init(title: "Workout history", detail: range)], destination: .training)
        }
        let stamp = clock.key(latest.start)
        let evidence = [Citation(title: "\(latest.sport) · \(stamp)", detail: "\(latest.origin) · \(range)")]
        if zones {
            let parts: [String]
            switch latest.trainingZones {
            case .whoopPercentages(let shares):
                parts = ["WHOOP export · share of workout"] + shares.enumerated().map { index, share in
                    let value = share.map { $0.formatted() + "%" } ?? "Not reported"
                    return "Zone \(index + 1) · \(value)"
                }
            case .seconds(let times) where times.reduce(0, +) > 0:
                let total = times.reduce(0, +)
                parts = times.enumerated().map { index, duration in
                    let label = index == 0 ? "Below Z1" : "Zone \(index)"
                    return "\(label) · \((duration / total).formatted(.percent.precision(.fractionLength(0))))"
                }
            default:
                return Self.missing(.zones, "No recorded zone split for \(latest.sport) on \(stamp)", .workout(latest.id))
            }
            return Reply(text: "\(latest.sport) · \(stamp)\n" + parts.joined(separator: "\n"),
                         evidence: evidence, destination: .workout(latest.id), prompt: "Review my workout on \(stamp)")
        }
        var lines = ["\(latest.sport) · \(stamp)"]
        if let duration = latest.duration { lines.append("Active time · \(Language.duration(minutes: duration / 60))") }
        if let pulse = latest.averageHR { lines.append("Average pulse · \(pulse) bpm") }
        if let strain = latest.strain { lines.append("Strain · \(Measure.strain.display(strain * 0.21))") }
        if let energy = latest.energyKcal { lines.append("Energy · \(Measure.energy.display(energy))") }
        if rows.count > 1 {
            let durations = rows.compactMap(\.duration)
            let count = truncated ? "Latest \(rows.count) workouts" : "\(rows.count) workouts"
            lines.append("\n" + count)
            if !durations.isEmpty {
                let total = Language.duration(minutes: durations.reduce(0, +) / 60)
                lines.append("Active time · \(total) across \(durations.count) of \(rows.count) sessions")
            }
        }
        return Reply(text: lines.joined(separator: "\n"), evidence: evidence,
                     destination: .workout(latest.id), prompt: "Show my workout zones on \(stamp)")
    }

    @MainActor func lift(_ q: Question, tool: CoachTool) async throws -> Reply {
        guard let training, training.isReady else {
            return Self.missing(tool, "Open Train to finish loading Lift", .training)
        }
        try await session.check()
        if tool == .routines {
            let routines = training.savedRoutines.prefix(20)
            guard !routines.isEmpty else { return Self.missing(tool, "No saved routines yet", .training) }
            let lines = routines.map { item in
                "\(item.name) · " + item.items.prefix(4).map(\.name).joined(separator: ", ")
            }
            return Reply(text: lines.joined(separator: "\n\n"),
                         evidence: [.init(title: tool.label, detail: "Lift · \(routines.count) routines shown")],
                         destination: .training, prompt: "Build a dumbbell routine")
        }
        if q.requestsDraft { return try await LiftPlanner.draft(q.text) }
        let equipment = ["dumbbell", "barbell", "kettlebell", "cable", "body weight", "band"]
            .first { q.text.contains($0) } ?? (q.text.contains("bodyweight") ? "body weight" : "")
        let focus = ["chest", "quads", "biceps", "triceps", "glutes", "hamstrings", "calves", "shoulders",
                     "back", "deadlift", "squat", "bench", "pull up", "push up", "lunge", "curl", "press"]
            .first { q.text.contains($0) } ?? ""
        let terms = [equipment, focus].filter { !$0.isEmpty }.joined(separator: " ")
        let moves = await training.exercises(matching: terms)
        guard !moves.isEmpty else { return Self.missing(tool, "No matching exercises in Lift", .training) }
        let evidence = [Citation(title: tool.label, detail: "Lift · \(moves.count) matching entries")]
        let lines = moves.prefix(8).map { "\($0.name) · \($0.equipment)" }
        return Reply(text: lines.joined(separator: "\n"), evidence: evidence, destination: .training)
    }
}
