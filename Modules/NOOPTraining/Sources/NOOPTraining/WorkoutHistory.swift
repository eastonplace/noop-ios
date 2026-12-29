#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import NOOPMetrics
    import UniformTypeIdentifiers

    struct WorkoutReview: View {
        let model: TrainingModel
        @State private var title = ""
        @State private var notes = ""
        @State private var effort: Int?
        @State private var discard = false
        @State private var initial = false
        @Environment(\.locale) private var locale
        @State private var selectedZone: Int?
        @State private var distance = ""
        @State private var metric: Bool?
        var body: some View {
            if let current = model.session {
                let run = current.sport == "Running" && !current.isLift
                let useMetric = metric ?? model.units.metric
                let hasInput = current.acceptsTreadmillDistance && !distance.isEmpty
                let reading = hasInput ? TreadmillDistance(distance, metric: useMetric, locale: locale) : nil
                let invalid = hasInput && reading == nil
                ScrollView {
                    VStack(spacing: 18) {
                        TrainingSection {
                            if current.ending { Kicker("Ready to save") }
                            if current.interruptedReview == true, !current.ending {
                                Text("Interrupted workout").font(.body.weight(.medium))
                                Text(
                                    "Paused at \(current.stoppedAt.formatted(date:.abbreviated,time:.shortened)). Review the recorded time and sets, or go back to resume."
                                )
                                .font(.subheadline).foregroundStyle(Ink.secondary)
                            }
                            HStack(spacing: 10) {
                                TextField("Workout title", text: $title, axis: .vertical)
                                    .font(.title.weight(.medium)).lineLimit(1...4)
                                SportArtwork(sport: current.isLift ? "Lift" : current.sport, dimension: 54,
                                             routine: current.routine?.name)
                            }
                            ReadingRow {
                                Reading(Units.clock(current.activeSeconds), "Active time")
                                if current.isLift {
                                    Reading("\(current.sets.count)", "Sets")
                                    Reading(
                                        model.units.load(current.sets.reduce(0) { $0 + $1.volumeKg }),
                                        "Volume · \(model.units.weightUnit)")
                                } else if run {
                                    let meters = current.track.meters
                                    if meters >= 10 {
                                        Reading(model.units.distance(meters), "Distance · \(model.units.distanceUnit)")
                                        Reading(model.units.pace(meters: meters, seconds: current.activeSeconds),
                                                "Avg pace /\(model.units.distanceUnit)")
                                            .accessibilityIdentifier("train.review.pace")
                                    } else if meters > 0 {
                                        Reading("\(meters.rounded().formatted()) m", "Distance")
                                    }
                                } else {
                                    if let average = current.heart.average { Reading("\(average)", "Average BPM") }
                                    if current.track.meters > 0 {
                                        Reading(model.units.distance(current.track.meters), model.units.distanceUnit)
                                    }
                                }
                            }
                            if run && current.track.meters == 0 {
                                Text(current.gps ? "No GPS distance recorded." : "GPS was off for this run.")
                                    .font(.footnote).foregroundStyle(Ink.secondary)
                                    .accessibilityIdentifier("train.review.noDistance")
                            }
                        }
                        if current.acceptsTreadmillDistance {
                            TrainingSection {
                                Kicker("Treadmill distance")
                                HStack {
                                    TextField("Optional", text: $distance)
                                        .keyboardType(.decimalPad).font(.title2.monospacedDigit())
                                        .accessibilityLabel(useMetric ? "Treadmill distance in kilometers" : "Treadmill distance in miles")
                                        .accessibilityIdentifier("train.review.treadmillDistance")
                                    ChoiceRow("Distance unit", options: [false, true], selection: Binding(
                                        get: { useMetric }, set: { metric = $0 }
                                    )) { $0 ? "km" : "mi" }
                                    .frame(maxWidth: 128)
                                    .accessibilityIdentifier("train.review.treadmillUnit")
                                }
                                if invalid {
                                    Text("Check the distance and unit, or leave it blank.")
                                        .font(.footnote).foregroundStyle(Ink.secondary)
                                }
                            }
                        }
                        if !current.heart.graph.isEmpty {
                            TrainingSection {
                                if run {
                                    HeartHeading(average: current.heart.average, peak: current.heart.peak)
                                    PulseTrace(samples: current.heart.graph, highlight: selectedZone,
                                               maximum: current.maxHR, start: current.start, end: current.stoppedAt)
                                    WorkoutZoneDistribution(times: current.heart.zoneTimes, maximum: current.maxHR,
                                                            active: current.activeSeconds, selection: $selectedZone,
                                                            compact: true)
                                } else {
                                    Kicker("Heart rate")
                                    PulseTrace(samples: current.heart.graph)
                                }
                            }
                        }
                        TrainingSection {
                            EffortScale(value: $effort)
                            Divider()
                            VStack(alignment: .leading, spacing: 7) {
                                Kicker("Notes")
                                TextField("How did it feel?", text: $notes,
                                          prompt: Text("How did it feel?").foregroundColor(Ink.secondary), axis: .vertical)
                                    .lineLimit(2...6)
                            }
                        }
                        if current.isLift { SetList(sets: current.sets, units: model.units) }
                        if !current.ending {
                            Button("Discard workout", role: .destructive) { discard = true }
                                .frame(minHeight: 44)
                        } else if !model.busy {
                            Text(
                                "This session is waiting to finish saving. Retry to keep the same workout and avoid duplicate entries."
                            )
                            .font(.footnote).foregroundStyle(Ink.secondary)
                        }
                    }
                    .disabled(model.busy || current.ending).padding(16)
                }
                .onAppear {
                    if !initial {
                        metric = model.units.metric
                        title = current.title
                        notes = current.note
                        effort = current.effort
                        initial = true
                    }
                }
                .scrollDismissesKeyboard(.immediately)
                .navigationTitle("Finish workout")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        if current.ending {
                            Button("Minimize") { model.minimize() }.disabled(model.busy)
                        } else {
                            Button("Back") { model.returnToLive() }
                        }
                    }.plainChrome()
                }
                .safeAreaInset(edge: .bottom) {
                    VStack {
                        if current.isLift && current.sets.isEmpty {
                            Text("Log a set before saving, or discard this workout.").font(.footnote).foregroundStyle(
                                Ink.secondary)
                        }
                        Button {
                            let token = current.controlToken(at: .now)
                            Task {
                                await model.finish(title: title, note: notes, effort: effort,
                                                   treadmill: reading, reviewToken: token)
                            }
                        } label: {
                            if model.busy {
                                ProgressView().tint(Ink.canvas)
                            } else {
                                Text(current.ending ? "Retry save" : "Save workout")
                            }
                        }.buttonStyle(ActionStyle())
                            .disabled(
                                model.busy || invalid || (current.isLift && current.sets.isEmpty) || current.activeSeconds <= 0
                            )
                            .accessibilityIdentifier("train.review.save")
                    }.padding(16).background(Ink.canvas)
                }
                .confirmationDialog(
                    "Discard this workout? The session and its route will be removed.", isPresented: $discard,
                    titleVisibility: .visible
                ) {
                    Button("Discard", role: .destructive) { Task { await model.discard() } }
                }
            }
        }
    }

    /// One continuous target. Tap any division to rate the workout. VoiceOver
    /// can step through the same scale from Unrated to 10 and back.
    private struct EffortScale: View {
        @Binding var value: Int?
        @Environment(\.dynamicTypeSize) private var type
        @Environment(\.layoutDirection) private var direction

        private var reading: String { value.map { "\($0) / 10" } ?? "Unrated" }

        var body: some View {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Text("Effort")
                    Text(reading).font(.subheadline.monospacedDigit()).foregroundStyle(Ink.secondary)
                    Spacer(minLength: 0)
                    if value != nil {
                        Button("Clear") { value = nil }
                            .font(.subheadline).frame(minWidth: 44, minHeight: 44)
                            .accessibilityLabel("Clear effort")
                            .accessibilityIdentifier("train.review.clearEffort")
                    }
                }.frame(minHeight: 44)
                GeometryReader { space in
                    HStack(spacing: 4) {
                        ForEach(1...10, id: \.self) { level in
                            VStack(spacing: 5) {
                                RoundedRectangle(cornerRadius: 1.5)
                                    .fill(level <= (value ?? 0) ? Color.white : Color(white: 0.32))
                                    .frame(height: level == value ? 7 : 4)
                                    .frame(height: 7)
                                Text(verbatim: "\(level)").font(.caption.monospacedDigit())
                                    .foregroundStyle(level == value ? .white : Ink.secondary)
                                    .opacity(!type.isAccessibilitySize || [1, 5, 10].contains(level) ? 1 : 0)
                                    .lineLimit(1).minimumScaleFactor(0.75)
                            }.frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .contentShape(.rect)
                    .onTapGesture { point in
                        let x = direction == .rightToLeft ? space.size.width - point.x : point.x
                        value = min(10, max(1, 1 + Int(x * 10 / max(1, space.size.width))))
                    }
                }
                .frame(height: type.isAccessibilitySize ? 64 : 44)
                .sensoryFeedback(.selection, trigger: value)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Effort")
                .accessibilityValue(reading)
                .accessibilityAdjustableAction { change in
                    switch change {
                    case .increment: value = min(10, (value ?? 0) + 1)
                    case .decrement: value = (value ?? 0) > 1 ? (value ?? 0) - 1 : nil
                    @unknown default: break
                    }
                }
                .accessibilityIdentifier("train.review.effort")
            }
        }
    }

    private struct SetList: View {
        let sets: [TrainingSet]
        let units: Units
        var initiallyExpanded = true
        @State private var toggled = Set<UUID>()

        var body: some View {
            let grouped = Dictionary(grouping: sets, by: \.exerciseID)
            let order = sets.filter { grouped[$0.exerciseID]?.first?.id == $0.id }
            ForEach(order) { first in
                let id = first.exerciseID
                if let entries = grouped[id] {
                    // One row already conveys the whole exercise, including
                    // any corrected reps. Only summarize longer groups.
                    let expanded = (initiallyExpanded || entries.count == 1) != toggled.contains(id)
                    TrainingSection {
                        Button {
                            if !toggled.insert(id).inserted { toggled.remove(id) }
                        } label: {
                            HStack(spacing: 12) {
                                if let move = Movement.byID[id], move.name == first.exercise {
                                    ExerciseImage(move: move)
                                }
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(first.exercise).font(.body.weight(.medium))
                                    if !expanded {
                                        let best = entries.filter { !$0.isWarmup }.map(\.weightKg).max()
                                        let total = entries.count == 1 ? "1 set" : "\(entries.count) sets"
                                        let top = best.flatMap { $0 > 0 ? " · Up to \(units.load($0)) \(units.weightUnit)" : nil }
                                        Text(total + (top ?? "")).font(.footnote).foregroundStyle(Ink.secondary)
                                    }
                                }
                                Spacer(minLength: 2)
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .font(.footnote.weight(.medium)).foregroundStyle(Ink.secondary)
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityValue(expanded ? "Expanded" : "Collapsed")
                            .accessibilityIdentifier("workout.sets.exercise")
                        if expanded {
                            ForEach(LiftEntry.numbered(entries), id: \.set.id) { entry in
                                let item = entry.set
                                ReadingRow {
                                    Text(entry.label).foregroundStyle(Ink.secondary)
                                    Spacer()
                                    Text("\(units.load(item.weightKg)) \(units.weightUnit) × \(item.reps)")
                                        .monospacedDigit()
                                    if let rpe = item.rpe {
                                        Text("RPE \(rpe.formatted())").foregroundStyle(.secondary).font(.footnote)
                                    }
                                }
                                if !item.note.isEmpty { Text(item.note).font(.footnote).foregroundStyle(Ink.secondary) }
                            }
                        }
                    }
                }
            }
        }
    }

    struct WorkoutReceipt: View {
        let model: TrainingModel
        var record: TrainingRecord
        @State private var selection: Int?
        var body: some View {
            ScrollView {
                VStack(spacing: 0) {
                    if record.isOutdoorRun {
                        RunHeader(record: record, units: model.units).padding(.vertical, 16)
                        if record.averageBPM != nil || record.maxBPM != nil || record.strain != nil {
                            ReadingRow {
                                if let avg = record.averageBPM {
                                    Reading("\(avg)", "Average BPM").accessibilityIdentifier("train.receipt.average")
                                }
                                if let peak = record.maxBPM { Reading("\(peak)", "Peak BPM") }
                                if let strain = record.strain {
                                    Reading(model.units.strain(strain), "Strain", tint: Ink.zones[2])
                                }
                            }.padding(.bottom, 16)
                        }
                        if let times = record.measuredZoneTimes {
                            Divider()
                            WorkoutZoneDistribution(times: times, maximum: record.zoneMaximumBPM,
                                                    active: record.seconds, selection: $selection)
                                .padding(.vertical, 16)
                        }
                    } else {
                        ReceiptCard(record: record, units: model.units, showExercises: !record.isLift)
                        if record.isLift {
                            Divider()
                            LiftOverview(sets: record.sets).padding(.top, 16)
                        }
                    }
                    Divider()
                    Button { model.showDetail(record) } label: {
                        HStack {
                            Text("View workout details").font(.body.weight(.medium))
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.medium)).foregroundStyle(Ink.secondary)
                        }.frame(minHeight: 54).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityIdentifier("train.receipt.detail")
                    Divider()
                }.padding(.horizontal, 16)
            }
            .navigationTitle("Saved")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: ReceiptImage(record: record, units: model.units), preview: SharePreview("Workout receipt")) {
                        Label("Share receipt", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                    }.accessibilityIdentifier("train.receipt.share")
                }.plainChrome()
                ToolbarItem(placement: .confirmationAction) { Button("Done") { model.minimize() } }.plainChrome()
            }
        }
    }

    /// The share sheet requests a PNG only on export. Saving a session never
    /// draws a second view hierarchy or holds a second copy of the workout image.
    struct ReceiptImage: Transferable {
        let record: TrainingRecord
        let units: Units
        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .png) { item in try await item.render() }
                .suggestedFileName { _ in "NOOP-workout.png" }
        }

        @MainActor func render() throws -> Data {
            let renderer = ImageRenderer(content:
                ReceiptCard(record: record, units: units)
                    .frame(width: 350).padding(16).background(Ink.canvas).foregroundStyle(.white)
                    .environment(\.colorScheme, .dark)
            )
            renderer.scale = 3
            guard let bytes = renderer.uiImage?.pngData() else { throw CocoaError(.fileWriteUnknown) }
            return bytes
        }
    }

    private struct ReceiptCard: View {
        let record: TrainingRecord
        let units: Units
        var showExercises = true
        @ScaledMetric(relativeTo: .largeTitle) private var headlineSize: CGFloat = 44
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Image("NOOPMark").resizable().scaledToFit().frame(width: 55, height: 27)
                        .foregroundStyle(Ink.accent).accessibilityLabel("NOOP")
                    Spacer()
                    Text(record.start.formatted(.dateTime.month(.abbreviated).day().year())).font(.subheadline)
                }.foregroundStyle(Ink.secondary)
                Divider()
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(record.title).font(.title2.weight(.medium)).lineLimit(nil)
                            .fixedSize(horizontal: false, vertical: true)
                        if record.isLift {
                            Text(units.weight(record.volumeKg), format: .number.precision(.fractionLength(0...1)))
                                .font(.system(size: headlineSize))
                            Kicker("Lifted · \(units.weightUnit)")
                        } else if record.meters > 0 {
                            Text("\(units.distance(record.meters)) \(units.distanceUnit)")
                                .font(.system(size: headlineSize))
                        } else {
                            Text(Units.clock(record.seconds)).font(.system(size: headlineSize))
                            Kicker("Active time")
                        }
                    }
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if !type.isAccessibilitySize {
                        SportArtwork(sport: record.isLift ? "Lift" : record.sport, dimension: 72,
                                     routine: record.isLift ? record.title : nil)
                    }
                }
                if record.isLift || record.meters > 0 || record.averageBPM != nil || record.strain != nil {
                    Divider()
                    ReadingRow {
                        if record.isLift || record.meters > 0 { Reading(Units.clock(record.seconds), "Active time") }
                        if record.isOutdoorRun, record.meters >= 10 {
                            Reading(units.pace(meters: record.meters, seconds: record.seconds), "Pace /\(units.distanceUnit)")
                        }
                        if record.isLift {
                            Reading("\(record.sets.count)", "Sets")
                        } else if let average = record.averageBPM {
                            Reading("\(average)", "Avg BPM")
                        }
                        if let strain = record.strain {
                            Reading(units.strain(strain), "Strain", tint: Ink.zones[2])
                        }
                    }
                }
                if showExercises && record.isLift && !record.sets.isEmpty {
                    Divider()
                    let groups = Dictionary(grouping: record.sets, by: \.exerciseID)
                    ForEach(
                        groups.values.sorted { ($0.first?.exercise ?? "") < ($1.first?.exercise ?? "") }.prefix(8),
                        id: \.first?.exerciseID
                    ) { sets in
                        if let first = sets.first {
                            HStack(spacing: 10) {
                                Text(first.exercise).lineLimit(2)
                                Spacer(minLength: 0)
                                Text(sets.count == 1 ? "1 set" : "\(sets.count) sets")
                                    .foregroundStyle(Ink.secondary)
                            }.font(.subheadline)
                        }
                    }
                    if groups.count > 8 { Text("+ \(groups.count-8) more").font(.caption) }
                }
            }
            .padding(.vertical, 20)
        }
    }

    struct WorkoutDetail: View {
        @Bindable var model: TrainingModel
        let record: TrainingRecord
        @State private var confirmingRemoval = false
        @State private var linkedHeart: WorkoutHeartDetails?
        @State private var didCheckHeart = false
        @State private var exportableRouteID: UUID?
        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if record.isOutdoorRun {
                        TrainingSection { RunHeader(record: record, units: model.units) }
                    } else {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(record.title).font(.title.weight(.medium))
                                Text(record.start, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                                    .font(.subheadline).foregroundStyle(Ink.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            SportArtwork(sport: record.isLift ? "Lift" : record.sport, dimension: 76,
                                         routine: record.isLift ? record.title : nil)
                        }
                        TrainingSection {
                            WorkoutStats(record: record, units: model.units)
                            if let effort = record.effort { LabeledContent("Effort", value: "\(effort) / 10") }
                            if !record.note.isEmpty {
                                Divider()
                                Text(record.note).foregroundStyle(Ink.secondary)
                            }
                        }
                        if record.isLift { LiftOverview(sets: record.sets) }
                        if !record.route.isEmpty {
                            TrainingSection {
                                Kicker("Route")
                                WorkoutRouteMap(record: record, units: model.units)
                            }
                        }
                    }
                    WorkoutHeartSummary(record: record, linked: linkedHeart, checked: didCheckHeart)
                    if record.isOutdoorRun {
                        if record.strain != nil || record.energyKcal != nil || record.effort != nil || !record.note.isEmpty {
                            TrainingSection {
                                if record.strain != nil || record.energyKcal != nil || record.effort != nil {
                                    ReadingRow {
                                        if let strain = record.strain {
                                            Reading(model.units.strain(strain), "Strain", tint: Ink.zones[2])
                                        }
                                        if let kcal = record.energyKcal {
                                            Reading(kcal.formatted(.number.precision(.fractionLength(0))), "Calories")
                                        }
                                        if let effort = record.effort { Reading("\(effort) / 10", "Effort") }
                                    }
                                }
                                if !record.note.isEmpty { Text(record.note).foregroundStyle(Ink.secondary) }
                            }
                        }
                    }
                    if let recovery = linkedHeart?.recovery {
                        TrainingSection {
                            Kicker("Heart rate recovery")
                            ReadingRow {
                                Reading(drop(recovery.after1Minute), "1 minute", tint: Ink.accent)
                                Reading(drop(recovery.after2Minutes), "2 minutes", tint: Ink.accent)
                                Reading(drop(recovery.after5Minutes), "5 minutes", tint: Ink.accent)
                            }
                            Text(
                                "Drop from \(drop(recovery.endHR)) BPM, the peak in the final 30 seconds. Negative values indicate a rise."
                            )
                            .font(.footnote).foregroundStyle(Ink.secondary)
                        }
                    }
                    WorkoutComparisonPanel(model: model, record: record)
                    if let interval = record.interval {
                        TrainingSection {
                            Kicker("Interval plan")
                            IntervalTimeline(plan: interval)
                            Text(
                                "\(interval.rounds) × \(Units.clock(Double(interval.work))) work · \(Units.clock(Double(interval.recovery))) recovery"
                            )
                        }
                    }
                    if !record.laps.isEmpty { TrainingSection { LapRows(laps: record.laps) } }
                    if exportableRouteID == record.id { RouteExportRow(record: record) }
                    if model.canCorrect(record) {
                        HStack {
                            Kicker("Exercises")
                            Spacer()
                            Button("Edit sets") { model.editingLift = true }
                                .font(.subheadline.weight(.medium)).frame(minHeight: 44)
                                .accessibilityIdentifier("train.correction.open")
                        }
                    }
                    SetList(sets: record.sets, units: model.units, initiallyExpanded: false)
                    if model.canRemove(record.id) {
                        Button("Delete workout", role: .destructive) { confirmingRemoval = true }
                            .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44)
                            .confirmationDialog(
                                "Delete this workout from NOOP?", isPresented: $confirmingRemoval,
                                titleVisibility: .visible
                            ) {
                                Button("Delete workout", role: .destructive) {
                                    Task { await model.removeWorkout(record.id) }
                                }
                            } message: {
                                Text(
                                    "This removes the workout, its route and linked completion from NOOP. Copies in Apple Health and other apps remain."
                                )
                            }
                    }
                }.padding(16)
            }
            .disabled(model.busy)
            .navigationTitle(record.isOutdoorRun ? "Outdoor run" : "Workout")
            .accessibilityIdentifier("train.workout.detail")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    ShareLink(item: ReceiptImage(record: record, units: model.units), preview: SharePreview("Workout receipt")) {
                        Label("Share receipt", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                    }.accessibilityIdentifier("workout.detail.share")
                }.plainChrome()
            }
            .accessibilityHidden(model.editingLift)
            .allowsHitTesting(!model.editingLift)
            .sheet(isPresented: $model.editingLift) {
                LiftCorrectionView(
                    model: model,
                    draft: LiftCorrection(record, source: model.configurationID, units: model.units))
            }
            .task(id: record.id) {
                linkedHeart = nil
                didCheckHeart = false
                await refreshRecovery()
            }
            .task(id: record.id) {
                exportableRouteID = nil
                guard record.route.count >= 2,
                      (try? await TrainingRouteExport.hasRoute(in: record)) == true,
                      !Task.isCancelled else { return }
                exportableRouteID = record.id
            }
            .noopRefresh(active: !model.editingLift && !confirmingRemoval, busy: model.busy || !didCheckHeart) {
                await refreshRecovery()
            }
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { model.minimize() }.disabled(model.editingLift) }.plainChrome() }
        }

        private func refreshRecovery() async {
            do {
                let value = try await model.heartDetails(for: record)
                guard !Task.isCancelled else { return }
                linkedHeart = value
            } catch { /* Stored measurements remain available offline. */ }
            if !Task.isCancelled { didCheckHeart = true }
        }

        private func drop(_ value: Double?) -> String {
            value?.formatted(.number.precision(.fractionLength(0))) ?? "—"
        }
    }

    private struct WorkoutStats: View {
        let record: TrainingRecord
        let units: Units
        @Environment(\.dynamicTypeSize) private var type
        @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 43

        var body: some View {
            let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                         : AnyLayout(HStackLayout(alignment: .bottom, spacing: 10))
            layout {
                if record.isLift, record.volumeKg > 0 {
                    figure(units.weight(record.volumeKg).formatted(.number.precision(.fractionLength(0...1))),
                           "Volume · \(units.weightUnit)")
                    ReadingRow(spacing: 24) {
                        WorkoutNumber(Units.clock(record.seconds), "Active time")
                        WorkoutNumber(Set(record.sets.map(\.exerciseID)).count.formatted(), "Exercises")
                    }
                } else if !record.isLift, record.meters >= 10 {
                    figure(units.distance(record.meters), "Distance · \(units.distanceUnit)")
                    ReadingRow(spacing: 24) {
                        WorkoutNumber(units.pace(meters: record.meters, seconds: record.seconds), "Avg pace /\(units.distanceUnit)")
                        WorkoutNumber(Units.clock(record.seconds), "Active time")
                    }
                } else {
                    figure(Units.clock(record.seconds), "Active time")
                    if record.isLift { WorkoutNumber(Set(record.sets.map(\.exerciseID)).count.formatted(), "Exercises") }
                    else { ReadingRow(spacing: 24) { effort } }
                }
            }
            if record.isLift && record.meters > 0 {
                ReadingRow {
                    WorkoutNumber(units.distance(record.meters), "Distance · \(units.distanceUnit)")
                    WorkoutNumber(units.pace(meters: record.meters, seconds: record.seconds), "Avg pace /\(units.distanceUnit)")
                }
            }
            if (record.isLift || record.meters >= 10) && (record.strain != nil || record.energyKcal != nil) {
                HStack(spacing: 18) {
                    if let strain = record.strain {
                        Text("\(units.strain(strain)) strain").foregroundStyle(NOOPInk.strain)
                    }
                    if let kcal = record.energyKcal {
                        Text("\(kcal.formatted(.number.precision(.fractionLength(0)))) kcal").foregroundStyle(Ink.secondary)
                    }
                }.font(.subheadline.monospacedDigit())
            }
        }

        private func figure(_ value: String, _ caption: String) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(value).font(.system(size: size)).monospacedDigit().tracking(-1)
                    .lineLimit(1).minimumScaleFactor(0.56)
                Text(caption).font(.caption).foregroundStyle(Ink.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }

        @ViewBuilder private var effort: some View {
            if let strain = record.strain { WorkoutNumber(units.strain(strain), "Strain").foregroundStyle(NOOPInk.strain) }
            if let energy = record.energyKcal {
                WorkoutNumber(energy.formatted(.number.precision(.fractionLength(0))), "Calories")
            }
        }
    }

    private struct WorkoutHeartSummary: View {
        let record: TrainingRecord
        let linked: WorkoutHeartDetails?
        let checked: Bool
        @State private var selectedZone: Int?

        var body: some View {
            let samples = record.heartRate.isEmpty ? (linked?.heartRate ?? []) : record.heartRate
            let average = record.averageBPM ?? linked?.averageBPM
            let peak = record.maxBPM ?? linked?.maxBPM
            let times = record.measuredZoneTimes ?? linked?.zoneTimes
            let maximum = record.zoneMaximumBPM ?? linked?.maximumBPM
            if record.isOutdoorRun || average != nil || peak != nil || !samples.isEmpty || times != nil || record.importedZones != nil {
                TrainingSection {
                    HeartHeading(average: average, peak: peak)
                    if !samples.isEmpty {
                        PulseTrace(samples: samples, highlight: selectedZone, maximum: maximum,
                                   start: record.start, end: record.end)
                    }
                    if let split = record.importedZones {
                        ImportedZones(split: split)
                    } else if let times {
                        WorkoutZoneDistribution(times: times, maximum: maximum, active: record.seconds,
                                                selection: $selectedZone, estimated: linked?.estimated == true)
                        if linked?.estimated == true, let maximum {
                            Text("Zones estimated using your current maximum of \(maximum) bpm.")
                                .font(.footnote).foregroundStyle(Ink.secondary)
                        }
                    } else if record.isOutdoorRun && checked {
                        Text(samples.isEmpty && average == nil && peak == nil
                            ? "No heart rate was recorded for this run."
                            : "There aren’t enough timed readings to calculate time in zones.")
                            .font(.footnote).foregroundStyle(Ink.secondary)
                            .accessibilityIdentifier("workout.zones.unavailable")
                    }
                }
            }
        }
    }

    private struct HeartHeading: View {
        var average: Int?
        var peak: Int?
        @Environment(\.dynamicTypeSize) private var type

        var body: some View {
            let layout = type >= .xxLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 12))
            layout {
                Text("Heart rate").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                if type < .xxLarge { Spacer(minLength: 0) }
                if let average { heartValue(average, name: "avg") }
                if let peak { heartValue(peak, name: "peak") }
            }
        }

        private func heartValue(_ value: Int, name: String) -> some View {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("\(value)").font(.body.weight(.medium).monospacedDigit())
                Text(name).font(.footnote).foregroundStyle(Ink.secondary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(name == "avg" ? "Average" : "Peak") \(value) beats per minute")
        }
    }

    private struct ImportedZones: View {
        let split: ImportedZoneSplit
        var body: some View {
            Kicker("WHOOP export · share of workout")
            ForEach(split.percentages.indices.reversed(), id: \.self) { index in
                HStack {
                    Text("Zone \(index + 1)")
                    Spacer()
                    if let percentage = split.percentages[index] {
                        Text(percentage.formatted() + "%")
                        if let seconds = split.estimate(zone: index + 1) {
                            Text("≈ \(Units.clock(seconds.rounded()))").foregroundStyle(Ink.secondary)
                                .accessibilityLabel("Estimated \(Int(seconds.rounded())) seconds")
                        }
                    } else { Text("Not reported").foregroundStyle(Ink.secondary) }
                }.font(.subheadline).monospacedDigit().accessibilityElement(children: .combine)
            }
            if split.duration != nil {
                Text("Times are estimated from the exported percentages.").font(.footnote).foregroundStyle(Ink.secondary)
            }
        }
    }

    private struct RouteExportRow: View {
        var record: TrainingRecord
        @State private var chosen: TrainingRouteExport.Format?
        @State private var file: RouteFile?
        @State private var failure: String?
        var body: some View {
            TrainingSection {
                Text("Files include exact locations, times and any matching heart rate readings.")
                    .font(.caption).foregroundStyle(Ink.secondary)
                HStack {
                    NOOPMenu("Export route") {
                        ForEach(TrainingRouteExport.Format.allCases, id: \.self) { format in
                            NOOPOption(format.rawValue.uppercased()) { chosen = format }
                        }
                    } label: {
                        Text("Export route").frame(minHeight: 44)
                    }.disabled(chosen != nil).accessibilityIdentifier("workout.route.export")
                    Spacer()
                    if chosen != nil { ProgressView() }
                    if let file {
                        ShareLink(item: file, preview: SharePreview(file.name)) {
                            Label("Share " + file.format.rawValue.uppercased(), systemImage: "square.and.arrow.up")
                        }
                    }
                }
                if let failure { Text(failure).foregroundStyle(Ink.pulse) }
            }
            .task(id: chosen) {
                guard let format = chosen else { return }
                failure = nil
                file = nil
                do {
                    let result = try await RouteFile.build(record, format: format)
                    try Task.checkCancellation()
                    file = result
                } catch { if !Task.isCancelled { failure = error.localizedDescription } }
                chosen = nil
            }
        }
    }

    private struct RouteFile: Transferable {
        let format: TrainingRouteExport.Format
        let bytes: Data
        var name: String { "NOOP-route." + format.rawValue }

        static func build(_ record: TrainingRecord, format: TrainingRouteExport.Format) async throws -> Self {
            Self(format: format, bytes: try TrainingRouteExport.data(for: record, format: format))
        }

        static var transferRepresentation: some TransferRepresentation {
            DataRepresentation(exportedContentType: .data) { file in file.bytes }
                .suggestedFileName { file in file.name }
        }
    }

#endif
