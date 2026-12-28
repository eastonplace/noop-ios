import Foundation
@_spi(Coach) import NOOPTraining

/// Local Lift proposals. Each slot names alternatives in the installed catalog.
/// The allowlist keeps static holds, timed movements and specialty equipment out.
enum LiftPlanner {
    // Each slot is a movement family. Variations rotate across visits to the
    // same split, never within a session. Names are exact bundled catalog keys.
    static let choices: [String: [String]] = [
        "squat": ["Dumbbell goblet squat", "Barbell full squat", "Kettlebell goblet squat", "Band squat", "Dumbbell squat"],
        "hinge": ["Dumbbell romanian deadlift", "Barbell romanian deadlift", "Band stiff leg deadlift",
                  "Cable deadlift", "Dumbbell deadlift", "Barbell deadlift", "Low glute bridge on floor", "Glute bridge march"],
        "lunge": ["Dumbbell lunge", "Barbell lunge", "Dumbbell rear lunge", "Split squats", "Walking lunge"],
        "calves": ["Dumbbell standing calf raise", "Barbell standing calf raise", "Cable standing calf raise", "One leg floor calf raise"],
        "chest": ["Dumbbell bench press", "Barbell bench press", "Band bench press",
                  "Dumbbell incline bench press", "Barbell incline bench press", "Push-up", "Wide hand push up"],
        "overhead": ["Dumbbell standing overhead press", "Barbell standing close grip military press",
                     "Band shoulder press", "Cable shoulder press", "Kettlebell two arm military press",
                     "Dumbbell standing palms in press"],
        "fly": ["Cable standing fly", "Dumbbell fly"],
        "raise": ["Dumbbell lateral raise", "Cable lateral raise", "Barbell front raise"],
        "triceps": ["Dumbbell kickback", "Cable pushdown", "Band side triceps extension",
                    "Barbell standing overhead triceps extension", "Dumbbell standing bent over two arm triceps extension",
                    "Bodyweight kneeling triceps extension"],
        "row": ["Dumbbell bent over row", "Barbell bent over row", "Kettlebell two arm row", "Cable seated row",
                "Band one arm standing low row", "Dumbbell palm rotational bent over row", "Standing archer"],
        "vertical": ["Cable pulldown"],
        "rear": ["Dumbbell rear fly", "Band reverse fly", "Cable standing cross-over high reverse fly"],
        "biceps": ["Dumbbell biceps curl", "Barbell curl", "Cable curl", "Band alternating biceps curl",
                   "Dumbbell hammer curl", "Barbell reverse curl", "Bodyweight side lying biceps curl"],
        "core": ["Cable kneeling crunch", "Band standing crunch", "Reverse crunch"],
        "obliques": ["Dumbbell side bend", "Cross body crunch"]
    ]
    private static let catalog = ReviewedRoutine.catalog(named: Set(choices.values.joined()))

    private static func slots(_ focus: String) -> [String] {
        switch focus {
        case "Push": ["chest", "overhead", "raise", "triceps", "fly"]
        case "Pull": ["row", "vertical", "rear", "biceps"]
        case "Upper": ["chest", "row", "overhead", "vertical", "rear", "biceps", "triceps"]
        case "Legs": ["squat", "hinge", "lunge", "calves"]
        case "Arms": ["biceps", "triceps"]
        case "Biceps": ["row", "biceps"]
        case "Triceps": ["overhead", "triceps"]
        case "Row": ["row", "rear"]
        case "Full body": ["squat", "chest", "row", "hinge", "overhead", "core", "lunge", "rear"]
        case "Core": ["core", "obliques"]
        case "Chest": ["chest", "fly"]
        case "Shoulders": ["overhead", "raise", "rear"]
        case "Hinge": ["hinge", "lunge"]
        case "Squat": ["squat", "lunge"]
        case "Lunge": ["lunge", "hinge"]
        default: [focus.lowercased()]
        }
    }

    private static func focus(_ words: Set<String>) -> [String] {
        if words.contains("ppl") { return ["Push", "Pull", "Legs"] }
        if words.isSuperset(of: ["push", "pull"]) {
            return words.isDisjoint(with: ["legs", "leg", "lower"]) ? ["Push", "Pull"] : ["Push", "Pull", "Legs"]
        }
        if words.contains("upper") { return words.contains("lower") ? ["Upper", "Legs"] : ["Upper"] }
        if !words.isDisjoint(with: ["legs", "leg", "lower"]) { return ["Legs"] }
        if words.contains("back") { return ["Pull"] }
        if !words.isDisjoint(with: ["glutes", "hamstrings", "deadlift"]) { return ["Hinge"] }
        if words.contains("quads") { return ["Squat"] }
        if words.contains("abs") { return ["Core"] }
        if words.contains("bench") && words.contains("press") { return ["Chest"] }
        let labels = ["push", "pull", "arms", "biceps", "calves", "chest", "core", "hinge", "lunge",
                      "row", "shoulders", "squat", "triceps"]
        let requested = labels.filter(words.contains).map(\.capitalized)
        return requested.isEmpty ? ["Full body"] : requested
    }

    // Split numeric/unit boundaries too, so 35min and 3-day work offline.
    private static func count(_ tokens: [String], units: Set<String>) -> Int? {
        let written = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine",
                       "ten", "eleven", "twelve", "thirteen", "fourteen", "fifteen"]
        let values = Set(tokens.indices.compactMap { i -> Int? in
            guard i > 0, units.contains(tokens[i]) else { return nil }
            let previous = tokens[i - 1]
            if previous.allSatisfy(\.isNumber) { return Int(previous) ?? -1 }
            return written.firstIndex(of: previous)
        })
        return values.count > 1 ? -1 : values.first
    }

    static func draft(_ text: String) async throws -> Reply {
        try Task.checkCancellation()
        let text = text.lowercased()
        let tokens = text.replacingOccurrences(of: #"([0-9])([a-z])"#, with: "$1 $2", options: .regularExpression)
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let words = Set(tokens)
        let groups = focus(words)
        let days = count(tokens, units: ["day", "days", "session", "sessions", "workouts", "times", "x"]) ?? groups.count
        let minutes = count(tokens, units: ["min", "mins", "minute", "minutes"]) ?? 35
        guard (1...14).contains(days), (10...180).contains(minutes),
              words.isDisjoint(with: ["hours", "hour", "hr", "hrs", "weeks"]),
              text.range(of: #"(?:^|\s)-\d|\d\s*(?:[-–./]|or|to)\s*\d"#, options: .regularExpression) == nil else {
            return Reply(text: "Choose 1–14 sessions and 10–180 minutes per session. I can draft one block at a time.",
                         prompt: CoachTool.exercises.example)
        }
        let constraints = text.replacingOccurrences(of: "no equipment", with: "bodyweight")
        guard words.isDisjoint(with: ["marathon", "run", "running", "swimming", "cycling", "cardio", "yoga",
                                     "rehab", "injury", "injured", "pain", "hiit", "treadmill", "stretching"]),
              !constraints.split(whereSeparator: { !$0.isLetter }).contains(where: { ["except", "without", "avoid", "no", "exclude"].contains($0) }) else {
            return Reply(text: "I can draft repetition-based Lift routines. I can’t adapt a plan for injuries, excluded moves or timed workouts.")
        }
        let floor = text.contains("no equipment") || (words.contains("only") &&
            (text.contains("bodyweight") || text.contains("body weight")))
        let gymAvailable = text.contains("full gym") || text.contains("commercial gym")
        let equipment = ["dumbbell", "barbell", "kettlebell", "band", "cable"].filter { text.contains($0) }
        let only = words.contains("only") && !equipment.isEmpty
        let gym = gymAvailable && !only
        if (floor && (gym || !equipment.isEmpty)) || (!gym && text.contains("machine"))
            || !words.isDisjoint(with: ["trx", "rings", "smith", "sled", "medicine", "bosu"]) {
            return Reply(text: "Which equipment should I use? Choose body weight, dumbbells, barbells, kettlebells, bands, cables or a full gym.")
        }
        let gear = gym ? "Full gym" : equipment.isEmpty ? "Body weight" :
            equipment.joined(separator: " + ").capitalized + (only ? " only" : " + body weight")
        let mode = words.contains("strength") ? "Strength" : words.contains("endurance") ? "Endurance" : "Hypertrophy"
        let (reps, rest) = mode == "Strength" ? (6, 120) : mode == "Endurance" ? (15, 45) : (10, 75)
        // Five minutes up front, 45s transitions, 3s per rep and rest between sets.
        let budget = (minutes - 5) * 60
        func cost(_ n: Int) -> Int { 45 + n * reps * 3 + (n - 1) * rest }
        let sets = (1...3).last { cost($0) * 2 <= budget } ?? 1
        let limit = min(8, budget / cost(sets))
        let bench = gymAvailable || words.contains("bench")
        var pool = [String: [ExerciseSummary]]()
        for slot in Set(groups.flatMap(slots)) {
            let available = choices[slot, default: []].compactMap { name -> ExerciseSummary? in
                guard let item = catalog[name], bench || (!name.contains("bench") && name != "Dumbbell fly") else { return nil }
                if gym || equipment.contains(item.equipment.lowercased()) { return item }
                return !only && item.equipment == "Body weight" ? item : nil
            }
            let loaded = available.filter { $0.equipment != "Body weight" }
            pool[slot] = loaded.isEmpty ? available : loaded
        }
        let hasLoadedChestPress = pool["chest", default: []].contains { $0.equipment != "Body weight" }
        var proposals = [ReviewedRoutine]()
        var use = [UUID: Int]()
        for i in 0..<days {
            try Task.checkCancellation()
            let group = groups[i % groups.count]
            var order = slots(group)
            // A bench-free dumbbell setup has a standing press, but no
            // dumbbell floor press in this catalog. Lead with the loaded press.
            if let chest = order.firstIndex(of: "chest"), let overhead = order.firstIndex(of: "overhead"),
               !pool["overhead", default: []].isEmpty, !hasLoadedChestPress {
                order.swapAt(chest, overhead)
            }
            order.removeAll { pool[$0, default: []].isEmpty }
            if group == "Full body", pool["squat"]?.isEmpty == true,
               let lunge = order.firstIndex(of: "lunge") {
                order.insert(order.remove(at: lunge), at: 0)
            }
            // Rotate the primary pair on shorter full-body days so every
            // visit does not spend the whole budget on squats and presses.
            if group == "Full body", i % 2 == 1 {
                let pair = ["hinge", "row"].filter(order.contains)
                order = pair + order.filter { !pair.contains($0) }
            }
            var chosen = [ReviewedRoutine.Exercise]()
            for slot in order.prefix(limit) {
                guard let item = pool[slot]?.min(by: { use[$0.id, default: 0] < use[$1.id, default: 0] }) else { continue }
                chosen.append(.init(item))
                use[item.id, default: 0] += 1
            }
            guard chosen.count >= 2 else {
                return Reply(text: "I couldn’t find two \(group.lowercased()) exercises for this setup. Try another focus or add equipment.")
            }
            let title = days == 1 ? "\(group) · \(mode)" : "\(group) · \(i + 1)"
            proposals.append(.init(title: title, movements: chosen))
        }
        let first = proposals[0]
        let draft = RoutineDraft(id: first.id, title: first.title, movements: first.movements,
                                 sets: sets, reps: String(reps), rest: rest, additional: Array(proposals.dropFirst()),
                                 minutes: minutes, mode: mode, split: groups.count > 1)
        let summary = days == 1 ? "One session" : "\(days) sessions"
        let scope = groups.prefix(days).joined(separator: " / ")
        let estimates = proposals.map { 5 + ($0.movements.count * cost(sets) + 59) / 60 }
        let low = estimates.min() ?? minutes, high = estimates.max() ?? minutes
        let duration = low == high ? "\(low)" : "\(low)–\(high)"
        return Reply(text: "\(scope)\n\(summary) · about \(duration) min each\n\(gear)",
                     evidence: [.init(title: "Lift catalog", detail: "\(mode) · estimated time includes 5 min to warm up")],
                     routine: draft)
    }
}
