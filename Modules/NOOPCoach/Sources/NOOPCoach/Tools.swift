import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage
import NOOPTraining

extension Measure {
    func display(_ n: Double) -> String {
        guard n.isFinite else { return "—" }
        if self == .recovery { return DisplayUnits().value(n, self, units: true) }
        if isDuration { return Language.duration(minutes: n) }
        let suffix = unit.isEmpty || unit == "%" ? unit : " " + unit
        return n.formatted(.number.precision(.fractionLength(precision))) + suffix
    }
}

struct LocalTools: Sendable {
    let session: SourceSession
    let clock: DayClock
    let training: TrainingModel?
    let preferences: CoachPreferences
    var locale: Locale = .autoupdatingCurrent

    func verify(_ revision: Int64? = nil) async throws {
        try await session.check()
        let current = try await CoachStore.shared.options(session)
        guard current == preferences else { throw CoachError.changed }
        if let revision, try await session.store.editRevision(source: session.id) != revision {
            throw StorageError.concurrentChange
        }
        try await session.check()
    }

    func ask(_ q: Question, via tool: CoachTool, model: Bool) async throws -> Reply {
        try await verify()
        guard tool.allowed(preferences) else {
            let setting = !preferences.personal ? "Use my records" : tool == .journal ? "Journal" : "Nutrition imports"
            return Reply(text: "Turn on “\(setting)” in Coach privacy to use \(tool.label.lowercased()). You can still ask how a score works.")
        }
        let revision = try await session.store.editRevision(source: session.id)
        let key = clock.key(q.day)
        let start = clock.shifted(q.day, by: 1 - q.days)
        let from = clock.key(start), end = clock.shifted(q.day, by: 1)
        let range = "\(from) – \(key)"
        let result: Reply
        switch tool {
        case .diagnostics:
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            let engine = model ? "Apple’s on-device model is available." : "Local answers are active."
            result = Reply(text: "NOOP \(version ?? "")\n\(engine) Coach uses no cloud model. You control record access, speech and saved conversations in Coach privacy.",
                           evidence: [.init(title: tool.label, detail: ProcessInfo.processInfo.operatingSystemVersionString)])
        case .guide:
            result = Reply(text: Self.guide(q.measure), evidence: [.init(title: tool.label, detail: MetricsEngine.modelID)])
        case .freshness:
            if let latest = try await session.store.latestDay(source: session.id) {
                let time = latest.metrics["asOf"].flatMap { value -> String? in
                    guard (0...32_503_680_000).contains(value) else { return nil }
                    return Date(timeIntervalSince1970: value).formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).showingTime(in: locale))
                }
                result = Reply(text: "Latest stored day · \(latest.day)\n" +
                                (time.map { "Analysis cutoff · \($0)" } ?? "No analysis cutoff was saved.") +
                                "\nA saved score doesn’t confirm a live connection.",
                               evidence: [.init(title: tool.label, detail: latest.model)], destination: .device)
            } else { result = Self.missing(tool, "No saved daily summaries", .device) }
        case .nutrition:
            let rows = try await session.store.legacyNutrition(from: from, through: key)
            result = Self.nutrition(rows, range: range)
        case .journal:
            let first = clock.key(clock.shifted(q.day, by: -89))
            let rows = try await session.store.days(from: first, through: key, source: session.id)
            try await verify(revision)
            let entries = try await session.store.journals(from: first, through: key, source: session.id)
            result = Self.journal(entries, days: rows, key: key, text: q.text)
        case .workout, .zones:
            guard let count = q.workoutDays else {
                result = Reply(text: "Which day should I check? Ask about one workout date using YYYY-MM-DD.")
                break
            }
            let earliest = clock.shifted(q.day, by: 1 - count)
            // Storage returns the newest records in ascending order, with a
            // stable ID tie-break. One extra row distinguishes a capped list.
            let workouts = try await session.store.workouts(from: earliest, to: end, source: session.id,
                                                            includePayload: false, limit: 61)
            let window = count == 1 ? key : "\(clock.key(earliest)) – \(key)"
            result = workout(Array(workouts.reversed().prefix(60)), zones: tool == .zones,
                             range: window, truncated: workouts.count > 60)
        case .routines, .exercises:
            result = try await lift(q, tool: tool)
        case .day:
            let rows = try await session.store.days(from: key, through: key, source: session.id)
            result = Self.daily(rows, question: q, tool: tool, from: key, key: key)
        case .load,
             .trend where q.measure == .trainingLoad:
            let first = tool == .load ? q.day : clock.shifted(q.day, by: 1 - q.days * 2)
            let snapshot = try await session.trainingLoadDays(from: first, through: q.day, clock: clock)
            result = Self.daily(snapshot.days, question: q, tool: tool, from: from, key: key, load: snapshot.current)
        default:
            let days = try await session.store.days(from: clock.key(clock.shifted(q.day, by: 1 - q.days * 2)),
                                                    through: key, source: session.id)
            result = Self.daily(days, question: q, tool: tool, from: from, key: key)
        }
        try await verify(revision)
        var reply = result
        reply.personal = tool != .diagnostics && tool != .guide
        return reply
    }

    static func missing(_ tool: CoachTool, _ scope: String, _ route: Destination) -> Reply {
        Reply(text: "\(scope). I don’t have enough recorded data for \(tool.label.lowercased()).",
              evidence: [.init(title: tool.label, detail: scope)], destination: route)
    }

    static func daily(_ rows: [DaySummary], question q: Question, tool: CoachTool,
                      from: String, key: String, load: TrainingLoad? = nil) -> Reply {
        let current = rows.first { $0.day == key }
        let span = rows.filter { $0.day >= from && $0.day <= key }
        if tool == .trend && q.measure != .trainingLoad && q.compares &&
            (q.text.contains("brief") || q.text.contains("review") || q.text.contains("summary")) {
            let names: [Measure] = [.recovery, .strain, .sleepMinutes, .hrv]
            let lines = names.compactMap { item -> String? in
                let values = span.compactMap { $0.read(item) }
                guard let mean = values.mean else { return nil }
                return "\(item.label) · \(item.display(mean)) over \(values.count) days"
            }
            guard !lines.isEmpty else { return missing(tool, "No daily values for \(from) – \(key)", .device) }
            return Reply(text: "Recorded daily averages\n" + lines.joined(separator: "\n"),
                         evidence: [.init(title: "Weekly brief", detail: "\(from) – \(key)")],
                         destination: .trend(.recovery), prompt: "Compare sleep this week",
                         chart: TrendCard(measure: .recovery, through: key, count: q.days, rows: span))
        }
        if tool == .trend && q.compares {
            let measure = q.measure
            let prior = rows.filter { $0.day < from }.compactMap { $0.read(measure) }
            let observed = span.compactMap { $0.read(measure) }
            guard let mean = observed.mean else { return missing(tool, "No \(measure.label) from \(from) to \(key)", .trend(measure)) }
            let name = measure == .trainingLoad ? "7-day training load (0–21)" : measure.label
            var copy = "\(name) averaged \(measure.display(mean)) across \(observed.count) of \(q.days) days."
            if let earlier = prior.mean {
                copy += "\nPrevious \(q.days) days · \(measure.display(earlier)) from \(prior.count) readings."
            } else { copy += "\nThere’s no previous period to compare." }
            if observed.count < q.days || prior.count < q.days { copy += " Missing days are excluded." }
            return Reply(text: copy, evidence: [.init(title: tool.label, detail: "\(from) – \(key)")],
                         destination: .trend(measure), prompt: "How is \(measure.label) calculated?",
                         chart: TrendCard(measure: measure, through: key, count: q.days, rows: span))
        }
        guard let day = current else { return missing(tool, "No daily summary for \(key)", .device) }
        let evidence = [Citation(title: "\(tool.label) · \(key)", detail: day.model)]
        func metrics(_ names: [Measure]) -> String {
            names.compactMap { m in day.read(m).map { "\(m.label) \(m.display($0))" } }.joined(separator: "   ·   ")
        }
        var answer = "", action: Destination = .today(key), prompt: String?
        switch tool {
        case .day:
            if let evening = q.briefEvening {
                guard let copy = BriefCopy(day, evening: evening) else {
                    return missing(tool, "No matching values for \(key)", .device)
                }
                let title = evening ? "Evening brief" : "Morning brief"
                return Reply(text: "\(title) · \(key)\n\(copy.evidence)\n\(copy.action)", evidence: evidence,
                             destination: .today(key), prompt: evening ? "How did I sleep?" : "How is my training load?")
            }
            answer = metrics([.recovery, .strain, .sleep])
            let more = metrics([.sleepMinutes, .hrv, .restingHR])
            if !more.isEmpty { answer += "\n" + more }
            if let target = day.metrics["target"], let strain = day.read(.strain) {
                answer += "\n" + targetNote(target, strain)
            }
            prompt = "How is my training load?"
        case .readiness:
            answer = metrics([.recovery, .hrv, .restingHR, .sleepMinutes])
            if !answer.isEmpty {
                switch RecoveryBand(day.read(.recovery)) {
                case .low: answer += "\nRecovery is in the low band. Consider an easier session."
                case .moderate: answer += "\nRecovery is in the moderate band. Keep the session flexible."
                case .high: answer += "\nRecovery is in the high band. Check your recent load before adding work."
                case nil: answer += "\nThere’s no Recovery score for this day."
                }
                if day.read(.hrv) != nil {
                    let previous = rows.filter { $0.day < key }.suffix(7).compactMap { $0.read(.hrv) }
                    if let mean = previous.mean, previous.count >= 3 {
                        answer += "\nPrior HRV average · \(Measure.hrv.display(mean)) over \(previous.count) recorded nights. This comparison alone can’t establish a cause."
                    }
                }
            }
            action = .trend(.recovery)
            prompt = "Compare my HRV this week"
        case .sleep:
            answer = metrics([.sleepMinutes, .sleep, .efficiency])
            let detail = metrics([.deep, .rem, .sleepNeed, .sleepDebt])
            if !detail.isEmpty { answer += "\n" + detail }
            if let slept = day.read(.sleepMinutes), let need = day.read(.sleepNeed) {
                answer += slept >= need ? "\nYou met the recorded sleep need." :
                    "\nTime asleep fell \(Language.duration(minutes: need - slept)) short of the recorded need."
            }
            if let nap = day.metrics["napMinutes"], nap > 0 { answer += "\nNaps · \(Language.duration(minutes: nap))" }
            action = q.text.contains("alarm") ? .alarms : .sleep
            prompt = "Compare my sleep this week"
        case .load:
            answer = metrics([.strain, .recovery])
            if let load {
                answer += "\n7-day load \(Measure.trainingLoad.display(load.acute)) · 42-day load \(Measure.trainingLoad.display(load.chronic)) on the 0–21 scale."
            } else if q.measure == .trainingLoad {
                answer += "\nTraining load needs Strain on this date and at least 14 measured days. Three consecutive missing days restart the comparison."
            }
            if let target = day.metrics["target"], let strain = day.read(.strain) {
                answer += "\n" + targetNote(target, strain)
            } else if !answer.isEmpty { answer += "\nThere’s no recorded strain target for this day." }
            action = .training
            prompt = "Review my last workout"
        default:
            answer = metrics([q.measure])
            action = .trend(q.measure)
            prompt = "Compare \(q.measure.label) this week"
        }
        let clean = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return missing(tool, "No matching values for \(key)", action) }
        return Reply(text: clean, evidence: evidence, destination: action, prompt: prompt)
    }

    private static func targetNote(_ target: Double, _ strain: Double) -> String {
        let low = target * 0.85, upper = min(21, target * 1.10)
        let state = strain < low ? "below" : strain > upper ? "above" : "inside"
        return "You’re \(state) the suggested strain range of \(Measure.strain.display(low))–\(Measure.strain.display(upper))."
    }

    static func guide(_ measure: Measure) -> String {
        switch measure {
        case .trainingLoad:
            "Training load compares 7-day and 42-day weighted Strain on a 0–21 scale. Recent days carry more weight. A measured zero counts. A gap of three days restarts the comparison."
        case .strain:
            "Strain runs from 0 to 21. Higher sustained heart rates add more load. Logged strength work can add muscular load. Missing sensor time limits the estimate."
        case .recovery:
            "Recovery compares overnight HRV and resting heart rate with your own history. Sleep and other available signals can shift the result. A missing score can reflect calibration or incomplete wear."
        case .hrv:
            "HRV is the variation between heartbeats, measured in milliseconds. NOOP averages qualified five-minute RMSSD windows across the night. Compare it with your own trend."
        case .restingHR:
            "Resting HR is the lowest qualifying five-minute average during the recorded night, in beats per minute."
        case .stress:
            "Stress is a 0–3 estimate from covered waking hours. The optional personal view uses your recent daytime pulse as a reference. It can’t identify your emotions."
        case .sleep, .sleepMinutes, .sleepDebt, .sleepNeed, .deep, .rem, .efficiency:
            "Sleep performance compares recorded sleep against need, efficiency and available consistency. Need considers prior strain, debt and naps. Stages are estimates. Unknown time stays unclassified."
        case .energy:
            "Daily calories combine estimated resting energy for elapsed time with movement-related energy. Food intake is separate."
        default:
            "\(measure.label) comes from available records. \(measure.unit.isEmpty ? "" : "The unit is \(measure.unit). ")Missing days are excluded from averages."
        }
    }
}

extension Array where Element == Double {
    var mean: Double? { isEmpty ? nil : reduce(0, +) / Double(count) }
}
