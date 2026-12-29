#if os(iOS)
import SwiftUI
import NOOPLogic

/// Reads just the history index. Opening a comparison never changes the
/// selected date, fetches another route or opens another workout.
struct WorkoutComparisonPanel: View {
    let model: TrainingModel
    let record: TrainingRecord
    @State private var data: WorkoutComparison?
    @State private var expanded = false
    @State private var choosing = false
    @State private var chosen: UUID?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let data, data.current.id == record.id {
                if !data.records.isEmpty {
                    TrainingSection {
                        Label(data.records.count == 1 ? "Heaviest set yet" : "New weight records",
                              systemImage: "medal")
                            .font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                        ForEach(data.records) { move in
                            ReadingRow {
                                Text(move.name)
                                Spacer(minLength: 0)
                                Text("\(model.units.load(move.weightKg)) \(model.units.weightUnit) × \(move.reps)")
                                    .monospacedDigit()
                            }.font(.subheadline).accessibilityElement(children: .combine)
                                .accessibilityIdentifier("workout.bests")
                        }
                    }.padding(.bottom, 12)
                }
                if let previous = data.earlier.first(where: { $0.id == (chosen ?? data.suggested) }) ?? data.earlier.first {
                    TrainingSection {
                        Button { expanded.toggle() } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("Compare workouts").font(.headline.weight(.medium))
                                    if !expanded {
                                        Text("With \(previous.title), \(previous.start.formatted(.dateTime.month(.abbreviated).day().year()))")
                                            .font(.footnote).foregroundStyle(Ink.secondary)
                                    }
                                }
                                Spacer()
                                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Ink.secondary)
                            }.frame(minHeight: 48).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityIdentifier("workout.compare")
                            .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                        if expanded {
                            Button { choosing = true } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(previous.title).font(.subheadline.weight(.medium))
                                        Text(previous.start, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                                            .font(.footnote).foregroundStyle(Ink.secondary)
                                    }
                                    Spacer()
                                    if data.earlier.count > 1 {
                                        Label("Change", systemImage: "arrow.left.arrow.right")
                                            .font(.subheadline).labelStyle(.titleAndIcon)
                                    }
                                }.frame(minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(data.earlier.count == 1)
                                .accessibilityIdentifier("workout.compare.choose")
                            let comparisons = WorkoutComparison.lines(data.current, previous, units: model.units)
                            ViewThatFits(in: .horizontal) {
                                ComparisonTable(lines: comparisons).fixedSize(horizontal: true, vertical: false)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                VStack(alignment: .leading, spacing: 18) {
                                    ForEach(comparisons, id: \.name) { line in
                                        ComparisonReading(line: line)
                                    }
                                }
                            }
                        }
                    }
                    .sheet(isPresented: $choosing) {
                        NavigationStack {
                            List(data.earlier) { item in
                                Button {
                                    chosen = item.id
                                    choosing = false
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(item.title).font(.body.weight(.medium))
                                            Text(item.start, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                                                .foregroundStyle(Ink.secondary).font(.footnote)
                                            Text(item.caption(units: model.units))
                                                .foregroundStyle(Ink.secondary).font(.subheadline.monospacedDigit())
                                        }
                                        Spacer()
                                        if previous.id == item.id { Image(systemName: "checkmark") }
                                    }.frame(minHeight: 48).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("workout.compare.option")
                                    .accessibilityAddTraits(previous.id == item.id ? .isSelected : [])
                            }.listStyle(.plain)
                                .navigationTitle("Compare with")
                                .navigationBarTitleDisplayMode(.inline)
                                .toolbar {
                                    ToolbarItem(placement: .cancellationAction) {
                                        Button("Cancel") { choosing = false }
                                    }.plainChrome()
                                }
                        }.preferredColorScheme(.dark).tint(.white)
                    }
                }
            }
        }
        .task(id: record.sets) {
            let result = try? await WorkoutComparison.load(record, index: model.index)
            if !Task.isCancelled { data = result }
        }
    }
}

private struct ComparisonTable: View {
    let lines: [WorkoutComparison.Line]

    var body: some View {
        Grid(alignment: .trailing, horizontalSpacing: 17, verticalSpacing: 15) {
            GridRow {
                Text("Metric").gridColumnAlignment(.leading)
                Text("This")
                Text("Earlier")
                Text("Change")
            }.font(.caption).foregroundStyle(Ink.secondary)
            ForEach(lines, id: \.name) { row in
                GridRow {
                    Text(row.name)
                    Text(row.first).fontWeight(.medium)
                    Text(row.second).foregroundStyle(Ink.secondary)
                    Text(row.difference).foregroundStyle(row.difference == "Same" ? Ink.secondary : .white)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(row.name), this workout \(row.first), earlier \(row.second), change \(row.difference)")
                .accessibilityIdentifier("workout.compare." + row.name)
            }
        }.font(.subheadline.monospacedDigit())
    }
}

private struct ComparisonReading: View {
    let line: WorkoutComparison.Line
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(line.name).font(.subheadline.weight(.medium))
                Spacer()
                Text(line.difference).font(.subheadline.monospacedDigit()).foregroundStyle(Ink.secondary)
            }
            let stack = type.isAccessibilitySize
            ForEach(0..<2, id: \.self) { i in
                let layout = stack ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                                   : AnyLayout(HStackLayout(spacing: 10))
                layout {
                    Text(i == 0 ? "This" : "Earlier").font(.footnote)
                        .frame(minWidth: 50, alignment: .leading)
                    GeometryReader { proxy in
                        Rectangle().fill(i == 0 ? .white : NOOPInk.comparison)
                            .frame(width: proxy.size.width * (i == 0 ? line.firstWidth : line.secondWidth))
                    }.frame(height: 6)
                    Text(i == 0 ? line.first : line.second).font(.subheadline.monospacedDigit())
                        .frame(minWidth: 80, alignment: .trailing)
                }.foregroundStyle(i == 0 ? Color.white : Ink.secondary)
            }
        }.accessibilityElement(children: .ignore)
            .accessibilityLabel("\(line.name), this workout \(line.first), earlier \(line.second), change \(line.difference)")
            .accessibilityIdentifier("workout.compare." + line.name)
    }
}
#endif
