#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import NOOPMetrics

    struct LiftLogger: View {
        @Bindable var model: TrainingModel
        let session: TrainingSession
        @State private var choosing = false
        @State private var editing: TrainingSet?
        @State private var adjusting: Prescription?
        @State private var viewing: Movement?
        @State private var plates = false
        @Environment(\.dynamicTypeSize) private var type
        @Environment(\.locale) private var locale
        private var load: Double? { model.liftDrafts.current.input.load(locale: locale) }
        private var reps: Int? { model.liftDrafts.current.input.reps }
        private var canLog: Bool {
            !model.busy && !session.paused && reps != nil && load != nil
        }
        @FocusState private var focused: Field?
        enum Field: Hashable { case load, reps, note }

        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    if let item = session.currentItem {
                        exercisePlan(item)
                    } else {
                        Button("Add exercise", systemImage: "plus") { choosing = true }
                            .frame(minHeight: 60)
                    }
                    LiftReadouts(model: model)
                }
                .padding(.horizontal, 19).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .top, spacing: 0) {
                LiftBand(model: model, session: session)
                    .padding(.horizontal, 19).background(Ink.canvas)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if focused != nil && !session.paused { editingBar }
            }
            .onChange(of: session.paused) { _, paused in if paused { focused = nil } }
            .onChange(of: session.selected, initial: true) { _, _ in refill() }
            .onChange(of: focused) { _, value in
                if value == .load || value == .reps {
                    Task { @MainActor in
                        await Task.yield()
                        guard focused == value else { return }
                        UIApplication.shared.sendAction(
                            #selector(UIResponderStandardEditActions.selectAll(_:)), to: nil, from: nil, for: nil)
                    }
                }
            }
            .sheet(isPresented: $choosing) {
                NavigationStack {
                    ExerciseLibrary(model: model) { move in
                        model.changeSession { run in
                            if run.routine?.items.contains(where: { $0.id == move.id }) == false {
                                run.routine?.items.append(
                                    Prescription(move: move, restSeconds: model.index.restSeconds))
                            }
                            run.selected = move.id
                        }
                        choosing = false
                    }
                }
            }
            .sheet(item: $editing) { set in
                SetCorrection(model: model, set: set, didEdit: refill)
            }
            .sheet(item: $adjusting) { item in
                PrescriptionEditor(item: item, units: model.units) { changed in
                    model.changeSession { current in
                        if let i = current.routine?.items.firstIndex(where: { $0.id == changed.id }) {
                            current.routine?.items[i] = changed
                            if current.sets.filter({ $0.exerciseID == changed.id && !$0.isWarmup }).count < changed.sets
                            {
                                current.completedMoves.remove(changed.id)
                            } else {
                                current.completedMoves.insert(changed.id)
                            }
                        }
                    }
                    refill()
                    if changed.targetKg != item.targetKg, let kg = changed.targetKg {
                        model.liftDrafts.current.fillLoad(model.units.weight(kg), locale: locale)
                    }
                }
            }
            .sheet(item: $viewing) { move in
                NavigationStack {
                    ExerciseDetail(model: model, move: move)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { viewing = nil } }.plainChrome() }
                }.tint(Ink.accent)
            }
            .sheet(isPresented: $plates) {
                NavigationStack {
                    PlateCalculator(metric: model.units.metric, initial: load)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { plates = false } }.plainChrome() }
                }.tint(Ink.accent)
            }
        }

        private var editingBar: some View {
            HStack(spacing: 8) {
                if let item = session.currentItem {
                    Button { log(item) } label: {
                        let layout = type >= .xxLarge
                            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                            : AnyLayout(HStackLayout(spacing: 6))
                        layout {
                            Text(model.liftDrafts.current.warmup ? "Log warmup" : "Log set")
                                .font(.subheadline.weight(.medium))
                            if let load, let reps {
                                Text("\(load.formatted(.number.precision(.fractionLength(0...2)))) \(model.units.weightUnit) × \(reps)")
                                    .font(.subheadline).monospacedDigit().foregroundStyle(Ink.secondary)
                            }
                        }
                        .lineLimit(1).minimumScaleFactor(0.72).frame(minHeight: 48).contentShape(.rect)
                    }.disabled(!canLog).accessibilityIdentifier("train.keyboard.save")
                }
                Spacer(minLength: 0)
                if focused == .load || focused == .reps {
                    Button { focused = focused == .load ? .reps : .load } label: {
                        PlainBarIcon(focused == .load ? "chevron.right" : "chevron.left",
                                     label: focused == .load ? "Edit repetitions" : "Edit weight")
                    }.accessibilityIdentifier("train.keyboard.switch")
                }
                Button("Done") { focused = nil }.font(.subheadline.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("train.keyboard.done")
            }
            .buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 2)
            .background(Ink.canvas).overlay(alignment: .top) { Divider() }
        }

        // The workout can change between tapping an option and dismissing its sheet.
        private func liftOption(
            _ title: String, detail: String? = nil, selected: Bool = false, action: @escaping @MainActor () -> Void
        ) -> some View {
            NOOPOption(title, detail: detail, selected: selected) {
                let now = Date()
                guard let current = model.session, current.id == session.id, !current.ending,
                      current.selected == session.selected, current.controlToken(at: now) == session.controlToken(at: now)
                else { return }
                action()
            }
        }

        private func exercise(_ item: Prescription) -> some View {
            let items = session.routine?.items ?? []
            let position = (items.firstIndex(where: { $0.id == item.id }) ?? 0) + 1
            return HStack(alignment: .center, spacing: 2) {
                VStack(alignment: .leading, spacing: 4) {
                    NOOPMenu("Exercise") {
                        ForEach(items) { target in
                            liftOption(
                                target.move.name,
                                detail: session.completedMoves.contains(target.id) ? "Completed" : nil,
                                selected: target.id == item.id
                            ) { select(target) }
                        }
                        Divider()
                        liftOption("Add exercise") { choosing = true }
                        liftOption("Edit target") { adjusting = item }
                        liftOption("Instructions") { viewing = item.move }
                    } label: {
                        HStack(spacing: 6) {
                            Kicker("Exercise \(position) of \(items.count)", Ink.accent)
                            Image(systemName: "chevron.down").font(.caption.weight(.medium))
                        }.frame(minHeight: 44).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityIdentifier("train.move.choose")
                    Button { viewing = item.move } label: {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(item.move.name).font(.title.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Text("\(item.reps) reps · \(Units.clock(Double(item.restSeconds))) rest")
                                .font(.subheadline).foregroundStyle(Ink.secondary)
                            if let pair = item.superset {
                                Text("Superset \(pair)").font(.caption.weight(.medium))
                            }
                        }
                        .multilineTextAlignment(.leading).padding(.bottom, 14)
                    }.buttonStyle(.plain).accessibilityHint("Exercise instructions")
                }.frame(maxWidth: .infinity, alignment: .leading)
                Button { viewing = item.move } label: {
                    ExerciseImage(move: item.move, dimension: type.isAccessibilitySize ? 64 : type >= .xxLarge ? 90 : 126)
                        .contentShape(.rect)
                }.buttonStyle(.plain).accessibilityHidden(true)
            }
        }

        private func select(_ item: Prescription) {
            guard item.id != session.selected else { return }
            focused = nil
            model.changeSession { $0.selected = item.id }
        }

        private func exercisePlan(_ item: Prescription) -> some View {
            let entries = session.sets.filter { $0.exerciseID == item.id }
            let count = entries.lazy.filter { !$0.isWarmup }.count
            let complete = count >= item.sets
            let next = session.switchTarget(after: item)
            return VStack(alignment: .leading, spacing: 0) {
                exercise(item)
                if !item.targetEffort.isEmpty { Text(item.targetEffort).font(.subheadline).padding(.bottom, 6) }
                if !item.note.isEmpty {
                    Text(item.note).font(.subheadline).foregroundStyle(Ink.secondary).padding(.bottom, 12)
                }
                SetProgress(planned: item.sets, logged: count)
                if complete && !model.liftDrafts.current.extraSet {
                    completion(item, count: count, next: next)
                } else {
                    composer(item, count: count).disabled(session.paused)
                }
                if session.sets.last?.exerciseID != item.id, let last = session.sets.last {
                    loggedRow(last, title: last.exercise, undo: true)
                }
                if !entries.isEmpty {
                    ForEach(LiftEntry.numbered(entries), id: \.set.id) { entry in
                        loggedRow(entry.set, title: entry.label, undo: session.sets.last?.id == entry.set.id)
                    }
                }
                if let next, !complete || model.liftDrafts.current.extraSet {
                    Button { select(next) } label: {
                        HStack(spacing: 12) {
                            ExerciseImage(move: next.move, dimension: 49)
                            VStack(alignment: .leading, spacing: 3) {
                                Kicker("Switch to")
                                Text(next.move.name).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading)
                            }
                            Spacer()
                            Image(systemName: "arrow.right").font(.subheadline.weight(.medium))
                        }
                        .frame(minHeight: 62).contentShape(.rect).padding(.vertical, 10)
                    }.buttonStyle(.plain).accessibilityIdentifier("train.move.next")
                }
            }
        }

        private func completion(_ item: Prescription, count: Int, next: Prescription?) -> some View {
            VStack(alignment: .leading, spacing: 7) {
                Text(count == 1 ? "1 set complete" : "\(count) sets complete").font(.title3.weight(.medium))
                ReadingRow {
                    Button("Add another set") { model.liftDrafts.current.extraSet = true }
                        .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                    Spacer(minLength: 4)
                    if let next {
                        Button("Next exercise") { select(next) }.buttonStyle(LiftPrimary())
                    } else if !session.paused {
                        Button("Review Lift") {
                            guard !model.busy, model.session?.id == session.id else { return }
                            model.send(.pause, sessionID: session.id)
                            model.review()
                        }.buttonStyle(LiftPrimary()).accessibilityIdentifier("train.lift.review")
                    }
                }
                Divider()
            }.padding(.top, 19)
        }

        private func composer(_ item: Prescription, count: Int) -> some View {
            let previous = model.previousPerformance(for: item.id)
            let title = count < item.sets ? "Set \(count+1) of \(item.sets)" : "Extra set \(count+1)"
            return VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    NOOPMenu("Set type") {
                        liftOption(title, selected: !model.liftDrafts.current.warmup) {
                            model.liftDrafts.current.warmup = false
                        }
                        liftOption("Warmup", selected: model.liftDrafts.current.warmup) {
                            model.liftDrafts.current.warmup = true
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(model.liftDrafts.current.warmup ? "Warmup" : title).font(.body.weight(.medium))
                            Image(systemName: "chevron.down").font(.caption2.weight(.medium)).foregroundStyle(Ink.secondary)
                        }.frame(minHeight: 44).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityHint("Choose working set or warmup")
                        .accessibilityIdentifier("train.set.kind")
                    Spacer(minLength: 2)
                    NOOPMenu("RPE") {
                        liftOption("Unrated", selected: model.liftDrafts.current.rpe == nil) {
                            model.liftDrafts.current.rpe = nil
                        }
                        ForEach(1...10, id: \.self) { rating in
                            liftOption("RPE \(rating)", selected: model.liftDrafts.current.rpe == Double(rating)) {
                                model.liftDrafts.current.rpe = Double(rating)
                            }
                        }
                    } label: {
                        Text(model.liftDrafts.current.rpe.map { "RPE \($0.formatted())" } ?? "RPE")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(model.liftDrafts.current.rpe == nil ? Ink.secondary : .white)
                            .frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityHint("Rate perceived effort")
                        .accessibilityIdentifier("train.set.effort")
                    NOOPMenu("Set options") {
                        liftOption("Set note") {
                            model.liftDrafts.current.showingNote = true
                            focused = .note
                        }
                        Divider()
                        liftOption("Bodyweight") {
                            model.liftDrafts.current.fillLoad(0, locale: locale)
                        }
                        liftOption("Plate loader") { plates = true }
                        liftOption("Edit target") { adjusting = item }
                    } label: {
                        Image(systemName: "ellipsis").font(.body.weight(.medium))
                            .frame(width: 44, height: 44, alignment: .trailing).contentShape(.rect)
                    }
                    .accessibilityLabel("Set options").accessibilityHint("Notes, bodyweight, plate loader or target")
                    .accessibilityIdentifier("train.set.options")
                }.frame(minHeight: 52)
                ReadingRow(spacing: 23) {
                    input("Weight · \(model.units.weightUnit)", selected: focused == .load) {
                        TextField("—", text: $model.liftDrafts.current.weight)
                            .keyboardType(.decimalPad).focused($focused, equals: .load)
                            .submitLabel(.next).onSubmit { focused = .reps }
                            .accessibilityLabel("Weight in \(model.units.weightUnit)").accessibilityIdentifier("train.set.load")
                    }
                    input("Reps", selected: focused == .reps) {
                        TextField("—", text: $model.liftDrafts.current.repetitions)
                            .keyboardType(.numberPad).focused($focused, equals: .reps)
                            .submitLabel(.done).onSubmit { log(item) }
                            .accessibilityLabel("Repetitions").accessibilityIdentifier("train.set.reps")
                    }
                }
                if model.liftDrafts.current.showingNote || !model.liftDrafts.current.note.isEmpty {
                    TextField("Set note", text: $model.liftDrafts.current.note)
                        .focused($focused, equals: .note).frame(minHeight: 44)
                        .accessibilityIdentifier("train.set.note")
                }
                ReadingRow(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let previous {
                            Text("Last best · \(model.units.load(previous.weightKg)) \(model.units.weightUnit) × \(previous.reps)")
                                .font(.footnote).foregroundStyle(Ink.secondary)
                            if let proposed = previous.proposedLoad(for: item, metric: model.units.metric) {
                                Button("Use \(model.units.load(proposed)) \(model.units.weightUnit)") {
                                    model.liftDrafts.current.fillLoad(model.units.weight(proposed), locale: locale)
                                }.font(.footnote.weight(.medium)).frame(minHeight: 44).accessibilityHint("Last target met")
                            }
                        } else if load == nil {
                            Button("Use bodyweight") { model.liftDrafts.current.fillLoad(0, locale: locale) }
                                .font(.subheadline.weight(.medium)).foregroundStyle(Ink.secondary)
                                .frame(minHeight: 44)
                        } else if load == 0 {
                            Text("Bodyweight").font(.subheadline).foregroundStyle(Ink.secondary)
                        } else if let load, let reps {
                            Text("\((load * Double(reps)).formatted(.number.precision(.fractionLength(0...1)))) \(model.units.weightUnit) total")
                                .font(.subheadline).monospacedDigit().foregroundStyle(Ink.secondary)
                        }
                    }
                    Spacer(minLength: 0)
                    if !session.paused && focused == nil {
                        Button { log(item) } label: {
                            Text(model.liftDrafts.current.warmup ? "Log warmup" : "Log set")
                        }.buttonStyle(LiftPrimary()).accessibilityIdentifier("train.set.save")
                            .disabled(!canLog)
                    }
                }.frame(minHeight: 48).padding(.vertical, 14)
                Divider()
            }
        }

        private func input<V: View>(_ name: String, selected: Bool, @ViewBuilder _ field: () -> V) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Kicker(name, selected ? .white : Ink.secondary)
                field().font(.largeTitle.weight(.regular))
                    .monospacedDigit().minimumScaleFactor(0.6).frame(minHeight: 45)
                Rectangle().fill(selected ? Color.white : Color(white: 0.35)).frame(height: 1)
            }
        }

        private func loggedRow(_ set: TrainingSet, title: String, undo: Bool) -> some View {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { editing = set } label: {
                        ReadingRow(spacing: 8) {
                            Text(title).font(.subheadline).foregroundStyle(Ink.secondary)
                                .multilineTextAlignment(.leading)
                            Spacer(minLength: 2)
                            if let effort = set.rpe {
                                Text("RPE \(effort.formatted())").font(.caption).foregroundStyle(Ink.secondary)
                            }
                            Text("\(model.units.load(set.weightKg)) \(model.units.weightUnit) × \(set.reps)").font(.subheadline.weight(.medium))
                                .monospacedDigit()
                        }.frame(minHeight: 48).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityHint("Edit set")
                        .accessibilityActions {
                            if undo { Button("Undo set") { undoLatest(set) } }
                        }
                    if undo {
                        Button("Undo") { undoLatest(set) }
                            .font(.subheadline.weight(.medium)).foregroundStyle(Ink.secondary)
                            .frame(minWidth: 44, minHeight: 44).accessibilityIdentifier("train.set.undo")
                    }
                }
                Divider()
            }
        }

        private func undoLatest(_ set: TrainingSet) {
            guard model.session?.id == session.id, model.session?.sets.last?.id == set.id else { return }
            model.changeSession { $0.edit(set.id, replacing: nil) }
            refill()
        }

        private func refill() {
            guard let latest = model.session, latest.id == session.id, let id = latest.selected else { return }
            model.liftDrafts.refresh(latest, previous: model.previousPerformance(for: id), units: model.units, locale: locale)
        }

        private func log(_ item: Prescription) {
            let date = Date()
            guard canLog, model.liftDrafts.canSubmit(item.id), let load, let reps, let current = model.session,
                current.id == session.id, current.selected == item.id, !current.paused,
                current.controlToken(at: date) == session.controlToken(at: date)
            else { return }
            focused = nil
            let set = TrainingSet(
                movement: item.move, kg: model.units.kilograms(load), reps: reps, rpe: model.liftDrafts.current.rpe,
                warmup: model.liftDrafts.current.warmup, at: date, note: String(model.liftDrafts.current.note.prefix(500)))
            model.changeSession { current in current.add(set, at: date) }
            guard model.session?.sets.last?.id == set.id else { return }
            model.liftDrafts.logged()
            refill()
        }
    }

    /// One segment per prescribed working set. Warmups and extra sets stay
    /// in the log without changing the denominator or moving the input fields.
    private struct SetProgress: View {
        let planned: Int
        let logged: Int

        var body: some View {
            Canvas { context, size in
                guard (1...100).contains(planned) else { return }
                let gap = min(5, size.width / Double(planned) / 4)
                let stride = (size.width + gap) / Double(planned)
                for index in 0..<planned {
                    let bounds = CGRect(x: Double(index) * stride, y: 0, width: stride - gap, height: size.height)
                    context.fill(Path(roundedRect: bounds, cornerRadius: 1.5),
                                 with: .color(index < logged ? Ink.zones[1] : Ink.rule))
                }
            }
            .frame(height: 3)
            .accessibilityLabel("Working sets completed")
            .accessibilityValue("\(logged) of \(planned)")
        }
    }

    struct LiftPrimary: ButtonStyle {
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.subheadline.weight(.medium))
                .padding(.horizontal, 22).frame(minWidth: 120, minHeight: 46)
                .foregroundStyle(Ink.canvas)
                .background(enabled ? Ink.accent : Color(white: 0.47), in: .capsule)
                .opacity(configuration.isPressed ? 0.68 : 1)
        }
    }

    /// Keep controls stationary. The system updates the countdown and progress
    /// independently, and only the transition out of rest wakes this view.
    private struct LiftBand: View {
        let model: TrainingModel
        let session: TrainingSession
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            Group {
                if session.paused {
                    ReadingRow {
                        HStack {
                            Text("Paused")
                            Elapsed(session: session).foregroundStyle(Ink.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if let remaining = session.frozenRest, remaining > 0 {
                            Text("Rest  \(Units.clock(ceil(remaining)))").monospacedDigit()
                        }
                    }
                } else if let end = session.restUntil {
                    TimelineView(.explicit([Date(), end])) { tick in
                        if tick.date < end {
                            rest(until: end)
                        } else {
                            summary
                        }
                    }
                } else {
                    summary
                }
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 56)
            .overlay(alignment: .bottom) { Divider() }
        }

        private var summary: some View {
            let count = session.sets.count
            let sets = count == 1 ? "1 set" : "\(count) sets"
            let volume = model.units.load(session.sets.reduce(0) { $0 + $1.volumeKg })
            let totals = Text("\(sets) · \(volume) \(model.units.weightUnit)")
            return VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Elapsed(session: session).font(.body.weight(.medium)).foregroundStyle(.white)
                        .frame(maxWidth: type.isAccessibilitySize ? .infinity : 81, alignment: .leading)
                        .accessibilityLabel("Active duration")
                    if !type.isAccessibilitySize {
                        Spacer(minLength: 0)
                        totals
                        Spacer(minLength: 0)
                    }
                    LiftHeart(model: model)
                }
                if type.isAccessibilitySize { totals }
            }.foregroundStyle(Ink.secondary).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.72)
        }

        private func rest(until end: Date) -> some View {
            let start = end.addingTimeInterval(-Double(max(1, session.restDuration)))
            return HStack(spacing: 10) {
                Kicker("Rest")
                Text(timerInterval: start...end, countsDown: true)
                    .font(.title2.weight(.medium)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
                    .frame(maxWidth: 85, alignment: .leading)
                ViewThatFits(in: .horizontal) {
                    LiftHeart(model: model).fixedSize().monospacedDigit()
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 0)
                Button("+15s") { model.send(.addRest, sessionID: session.id) }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHint("Add 15 seconds to rest")
                Button("Skip") { model.send(.skipRest, sessionID: session.id) }
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityHint("End rest now")
            }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .buttonStyle(.plain).font(.subheadline.weight(.medium)).frame(minHeight: 56)
            .overlay(alignment: .bottom) {
                ProgressView(timerInterval: start...end, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .progressViewStyle(.linear).tint(.white).scaleEffect(x: 1, y: 0.5)
                    .accessibilityHidden(true)
            }
        }
    }

    /// Heart observations stay isolated from the editor and movement image.
    private struct LiftHeart: View {
        let model: TrainingModel
        var body: some View {
            if let session = model.measuredSession {
                let now = Date()
                let end = session.heart.previous?.date.addingTimeInterval(8.01)
                TimelineView(.explicit([now, end].compactMap { $0 }.filter { $0 >= now })) { tick in
                    let bpm = session.heart.fresh(at: tick.date)?.bpm
                    if let bpm {
                        Text("\(bpm) bpm").foregroundStyle(Ink.pulse)
                            .accessibilityLabel("\(bpm) beats per minute")
                    } else {
                        Text("— bpm").foregroundStyle(Ink.secondary).accessibilityLabel("Waiting for WHOOP")
                    }
                }
            }
        }
    }

    private struct LiftReadouts: View {
        let model: TrainingModel
        var body: some View {
            if let session = model.measuredSession, let strain = session.heart.meter?.strain {
                ReadingRow {
                    Reading(model.units.strain(strain), "Cardio strain", tint: Ink.accent)
                    Reading(session.heart.average.map(String.init) ?? "—", "Average BPM")
                    Reading(String(session.heart.peak), "Peak BPM")
                }.padding(.vertical, 12)
            }
        }
    }

    private struct SetCorrection: View {
        var model: TrainingModel
        @State var set: TrainingSet
        let didEdit: () -> Void
        @State private var weight = 0.0
        @State private var confirm = false
        @Environment(\.dismiss) private var dismiss
        var body: some View {
            NavigationStack {
                List {
                    HStack(spacing: 12) {
                        if let move = Movement.byID[set.exerciseID], move.name == set.exercise {
                            ExerciseImage(move: move, dimension: 68)
                        }
                        Text(set.exercise).font(.title3.weight(.medium))
                    }
                    LabeledContent("Weight (\(model.units.weightUnit))") {
                        TextField("0", value: $weight, format: .number).keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                    }
                    Stepper(value: $set.reps, in: 1...10_000) {
                        LabeledContent("Reps", value: set.reps.formatted())
                    }
                    Toggle("Warmup", isOn: $set.isWarmup)
                    NOOPChoice("RPE", selection: $set.rpe, options: [nil] + (1...10).map { Optional(Double($0)) }) {
                        $0?.formatted() ?? "Unrated"
                    }
                    TextField("Set note", text: $set.note, axis: .vertical).lineLimit(2...6)
                    Button("Delete set", role: .destructive) { confirm = true }
                }.listStyle(.plain).trainingCanvas()
                    .onAppear { weight = model.units.weight(set.weightKg) }
                    .confirmationDialog("Delete this set?", isPresented: $confirm) {
                        Button("Delete", role: .destructive) {
                            model.changeSession { $0.edit(set.id, replacing: nil, focus: false) }
                            didEdit()
                            dismiss()
                        }
                    }
                    .navigationTitle("Edit set")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }.plainChrome()
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") {
                                set.weightKg = model.units.kilograms(weight)
                                model.changeSession { $0.edit(set.id, replacing: set, focus: false) }
                                didEdit()
                                dismiss()
                            }.disabled(!(0...10_000).contains(weight))
                        }.plainChrome()
                    }
            }.tint(Ink.accent).preferredColorScheme(.dark)
        }
    }
#endif
