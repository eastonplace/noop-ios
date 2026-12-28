import Foundation

struct RoutineImport: Sendable {
    let sourceID: UUID
    var plans: [Routine] = []
    var movements: [Movement] = []
    var warnings: [String] = []

    static func read(
        _ url: URL, sourceID: UUID, index: TrainingIndex,
        workbook: (@Sendable (Data) throws -> [String: Data])?
    ) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let limit = 8 << 20
        guard let data = try file.read(upToCount: limit + 1), data.count <= limit else { throw PlanProblem.limit }
        let tables: [PlanTable]
        switch url.pathExtension.lowercased() {
        case "xlsx":
            guard let workbook else { throw PlanProblem.workbook }
            tables = try PlanTable.workbook(workbook(data))
        case "csv": tables = [try PlanTable.csv(data)]
        default: throw PlanProblem("Choose a CSV or XLSX file.")
        }
        return try preview(tables, sourceID: sourceID, index: index)
    }

    static func preview(_ tables: [PlanTable], sourceID: UUID, index: TrainingIndex) throws -> Self {
        var batch = Self(sourceID: sourceID)
        let existing = Set(index.routines.map { token($0.name) })
        var byName = Dictionary(grouping: index.exercises + Movement.catalog, by: { token($0.name) })
        var modes: [String: String] = [:]
        var routineIDs: [String: Int] = [:]
        var ignored = Set<String>()
        var assumed = false
        var defaults = false
        for table in tables {
            guard let header = table.rows.firstIndex(where: { $0.contains(where: { !$0.trim.isEmpty }) }) else {
                continue
            }
            let keys = table.rows[header].map(column)
            let names = keys.filter { !$0.isEmpty }
            guard keys.contains("exercise") else { throw PlanProblem("Add an Exercise column to each sheet.") }
            guard Set(names).count == names.count, Set(names).intersection(["kg", "lb", "load"]).count <= 1 else {
                throw PlanProblem("Use one column per field and one weight column.")
            }
            for (raw, key) in zip(table.rows[header], keys) where key == "?" + token(raw) { ignored.insert(raw) }
            for (rowIndex, cells) in table.rows.enumerated() where rowIndex > header {
                try Task.checkCancellation()
                guard cells.contains(where: { !$0.trim.isEmpty }) else { continue }
                let source = (table.title.map { $0 + ", " } ?? "") + "row \(rowIndex + 1)"
                func issue(_ reason: String) -> PlanProblem { PlanProblem("\(source) · \(reason)") }
                var data: [String: String] = [:]
                for (i, raw) in cells.enumerated() where !raw.trim.isEmpty {
                    guard keys.indices.contains(i), !keys[i].isEmpty else {
                        throw issue("A value has no column header.")
                    }
                    data[keys[i]] = raw.trim
                }
                let name = data["exercise"] ?? ""
                let id = token(name)
                let title = data["routine"] ?? table.title ?? "Imported routine"
                let key = token(title)
                guard !id.isEmpty, name.count <= 120, !key.isEmpty, title.count <= 120 else {
                    throw issue("Give each exercise and routine a name of up to 120 characters.")
                }
                guard !existing.contains(key) else {
                    throw issue("A routine named \(title) already exists. Rename it before importing.")
                }
                if routineIDs[key] == nil {
                    guard batch.plans.count < 50 else { throw PlanProblem.limit }
                    routineIDs[key] = batch.plans.count
                    batch.plans.append(Routine(name: title, items: []))
                }
                guard let j = routineIDs[key], batch.plans[j].items.count < 200 else { throw PlanProblem.limit }
                if let mode = data["mode"]?.lowercased() {
                    guard ["strength", "hypertrophy", "endurance"].contains(mode),
                        modes[key] == nil || modes[key] == mode
                    else {
                        throw issue("Choose one mode per routine from Strength, Hypertrophy or Endurance.")
                    }
                    modes[key] = mode
                    batch.plans[j].mode = mode.capitalized
                }
                if let notes = data["routineNote"] {
                    guard notes.count <= 2000, batch.plans[j].note.isEmpty || batch.plans[j].note == notes else {
                        throw issue("Use one routine note of up to 2,000 characters.")
                    }
                    batch.plans[j].note = notes
                }
                let candidates = byName[id] ?? []
                let selected = candidates.filter { item in
                    data["equipment"].map { token(item.equipment) == token($0) } ?? true
                }
                let move: Movement
                if let first = selected.first {
                    guard selected.allSatisfy({ $0.id == first.id }) else {
                        throw issue("Specify the equipment for \(name) to distinguish matching exercises.")
                    }
                    move = first
                } else {
                    guard (data["equipment"]?.count ?? 0) <= 120, (data["muscle"]?.count ?? 0) <= 120 else {
                        throw PlanProblem.limit
                    }
                    let new = Movement(
                        name: name, muscle: data["muscle"] ?? "Other", equipment: data["equipment"] ?? "Other")
                    batch.movements.append(new)
                    byName[id, default: []].append(new)
                    move = new
                }
                guard !batch.plans[j].items.contains(where: { $0.id == move.id }) else {
                    throw issue("Use one row for \(name) and put the total in Sets.")
                }
                var item = Prescription(move: move, restSeconds: index.restSeconds)
                item.note = data["notes"] ?? ""
                if let field = data["sets"] {
                    guard let n = number(field).flatMap(Int.init(exactly:)), (1...100).contains(n) else {
                        throw issue("Sets must be a whole number from 1 to 100.")
                    }
                    item.sets = n
                } else {
                    defaults = true
                }
                if let field = data["reps"] {
                    let parts = field.components(separatedBy: CharacterSet(charactersIn: "-–—"))
                    let integers = parts.compactMap { number($0.trim).flatMap(Int.init(exactly:)) }
                    guard (1...2).contains(parts.count), integers.count == parts.count, integers == integers.sorted(),
                        integers.allSatisfy({ (1...1000).contains($0) })
                    else { throw issue("Use whole reps or an increasing range like 8–12.") }
                    item.reps = integers.map(String.init).joined(separator: "–")
                } else {
                    defaults = true
                }
                if let field = data["rest"] {
                    var text = field.lowercased()
                    let suffix = String(text.reversed().prefix(while: \.isLetter).reversed())
                    text.removeLast(suffix.count)
                    let minutes = ["m", "min", "mins", "minute", "minutes"].contains(suffix)
                    guard minutes || ["", "s", "sec", "secs", "second", "seconds"].contains(suffix),
                        let value = number(text.trim), let seconds = Int(exactly: value * (minutes ? 60 : 1)),
                        (0...3600).contains(seconds)
                    else { throw issue("Rest must resolve to 0–3,600 whole seconds.") }
                    item.restSeconds = seconds
                } else {
                    defaults = true
                }
                if let field = data["effort"] {
                    guard let value = number(field), (1...10).contains(value) else {
                        throw issue("RPE must be between 1 and 10.")
                    }
                    item.targetEffort = "RPE " + value.formatted()
                }
                if let field = ["kg", "lb", "load"].first(where: { data[$0] != nil }),
                    var text = data[field]?.lowercased()
                {
                    let suffix = String(text.reversed().prefix(while: \.isLetter).reversed())
                    text.removeLast(suffix.count)
                    var choices = Set<String>()
                    for unit in [field == "load" ? "" : field, data["unit"]?.lowercased() ?? "", suffix]
                    where !unit.isEmpty {
                        switch unit {
                        case "kg", "kgs", "kilogram", "kilograms": choices.insert("kg")
                        case "lb", "lbs", "pound", "pounds": choices.insert("lb")
                        default: throw issue("Use kg or lb for the weight unit.")
                        }
                    }
                    guard choices.count <= 1, let amount = number(text.trim) else {
                        throw issue("Check conflicting weight units or missing load.")
                    }
                    if choices.isEmpty { assumed = true }
                    let kg = amount * (choices.contains("lb") ? Units.kgPerPound : 1)
                    guard (0...2000).contains(kg) else {
                        throw issue("Check the weight. It must be between 0 and 2,000 kg.")
                    }
                    item.targetKg = kg
                }
                batch.plans[j].items.append(item)
            }
        }
        guard !batch.plans.isEmpty else { throw PlanProblem("Add one exercise per row below the header.") }
        if !ignored.isEmpty { batch.warnings.append("Ignored columns · " + ignored.sorted().joined(separator: ", ")) }
        if assumed { batch.warnings.append("Weights without units use kilograms.") }
        if defaults {
            batch.warnings.append("Missing sets, reps and rest use 3 sets, 8–12 reps and your default rest.")
        }
        return batch
    }

    private static func number(_ text: String) -> Double? {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
        guard normalized.allSatisfy({ $0.isNumber || $0 == "." }), let number = Double(normalized), number.isFinite
        else { return nil }
        return number
    }

    static func token(_ name: String) -> String {
        name.lowercased().filter(\.isLetterOrDigit)
    }

    private static func column(_ name: String) -> String {
        let key = token(name)
        switch key {
        case "exercise", "exercisename", "movement", "lift": return "exercise"
        case "routine", "day", "program", "programme", "workout": return "routine"
        case "routinenotes", "routinenote", "programnote", "programmenote", "workoutnote": return "routineNote"
        case "mode", "trainingmode": return "mode"
        case "muscle", "primarymuscle", "primary", "musclegroup": return "muscle"
        case "equipment", "": return key
        case "sets", "workingsets", "targetsets": return "sets"
        case "reps", "rep", "targetreps", "repetitions": return "reps"
        case "rest", "restsec", "rests", "restseconds": return "rest"
        case "rpe", "maxrpe", "targetrpe", "targetmaxrpe", "rpemax": return "effort"
        case "kg", "loadkg", "weightkg", "targetweightkg": return "kg"
        case "lb", "lbs", "loadlb", "loadlbs", "weightlb", "weightlbs", "targetweightlb": return "lb"
        case "weight", "load", "targetweight": return "load"
        case "weightunit", "loadunit", "unit": return "unit"
        case "note", "notes", "techniquenote", "cue": return "notes"
        default: return "?" + key
        }
    }
}

extension Character {
    fileprivate var isLetterOrDigit: Bool { isLetter || isNumber }
}

extension String {
    fileprivate var trim: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension TrainingModel {
    func accept(_ preview: RoutineImport) async -> Bool {
        guard isReady, configurationID == preview.sourceID else {
            report(TrainingProblem.stale)
            return false
        }
        let known = Set(index.routines.map { RoutineImport.token($0.name) })
        let movements = Set(
            index.exercises.map { RoutineImport.token($0.name) + "/" + RoutineImport.token($0.equipment) })
        guard !preview.plans.isEmpty,
            !preview.plans.contains(where: { known.contains(RoutineImport.token($0.name)) }),
            !preview.movements.contains(where: {
                movements.contains(RoutineImport.token($0.name) + "/" + RoutineImport.token($0.equipment))
            })
        else {
            report(PlanProblem("A routine or exercise with the same name already exists. Review the file again."))
            return false
        }
        return await editIndex {
            $0.routines.append(contentsOf: preview.plans)
            $0.exercises.append(contentsOf: preview.movements)
        }
    }
}
