import Foundation
import NOOPLogic
import NOOPStorage

enum CoachTool: String, Sendable, CaseIterable {
    case diagnostics = "app_diagnostics"
    case day = "current_day"
    case readiness
    case sleep = "sleep_history"
    case trend = "metric_trends"
    case workout = "workout_history"
    case zones = "workout_zones"
    case load = "training_load"
    case nutrition
    case journal = "journal_associations"
    case freshness = "data_freshness"
    case exercises = "exercise_catalog"
    case routines = "existing_routines"
    case guide = "metric_explanations"

    var label: String {
        switch self {
        case .diagnostics: "App diagnostics"
        case .day: "Daily summary"
        case .readiness: "Recovery and readiness"
        case .sleep: "Sleep history"
        case .trend: "Metric trends"
        case .workout: "Recent workouts"
        case .zones: "Workout zones"
        case .load: "Training load"
        case .nutrition: "Nutrition imports"
        case .journal: "Journal patterns"
        case .freshness: "Sync coverage"
        case .exercises: "Exercise library"
        case .routines: "Saved routines"
        case .guide: "Metric guide"
        }
    }
    var example: String {
        switch self {
        case .diagnostics: "Which Coach is running?"
        case .day: "Give me my morning brief"
        case .readiness: "How ready am I to train?"
        case .sleep: "How did I sleep?"
        case .trend: "Compare my HRV this week"
        case .workout: "Review my last workout"
        case .zones: "Show my workout zones"
        case .load: "How is my training load?"
        case .nutrition: "Show my protein intake"
        case .journal: "Which journal habits line up with recovery?"
        case .freshness: "When did I last sync?"
        case .exercises: "Build a 3-day dumbbell plan, 35 minutes per session"
        case .routines: "What routines have I saved?"
        case .guide: "How is Strain calculated?"
        }
    }

    func allowed(_ settings: CoachPreferences) -> Bool {
        switch self {
        case .guide, .diagnostics: true
        case .nutrition: settings.personal && settings.nutrition
        case .journal: settings.personal && settings.journal
        default: settings.personal
        }
    }
}

struct Question: Sendable {
    let raw, text: String
    let day: Date
    let days: Int
    let measure: Measure
    let tool: CoachTool?
    let isSafetySensitive: Bool
    let requestsDraft: Bool
    let compares: Bool
    /// Nil means the requested workout window needs clarification.
    let workoutDays: Int?
    var briefEvening: Bool? {
        guard tool == .day else { return nil }
        if text.contains("evening") { return true }
        if text.contains("morning") { return false }
        return nil
    }

    init(_ raw: String, date: Date, clock: DayClock, prior: Question? = nil) throws {
        let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1200).contains(clean.count), clean.utf8.count <= 5000 else { throw CoachError.empty }
        self.raw = clean
        let text = clean.lowercased().replacingOccurrences(of: "’", with: "'")
        self.text = text
        let parts = text.split(whereSeparator: { !$0.isNumber && !$0.isLetter && $0 != "-" }).map(String.init)
        let words = Set(parts)
        func has(_ names: String...) -> Bool { names.contains { $0.contains(" ") ? text.contains($0) : words.contains($0) } }
        let dates = parts.filter { part in
            let fields = part.split(separator: "-")
            return fields.count == 3 && fields[0].count == 4 && fields.allSatisfy { $0.allSatisfy(\.isNumber) }
        }
        let calendarDay = dates.first.flatMap(clock.start)
        let anchor = clock.start(of: date)
        day = calendarDay ?? (has("yesterday") ? clock.shifted(anchor, by: -1) : anchor)
        let period = parts.firstIndex(where: { ["day", "days", "weeks", "week"].contains($0) })
        var span = has("month", "monthly") ? 30 : 7
        if let i = period, i > 0, let n = Int(parts[i - 1]), n > 0 {
            span = min(30, n) * (parts[i].hasPrefix("week") ? 7 : 1)
        }
        days = min(30, span)
        isSafetySensitive = has("diagnose", "diagnosis", "prescribe", "treat", "treatment", "medication",
                                "medications", "dose", "disease", "chest pain", "faint", "fainting",
                                "emergency", "symptoms", "suicide", "self harm", "heart attack")
        requestsDraft = has("build", "make", "draft", "create", "plan", "design", "suggest", "generate")
        compares = has("compare", "comparison", "trend", "trends", "average", "vs", "versus", "weekly",
                       "monthly", "week", "weeks", "month", "days", "baseline", "changed", "trending")
        let relativeDays = ["today", "yesterday"].filter(words.contains)
        if dates.count + relativeDays.count > 1 || (!dates.isEmpty && calendarDay == nil) {
            workoutDays = nil
        } else if calendarDay != nil || !relativeDays.isEmpty {
            // “Average pulse yesterday” still owns just that civil day.
            workoutDays = 1
        } else if period != nil || has("month", "monthly", "weekly") {
            workoutDays = days
        } else {
            workoutDays = 30
        }
        let named: Measure? = {
            if has("hrv", "rmssd") { return .hrv }
            if has("rhr", "resting heart", "resting hr") { return .restingHR }
            if has("sleep debt") { return .sleepDebt }
            if has("sleep need") { return .sleepNeed }
            if has("efficiency") { return .efficiency }
            if has("deep") { return .deep }
            if has("rem") { return .rem }
            if has("sleep score", "sleep performance") { return .sleep }
            if has("sleep", "slept", "bedtime") { return .sleepMinutes }
            if has("respiration", "breathing", "respiratory") { return .respiratoryRate }
            if has("oxygen", "spo2") { return .oxygen }
            if has("temperature", "temp") { return .temperature }
            if has("stress", "stressed") { return .stress }
            if has("steps") { return .steps }
            if has("calories", "energy", "kcal") { return .energy }
            if has("strain", "effort") { return .strain }
            if has("load") { return .trainingLoad }
            if has("recovery", "recovered", "ready") { return .recovery }
            return nil
        }()
        measure = named ?? prior?.measure ?? .recovery
        let workout = has("workout", "workouts", "session")
        if has("diagnostics", "version", "on-device", "which coach", "ai", "apple intelligence", "privacy") { tool = .diagnostics }
        else if has("explain", "calculated", "meaning", "means", "mean", "defined", "guide", "definition", "what is hrv") { tool = .guide }
        else if has("sync", "missing", "stale", "coverage", "updated", "synced", "fresh", "freshness") { tool = .freshness }
        else if has("journal", "habits", "habit", "alcohol", "drinking", "wine", "beer", "coffee",
                    "caffeine", "espresso", "cocktail", "sauna", "magnesium", "correlation") { tool = .journal }
        else if has("nutrition", "food", "protein", "macros", "carbs", "intake", "ate", "eaten") { tool = .nutrition }
        else if has("zones", "zone") { tool = .zones }
        else if has("routines", "routine") && !requestsDraft { tool = .routines }
        else if !requestsDraft && workout { tool = .workout }
        else if has("exercise", "exercises", "catalog", "dumbbell", "dumbbells", "barbell", "bodyweight",
                    "routine", "routines", "squat", "squats", "bench", "chest", "biceps", "lift", "lifts")
                    || (requestsDraft && (workout || has("plan", "strength", "lifting", "split", "ppl", "sessions", "legs", "upper", "lower"))) { tool = .exercises }
        else if has("ran", "run", "ride", "activity", "activities") { tool = .workout }
        else if compares && named == .trainingLoad { tool = .trend }
        else if has("load", "strain target", "target", "done enough", "push more", "train today") { tool = .load }
        else if has("weekly brief", "weekly review", "week in review", "week summary", "weekly summary") { tool = .trend }
        else if has("brief", "morning", "evening", "today", "summary", "overview", "yesterday") && named == nil { tool = .day }
        else if compares && (named != nil || prior != nil) { tool = .trend }
        else if has("sleep", "slept", "nap", "naps", "bedtime", "alarm", "night", "rem", "deep", "wind-down", "wind down") { tool = .sleep }
        else if has("train", "training", "readiness", "recovery", "recover", "ready", "recovered", "push", "hrv", "rhr", "resting hr") { tool = .readiness }
        else if named != nil { tool = .trend }
        else if let prior, has("why", "more", "again", "compare", "about", "week", "month", "days", "those", "that") { tool = prior.tool }
        else { tool = nil }
    }

    static func suggestions(_ days: [DaySummary], for day: String, evening: Bool = false) -> [String] {
        let brief = evening ? "Give me my evening brief" : "Give me my morning brief"
        let backup = [brief, "How ready am I to train?", "Compare my HRV this week"]
        guard let current = days.last(where: { $0.day == day }) else { return backup + ["How did I sleep?"] }
        var chips: [String] = []
        switch RecoveryBand(current.read(.recovery)) {
        case .low: chips.append("What changed in my recovery?")
        case .moderate: chips.append("How ready am I to train?")
        case .high: chips.append("What is my strain target?")
        case nil: break
        }
        let history = days.filter { $0.day < day }.suffix(30).compactMap { $0.read(.hrv) }
        if let hrv = current.read(.hrv), history.count >= 4,
           hrv < 0.85 * history.reduce(0, +) / Double(history.count) {
            chips.append("Is my HRV trending down?")
        }
        if (current.read(.sleepMinutes) ?? 360) < 360 { chips.append("How much sleep debt do I have?") }
        if (current.read(.strain) ?? 0) >= 14 { chips.append("Have I done enough today?") }
        let choices = Array(chips.prefix(2)) + [brief]
        return Array((choices + backup.filter { !choices.contains($0) }).prefix(3)) + ["How did I sleep?"]
    }
}
