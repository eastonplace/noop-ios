#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import Charts

    struct ExerciseLibrary: View {
        let model: TrainingModel
        var select: ((Movement) -> Void)?
        @Environment(\.dismiss) private var dismiss
        @State private var query = ""
        @State private var equipment = ""
        @State private var muscle = ""
        @State private var matches: [Movement] = []
        @State private var applied: ExerciseFilter?
        @State private var custom = false
        @State private var instructions: Movement?
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            let filter = ExerciseFilter(text: query, muscle: muscle, equipment: equipment, custom: model.index.exercises)
            List {
                Section {
                    ViewThatFits(in: .horizontal) {
                        if type < .xxLarge {
                            HStack { filters(filter, stacked: false) }
                        }
                        VStack(alignment: .leading, spacing: 0) { filters(filter, stacked: true) }
                    }
                }.listRowBackground(Ink.canvas)
                if applied == nil {
                    ProgressView("Opening exercise library…").listRowBackground(Ink.canvas)
                } else if applied == filter && matches.isEmpty {
                    Section("No matching exercises") {
                        Button("Clear search and filters") { query = ""; equipment = ""; muscle = "" }
                        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (select != nil || !model.isActive) {
                            Button("Create “\(query)”") { custom = true }
                        }
                    }.listRowBackground(Ink.canvas)
                } else {
                    Section {
                        ForEach(matches) { move in
                            if let select {
                                HStack(spacing: 12) {
                                    Button { instructions = move } label: {
                                        ExerciseImage(move: move).contentShape(.rect)
                                    }.accessibilityLabel("View \(move.name) instructions")
                                    Button { select(move) } label: {
                                        HStack {
                                            ExerciseText(move: move)
                                            Image(systemName: "plus").font(.subheadline.weight(.medium))
                                        }.frame(minHeight: 52).contentShape(.rect)
                                    }.accessibilityLabel("Add \(move.name)")
                                }.buttonStyle(.plain)
                            } else {
                                NavigationLink {
                                    ExerciseDetail(model: model, move: move).plainBackButton()
                                } label: {
                                    HStack(spacing: 12) {
                                        ExerciseImage(move: move)
                                        ExerciseText(move: move)
                                    }
                                }
                            }
                        }
                    } header: {
                        Kicker(matches.count == 1 ? "1 exercise" : "\(matches.count.formatted()) exercises")
                    }.disabled(applied != filter).listRowBackground(Ink.canvas)
                }
            }.listStyle(.plain).trainingCanvas()
                .navigationTitle(select == nil ? "Library" : "Add exercise")
                .navigationBarTitleDisplayMode(.inline)
                .inlineSearch("Exercise, muscle or equipment", text: $query, id: "train.exercise.search")
                .sheet(item: $instructions) { move in
                    NavigationStack {
                        ExerciseDetail(model: model, move: move)
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { instructions = nil }
                                }.plainChrome()
                            }
                    }.tint(Ink.accent)
                }
                .toolbar {
                    if select != nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome() }
                    ToolbarItem(placement: .primaryAction) {
                        Button("Custom") { custom = true }.accessibilityLabel("Custom exercise")
                            .disabled(model.isActive && select == nil)
                    }.plainChrome()
                }
                .task(id: filter) {
                    guard applied != filter else { return }
                    if !query.isEmpty { try? await Task.sleep(for: .milliseconds(90)) }
                    guard !Task.isCancelled else { return }
                    let listed = await filter.find()
                    guard !Task.isCancelled else { return }
                    matches = listed
                    applied = filter
                }
                .sheet(isPresented: $custom) {
                    CustomMovement(model: model, name: query) { created in
                        custom = false
                        if let select {
                            select(created)
                        } else {
                            query = created.name
                            muscle = ""
                            equipment = ""
                        }
                    }
                    .modifier(TrainingEditor(model: model, active: true))
                }
                .tint(Ink.accent)
                .preferredColorScheme(.dark)
        }

        @ViewBuilder private func filters(_ filter: ExerciseFilter, stacked: Bool) -> some View {
            filterMenu("Equipment", all: "All equipment", names: filter.equipmentNames, selection: $equipment)
                .fixedSize(horizontal: !stacked, vertical: true)
            if !stacked { Spacer(minLength: 8) }
            filterMenu("Muscle", all: "All muscles", names: filter.muscles, selection: $muscle)
                .fixedSize(horizontal: !stacked, vertical: true)
        }

        private func filterMenu(_ title: String, all: String, names: [String], selection: Binding<String>) -> some View {
            let value = selection.wrappedValue
            let label = value.isEmpty ? all : value
            return NOOPMenu(title) {
                NOOPOption(all, selected: value.isEmpty) { selection.wrappedValue = "" }
                ForEach(names, id: \.self) { name in
                    NOOPOption(name, selected: value == name) { selection.wrappedValue = name }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(label).font(.subheadline.weight(.medium))
                    Image(systemName: "chevron.down").font(.caption2)
                }.frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(label)
        }
    }

    private struct ExerciseText: View {
        let move: Movement
        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                Text(move.name).font(.body.weight(.medium))
                let detail = [move.muscle, move.equipment].filter { !$0.isEmpty }.joined(separator: " · ")
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(Ink.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).multilineTextAlignment(.leading)
        }
    }

    private struct CustomMovement: View {
        let model: TrainingModel
        @State var name: String
        var save: (Movement) -> Void
        @State private var muscle = ""
        @State private var equipment = ""
        @State private var instructions = ""
        @Environment(\.dismiss) private var dismiss
        var body: some View {
            NavigationStack {
                List {
                    Section {
                        TextField("Name", text: $name).font(.title2.weight(.medium))
                        TextField("Muscle", text: $muscle)
                        TextField("Equipment", text: $equipment)
                        TextField("Instructions", text: $instructions, axis: .vertical).lineLimit(3...8)
                    }
                }.listStyle(.plain).trainingCanvas()
                    .navigationTitle("New exercise")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                let next = Movement(
                                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                                    muscle: muscle, equipment: equipment, instructions: instructions)
                                Task {
                                    if model.isActive {
                                        save(next)
                                        return
                                    }
                                    if await model.editIndex({ $0.exercises.append(next) }) {
                                        save(next)
                                    }
                                }
                            }.disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || model.busy)
                        }.plainChrome()
                    }
            }.tint(Ink.accent).preferredColorScheme(.dark)
        }
    }

    struct ExerciseDetail: View {
        let model: TrainingModel
        let move: Movement
        var body: some View {
            ScrollView {
                VStack(spacing: 18) {
                    if move.image != nil { ExerciseImage(move: move, dimension: 152) }
                    TrainingSection {
                        Text(move.name).font(.title2.weight(.medium))
                        if !move.muscle.isEmpty { LabeledContent("Primary", value: move.muscle) }
                        if !move.secondary.isEmpty {
                            LabeledContent("Also works", value: move.secondary.joined(separator: ", "))
                        }
                        if !move.equipment.isEmpty { LabeledContent("Equipment", value: move.equipment) }
                        if !move.instructions.isEmpty {
                            Divider()
                            Text(move.instructions).font(.body).lineSpacing(4).foregroundStyle(Ink.secondary)
                        }
                    }
                    let points = model.index.progress(move.id)
                    if !points.isEmpty { ExerciseGraph(points: points, units: model.units) }
                }.padding(16)
            }.trainingCanvas().navigationTitle("Exercise").navigationBarTitleDisplayMode(.inline)
        }
    }

    private struct ExerciseGraph: View {
        let points: [Performance]
        let units: Units
        @State private var metric = "Load"
        var body: some View {
            let readings = points.compactMap(value)
            let label = metric == "Reps" ? "reps" : units.weightUnit
            TrainingSection {
                Kicker("Progress")
                ChoiceRow("Track", options: ["Load", "Reps", "Volume", "Est. 1RM"], selection: $metric) { $0 }
                if let peak = readings.max(), let latest = readings.last {
                    ReadingRow {
                        Reading(latest.formatted(.number.precision(.fractionLength(0...1))), "Latest · \(label)")
                        Reading(peak.formatted(.number.precision(.fractionLength(0...1))), "Best · \(label)")
                        Reading("\(readings.count)", readings.count == 1 ? "Session" : "Sessions")
                    }
                    if readings.count > 1 {
                        Chart(points) { point in
                            if let amount = value(point) {
                                if readings.count == points.count {
                                    LineMark(x: .value("Date", point.date), y: .value(metric, amount))
                                        .foregroundStyle(Ink.zones[1])
                                }
                                PointMark(x: .value("Date", point.date), y: .value(metric, amount))
                                    .foregroundStyle(Ink.accent).symbolSize(26)
                            }
                        }.frame(height: 160)
                    }
                    if metric == "Reps" {
                        Text("Reps in the heaviest working set of each session.")
                            .font(.footnote).foregroundStyle(Ink.secondary)
                    }
                } else {
                    Text("Estimates need a weighted working set of 1–12 reps.").foregroundStyle(Ink.secondary)
                }
                ForEach(points.suffix(10).reversed()) { entry in
                    Divider()
                    LabeledContent(
                        entry.date.formatted(.dateTime.month().day().year()),
                        value: metric == "Load"
                            ? "\(units.load(entry.weightKg)) \(units.weightUnit) × \(entry.reps)"
                            : value(entry).map { $0.formatted(.number.precision(.fractionLength(0...2))) + " " + label } ?? "—"
                    )
                    .font(.subheadline)
                }
            }
        }
        private func value(_ point: Performance) -> Double? {
            switch metric {
            case "Load": units.weight(point.weightKg)
            case "Reps": Double(point.reps)
            case "Volume": units.weight(point.volumeKg)
            default: point.maxEstimate.map { units.weight($0) }
            }
        }
    }

    struct TrainingProgress: View {
        var model: TrainingModel
        @State private var query = ""
        var body: some View {
            let rows = model.index.summaries.flatMap(\.performance)
            let names = Dictionary(grouping: rows, by: \.exerciseID).compactMapValues(\.first)
            List {
                if rows.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("No working sets yet").font(.title3.weight(.medium))
                        Text("Complete a Lift session to compare load, volume and estimated max.")
                            .font(.subheadline).foregroundStyle(Ink.secondary)
                    }.padding(.vertical, 12)
                } else {
                    let recent = rows.filter { $0.date >= Date().addingTimeInterval(-28 * 86400) }
                    let groups = Dictionary(grouping: recent, by: \.muscle).mapValues {
                        $0.reduce(0) { $0 + $1.setCount }
                    }
                    if !groups.isEmpty && query.isEmpty {
                        Section("Working sets by muscle · 28 days") {
                            let top = groups.keys.sorted { (groups[$0] ?? 0) > (groups[$1] ?? 0) }.prefix(8)
                            Chart(Array(top), id: \.self) { name in
                                BarMark(
                                    x: .value("Sets", groups[name] ?? 0),
                                    y: .value("Muscle", name.isEmpty ? "Other" : name)
                                )
                                .foregroundStyle(Ink.zones[1]).cornerRadius(2)
                            }.frame(height: CGFloat(top.count) * 32 + 24)
                        }.listRowBackground(Ink.canvas)
                    }
                    Section("By exercise") {
                        let visible = names.values.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
                            .sorted { $0.name < $1.name }
                        if visible.isEmpty { Text("No matching exercises").foregroundStyle(Ink.secondary) }
                        ForEach(visible) { entry in
                            NavigationLink {
                                ScrollView {
                                    ExerciseGraph(points: model.index.progress(entry.exerciseID), units: model.units)
                                        .padding(16)
                                }.navigationTitle(entry.name).trainingCanvas().plainBackButton()
                            } label: {
                                HStack(spacing: 10) {
                                    if let move = Movement.byID[entry.exerciseID], move.name == entry.name {
                                        ExerciseImage(move: move, dimension: 46)
                                    }
                                    LabeledContent(entry.name, value: "\(model.units.load(entry.weightKg)) \(model.units.weightUnit) × \(entry.reps)")
                                }
                            }
                        }
                    }.listRowBackground(Ink.canvas)
                }
            }.listStyle(.plain).trainingCanvas().navigationTitle("Progress")
                .inlineSearch("Search exercises", text: $query, id: "train.progress.search")
        }
    }

    /// Show the actual loading order on both sleeves. Keep the center and
    /// collars fixed while the drawing scales to fit larger plate counts.
    private struct LoadedBar: View {
        let plates: [Double]
        let largest: Double

        var body: some View {
            Canvas { context, size in
                let mid = size.height / 2
                let center = size.width / 2
                let step = min(21, size.width * 0.28 / Double(max(1, plates.count)))
                let collar = size.width * 0.19
                func band(_ x: CGFloat, _ width: CGFloat, _ height: CGFloat, _ gray: Double, radius: CGFloat = 1) {
                    let box = CGRect(x: x, y: mid - height / 2, width: width, height: height)
                    context.fill(Path(roundedRect: box, cornerRadius: radius), with: .color(Color(white: gray)))
                }
                band(0, size.width, 8, 0.48)
                for side in [-1.0, 1.0] {
                    let base = center + side * collar
                    band(side > 0 ? base : 0, center - collar, 15, 0.66)
                    band(base - 4, 8, 31, 0.84)
                    for (index, plate) in plates.enumerated() {
                        let ratio = plate / largest
                        let width = step * 0.9
                        let height = size.height * (0.34 + 0.62 * ratio)
                        let x = base + side * (5 + (Double(index) + 0.5) * step) - width / 2
                        band(x, width, height, 0.38 + 0.53 * ratio, radius: min(3, width / 3))
                        if width > 7 {
                            band(x + 1, width - 2, height - 6, 0.10 + 0.12 * ratio, radius: 2)
                            band(x + 3, width - 6, 4, 0.38 + 0.53 * ratio)
                        }
                    }
                }
            }.frame(height: 110).accessibilityHidden(true)
        }
    }

    struct PlateCalculator: View {
        let metric: Bool
        @State private var target = 0.0
        @State private var bar = 0.0
        @State private var excluded: Set<Double> = []
        var initial: Double?
        private var units: Units { Units(metric: metric) }
        private var sizes: [Double] { metric ? [25, 20, 15, 10, 5, 2.5, 1.25] : [45, 35, 25, 10, 5, 2.5] }
        var body: some View {
            ScrollView {
                VStack(spacing: 18) {
                    TrainingSection {
                        Kicker("Target · \(units.weightUnit)")
                        TextField("Weight", value: $target, format: .number)
                            .font(.largeTitle.weight(.medium)).monospacedDigit()
                            .keyboardType(.decimalPad)
                        Divider()
                        LabeledContent("Bar weight") {
                            TextField("Bar", value: $bar, format: .number).multilineTextAlignment(.trailing)
                                .keyboardType(.decimalPad)
                        }
                    }
                    TrainingSection {
                        if let load = PlateLoad(
                            target: target, bar: bar, metric: metric, available: sizes.filter { !excluded.contains($0) }
                        ) {
                            LabeledContent("Total", value: "\(load.total.formatted()) \(units.weightUnit)")
                                .font(.body.weight(.medium)).monospacedDigit()
                            LoadedBar(plates: load.plates, largest: sizes[0])
                            Kicker("Each side")
                            let groups = Dictionary(grouping: load.plates, by: { $0 })
                            if groups.isEmpty { Text("Empty bar") }
                            ForEach(groups.keys.sorted(by: >), id: \.self) { size in
                                let count = groups[size]?.count ?? 0
                                LabeledContent("\(size.formatted()) \(units.weightUnit)",
                                               value: count == 1 ? "1 plate" : "\(count) plates")
                                    .font(.subheadline.monospacedDigit())
                            }
                            if load.remainder > 0.001 {
                                Text(
                                    "\(load.remainder.formatted()) \(units.weightUnit) below target with these plates."
                                )
                                .foregroundStyle(Ink.secondary).font(.footnote)
                            }
                        } else {
                            Text("Enter a target of at least the bar weight and at most 2,500.").foregroundStyle(
                                Ink.secondary)
                        }
                    }
                    TrainingSection {
                        Kicker("Available plate sizes")
                        ForEach(sizes, id: \.self) { size in
                            Toggle(
                                "\(size.formatted()) \(units.weightUnit)",
                                isOn: Binding(
                                    get: { !excluded.contains(size) },
                                    set: { yes in if yes { excluded.remove(size) } else { excluded.insert(size) } }))
                        }
                    }
                }.padding(16)
            }.trainingCanvas().navigationTitle("Plate loader")
                .scrollDismissesKeyboard(.immediately)
                .onAppear {
                    if bar == 0 && target == 0 {
                        bar = metric ? 20 : 45
                        target = initial ?? (metric ? 100 : 225)
                    }
                }
        }
    }
#endif
