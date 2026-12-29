#if os(iOS)
import SwiftUI
import NOOPLogic

struct MonthlyRuns: View {
    let model: TrainingModel
    let rows: [TrainingSummary]
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        ScrollView {
            let columns = Array(repeating: GridItem(.flexible(), spacing: 16), count: type >= .xxLarge ? 1 : 2)
            LazyVGrid(columns: columns, alignment: .leading, spacing: 24) {
                ForEach(rows) { row in
                    Button {
                        Task { await model.openDetail(row.id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 7) {
                            RunSketch(model: model, row: row)
                            Text(row.start, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                                .font(.subheadline).foregroundStyle(Ink.secondary)
                            if row.meters >= 10 {
                                Text("\(model.units.distance(row.meters)) \(model.units.distanceUnit)")
                                    .font(.title2.monospacedDigit())
                                Text("\(model.units.pace(meters: row.meters, seconds: row.seconds)) /\(model.units.distanceUnit) · \(Units.clock(row.seconds))")
                                    .font(.footnote.monospacedDigit()).foregroundStyle(Ink.secondary)
                            } else { Text(Units.clock(row.seconds)).font(.title2.monospacedDigit()) }
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("highlights.run")
                }
            }.padding(16)
        }.trainingCanvas().navigationTitle("Runs").navigationBarTitleDisplayMode(.inline)
    }
}

private struct RunSketch: View {
    let model: TrainingModel
    let row: TrainingSummary
    @State private var trace: WorkoutOutline?
    @State private var loaded = false

    var body: some View {
        ZStack {
            NOOPInk.panel
            if let trace {
                OutlineDrawing(trace: trace, weight: 2.6).padding(12).privacySensitive()
            } else if loaded {
                VStack(spacing: 8) {
                    SportArtwork(sport: "Running", dimension: 40)
                    Text("No route").font(.caption).foregroundStyle(Ink.secondary)
                }
            } else { ProgressView() }
        }.frame(height: 134).clipShape(.rect(cornerRadius: 9))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(trace != nil ? "Route available" : loaded ? "No route" : "Loading route")
            .task(id: model.historyRevision, priority: .utility) {
                let outline = await model.outline(for: row.id)
                if !Task.isCancelled { trace = outline; loaded = true }
            }
    }
}

struct PersonalRecords: View {
    let model: TrainingModel
    @State private var bests: TrainingBests?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if let bests {
                    if bests.longest == nil && bests.weights.isEmpty {
                        Text("Record an outdoor run with distance or a weighted working set to see your first personal record.")
                            .foregroundStyle(Ink.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    if let run = bests.longest {
                        SectionLead(title: "Outdoor running")
                        record(run.id, date: run.start, name: "Longest run",
                               value: "\(model.units.distance(run.meters)) \(model.units.distanceUnit)")
                        if let fast = bests.fastest {
                            record(fast.id, date: fast.start, name: "Fastest average pace",
                                   value: "\(model.units.pace(meters: fast.meters, seconds: fast.seconds)) /\(model.units.distanceUnit)")
                        }
                        Text("Pace compares complete runs of at least 1 \(model.units.distanceUnit).")
                            .font(.footnote).foregroundStyle(Ink.secondary)
                    }
                    if !bests.weights.isEmpty {
                        SectionLead(title: "Heaviest working sets")
                        Text("The first time you lifted your best weight for each exercise. Warm-ups excluded.")
                            .font(.footnote).foregroundStyle(Ink.secondary)
                        ForEach(bests.weights) { mark in
                            let move = mark.performance
                            record(mark.workout, date: mark.date, name: move.name,
                                   value: "\(model.units.load(move.weightKg)) \(model.units.weightUnit) × \(move.reps)")
                        }
                    }
                } else { ProgressView("Checking workouts…") }
            }.padding(16)
        }.trainingCanvas().navigationTitle("Personal records").navigationBarTitleDisplayMode(.inline)
            .task(id: model.historyRevision) {
                let loaded = try? await TrainingBests.load(model.index, units: model.units)
                if !Task.isCancelled { bests = loaded }
            }
    }

    @ViewBuilder private func record(_ id: UUID, date: Date, name: String, value: String) -> some View {
        Button {
            Task { await model.openDetail(id) }
        } label: {
            HStack(spacing: 12) {
                ReadingRow {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(name).font(.body.weight(.medium))
                        Text(date, format: .dateTime.month(.abbreviated).day().year()).font(.footnote)
                            .foregroundStyle(Ink.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    Text(value).font(.body.monospacedDigit())
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.secondary)
            }.frame(minHeight: 55).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityIdentifier("records.open")
        Divider()
    }
}
#endif
