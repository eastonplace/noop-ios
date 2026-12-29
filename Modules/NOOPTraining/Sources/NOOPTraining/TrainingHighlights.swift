#if os(iOS)
import SwiftUI
import NOOPLogic
import UniformTypeIdentifiers

struct TrainingHighlights: View {
    let model: TrainingModel
    @State var month: Date
    @Environment(\.calendar) private var calendar
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let data = TrainingMonth(model.index, month: month, calendar: calendar)
        let snapshot = MonthSnapshot(data, units: model.units)
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 0) {
                    Text(data.start, format: .dateTime.month(.wide).year())
                        .font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    monthButton(-1, disabled: (model.index.summaries.last?.start ?? month) >= data.start)
                    monthButton(1, disabled: calendar.isDate(month, equalTo: .now, toGranularity: .month))
                }
                if data.sessions.isEmpty {
                    Text("No workouts logged this month.").foregroundStyle(Ink.secondary).padding(.vertical, 24)
                } else {
                    TrainingSection {
                        MonthPlot(data: data, snapshot: snapshot, model: model).id(data.start)
                    }
                    TrainingSection {
                        Text("Time by activity").font(.headline.weight(.medium)).accessibilityAddTraits(.isHeader)
                        ForEach(data.sports) { sport in
                            if sport.id == "run" {
                                NavigationLink {
                                    MonthlyRuns(model: model, rows: data.runs).plainBackButton()
                                } label: { activity(sport, total: data.seconds, action: true) }
                                    .buttonStyle(.plain).accessibilityIdentifier("highlights.runs")
                            } else { activity(sport, total: data.seconds) }
                        }
                    }
                }
                NavigationLink {
                    PersonalRecords(model: model).plainBackButton()
                } label: {
                    HStack(spacing: 14) {
                        Image(systemName: "medal").font(.title2).frame(width: 32)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Personal records").font(.body.weight(.medium))
                            Text("Running and strength · All time").font(.footnote).foregroundStyle(Ink.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(Ink.secondary).font(.caption)
                    }.frame(minHeight: 54).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("highlights.records")
            }.padding(.horizontal, 16).padding(.bottom, 30)
        }.trainingCanvas().navigationTitle("Highlights").navigationBarTitleDisplayMode(.inline)
            .accessibilityIdentifier("highlights.screen")
            .toolbar {
                if !data.sessions.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        ShareLink(item: snapshot, preview: SharePreview("Training month")) {
                            Label("Share month", systemImage: "square.and.arrow.up").labelStyle(.iconOnly)
                        }.accessibilityIdentifier("highlights.share")
                    }.plainChrome()
                }
            }
    }

    private func monthButton(_ step: Int, disabled: Bool) -> some View {
        Button {
            let start = calendar.dateInterval(of: .month, for: month)?.start ?? month
            if let next = calendar.date(byAdding: .month, value: step, to: start) { month = next }
        } label: {
            Image(systemName: step > 0 ? "chevron.right" : "chevron.left")
                .font(.subheadline.weight(.medium)).frame(width: 44, height: 44).contentShape(Rectangle())
        }.disabled(disabled).accessibilityLabel(step > 0 ? "Next month" : "Previous month")
    }

    private func activity(_ sport: TrainingMonth.Sport, total: Double, action: Bool = false) -> some View {
        HStack(spacing: 12) {
            if !type.isAccessibilitySize { SportArtwork(sport: sport.name, dimension: 32) }
            VStack(alignment: .leading, spacing: 7) {
                ReadingRow {
                    Text(sport.name).font(.body.weight(.medium))
                    Text("× \(sport.count)").foregroundStyle(Ink.secondary).font(.footnote)
                    Spacer(minLength: 4)
                    Text(TrainingMonth.duration(sport.seconds)).font(.subheadline.monospacedDigit())
                }
                GeometryReader { box in
                    Rectangle().fill(NOOPInk.track)
                    Rectangle().fill(Color.white)
                        .frame(width: box.size.width * sport.seconds / max(1, total))
                }.frame(height: 4).accessibilityHidden(true)
            }
            Image(systemName: "chevron.right").foregroundStyle(Ink.secondary).font(.caption)
                .opacity(action ? 1 : 0).accessibilityHidden(true)
        }
        .frame(minHeight: 48).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint(action ? "See this month’s runs and routes" : "")
    }
}

private struct MonthPlot: View {
    let data: TrainingMonth
    let snapshot: MonthSnapshot
    let model: TrainingModel
    @Environment(\.calendar) private var calendar
    @State private var cursor: Int?

    var body: some View {
        MonthNumbers(snapshot: snapshot)
        let selected = cursor.flatMap { data.days.indices.contains($0) ? data.days[$0] : nil }
        HStack {
            if let selected {
                Text(selected.id, format: .dateTime.weekday(.abbreviated).month(.abbreviated).day())
                Spacer()
                Text(selected.count == 0 ? "No workouts" : TrainingMonth.duration(selected.seconds))
            } else {
                Text("Active time by day")
                Spacer()
                Text("Tap a day").foregroundStyle(Ink.secondary)
            }
        }.font(.subheadline.monospacedDigit()).padding(.top, 5)
        GeometryReader { box in
            MonthBars(totals: snapshot.times, selected: cursor)
                .overlay {
                    ChartTouches(tap: { point in
                        let next = index(point.x, width: box.size.width)
                        cursor = cursor == next ? nil : next
                    }, scrub: { _, point in
                        cursor = index(point.x, width: box.size.width)
                    })
                }
        }.frame(height: 100).accessibilityElement(children: .ignore)
            .accessibilityLabel("Active time by day")
            .accessibilityValue(Text(verbatim: selected.map {
                $0.id.formatted(.dateTime.month(.wide).day()) + ", " +
                ($0.count == 0 ? "No workouts" : TrainingMonth.duration($0.seconds))
            } ?? "Entire month"))
            .accessibilityAdjustableAction { change in
                guard !data.days.isEmpty else { return }
                switch change {
                case .increment: cursor = min(data.days.count - 1, (cursor ?? -1) + 1)
                case .decrement: cursor = max(0, (cursor ?? data.days.count) - 1)
                @unknown default: break
                }
            }
            .accessibilityAction(named: "Show entire month") { cursor = nil }
            .accessibilityIdentifier("highlights.chart")
            .sensoryFeedback(.selection, trigger: cursor)
        GeometryReader { proxy in
            let ticks = [1, 8, 15, 22, data.days.count]
            let width = proxy.size.width
            ForEach(ticks, id: \.self) { day in
                let center = (CGFloat(day) - 0.5) / CGFloat(max(1, data.days.count)) * width
                Text(String(day)).font(.caption.monospacedDigit()).foregroundStyle(Ink.secondary)
                    .position(x: min(width - 10, max(8, center)), y: 7)
            }
        }.frame(height: 15).accessibilityHidden(true)
        if let selected {
            ForEach(data.workouts(on: selected.id, calendar: calendar)) { session in
                HistoryButton(model: model, summary: session)
            }
        }
    }

    private func index(_ x: CGFloat, width: CGFloat) -> Int {
        max(0, min(data.days.count - 1, Int(x / max(1, width) * CGFloat(data.days.count))))
    }
}

struct MonthBars: View {
    let totals: [Double]
    var selected: Int?

    var body: some View {
        Canvas { context, size in
            let width = size.width / CGFloat(max(1, totals.count))
            let peak = max(1, totals.max() ?? 0)
            for (i, total) in totals.enumerated() {
                let middle = (CGFloat(i) + 0.5) * width
                let height = max(total == 0 ? 2 : 5, size.height * total / peak)
                let rect = CGRect(x: middle - width * 0.33, y: size.height - height, width: width * 0.66, height: height)
                let ink: Color = selected == i ? NOOPInk.strain : total == 0 ? NOOPInk.track
                    : selected == nil ? .white : NOOPInk.comparison
                if selected == i {
                    context.fill(Path(CGRect(x: middle - 0.5, y: 0, width: 1, height: size.height)),
                                 with: .color(ink.opacity(0.7)))
                }
                context.fill(Path(rect), with: .color(ink))
            }
        }
    }
}

struct MonthNumbers: View {
    let snapshot: MonthSnapshot
    @Environment(\.dynamicTypeSize) private var type
    @ScaledMetric(relativeTo: .largeTitle) private var number: CGFloat = 46

    var body: some View {
        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
                                      : AnyLayout(HStackLayout(alignment: .bottom, spacing: 15))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.duration).font(.system(size: number)).tracking(-1).lineLimit(1).minimumScaleFactor(0.58)
                Text("Active time").font(.caption).foregroundStyle(Ink.secondary)
            }.frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
            ReadingRow(spacing: 22) {
                WorkoutNumber(snapshot.workouts.formatted(), "Workouts")
                WorkoutNumber(snapshot.activeDays.formatted(), "Active days")
            }
        }
        if snapshot.distance != nil || snapshot.volume != nil {
            ReadingRow(spacing: 18) {
                if let distance = snapshot.distance { Text(distance) }
                if let volume = snapshot.volume { Text(volume) }
            }.font(.subheadline.monospacedDigit()).foregroundStyle(Ink.secondary)
        }
    }
}
#endif
