#if os(iOS)
import Charts
import SwiftUI
import NOOPLogic

struct BreathHistory: View {
    let model: BreathSession
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        List {
            if !model.records.isEmpty {
                let seconds = model.records.reduce(0) { $0 + $1.seconds }
                VStack(alignment: .leading, spacing: 6) {
                    Text(Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated)))
                        .font(.largeTitle).monospacedDigit()
                    Text("Active time across \(model.records.count) loaded sessions")
                        .font(.subheadline).foregroundStyle(.secondary)
                }.padding(.vertical, 10).listRowBackground(Color.black)
            }
            ForEach(model.records) { record in
                NavigationLink {
                    ScrollView { BreathAnalysisView(record: record) }
                        .background(Color.black.ignoresSafeArea())
                        .navigationTitle(record.title)
                        .navigationBarTitleDisplayMode(.inline).plainBackButton()
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                            : AnyLayout(HStackLayout(spacing: 10))
                        layout {
                            Text(record.title).font(.body.weight(.medium))
                            if type < .xxLarge { Spacer() }
                            Text(durationString(record.seconds)).monospacedDigit().layoutPriority(1)
                        }
                        Text(record.start, format: Date.FormatStyle(date: .abbreviated, time: .shortened))
                            .font(.subheadline).foregroundStyle(.secondary)
                        if let pace = record.calibration?.pace {
                            Text("\(pace.formatted()) breaths/min saved").font(.caption)
                        } else if record.endedEarly {
                            Text("Ended early").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }.listRowBackground(Color.black)
            }
            if model.canLoad { Button("Show older sessions") { Task { await model.load(more: true) } } }
        }
        .listStyle(.plain).scrollContentBackground(.hidden).background(Color.black)
        .overlay {
            if model.records.isEmpty {
                VStack(spacing: 8) {
                    Text("No sessions yet").font(.title3.weight(.medium))
                    Text(model.error ?? "Your completed sessions will appear here.").foregroundStyle(.secondary)
                }.multilineTextAlignment(.center).padding()
            }
        }
    }
}

struct BreathAnalysisView: View {
    let record: BreathRecord
    @Environment(\.dynamicTypeSize) private var type
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text(record.title).font(.title2.weight(.medium))
                Text(record.start, format: Date.FormatStyle(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                if record.endedEarly {
                    Text("Ended early").font(.caption).foregroundStyle(.secondary)
                }
            }
            let layout = type >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading))
                : AnyLayout(HStackLayout(spacing: 16))
            layout {
                stat("Active time", durationString(record.seconds))
                if record.breaths > 0 { stat("Paced breaths", record.breaths.formatted()) }
            }.breathPanel()
            VStack(spacing: 12) {
                if let evidence = record.evidence {
                    if evidence.windows > 1 {
                        LabeledContent("Active segments", value: evidence.windows.formatted())
                    }
                    if let low = evidence.heartLow, let high = evidence.heartHigh {
                        LabeledContent("Heart rate range", value: "\(low.rounded().formatted())–\(high.rounded().formatted()) bpm")
                    }
                    LabeledContent("Beat intervals", value: evidence.intervals.formatted())
                }
                if let value = record.rmssd {
                    LabeledContent("HRV · RMSSD", value: "\(value.rounded().formatted()) ms")
                } else if record.evidence != nil {
                    Text("HRV needs at least 20 usable intervals and adjacent beats.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let value = record.delta {
                    LabeledContent("First to last reading", value: String(format: "%+d bpm", value))
                }
            }
            .monospacedDigit()
            .breathPanel()
            if !record.curve.isEmpty { resonance }
            if record.heart.count >= 2 {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Heart rate · bpm").font(.subheadline.weight(.medium))
                    Chart(record.heart, id: \.at) { item in
                        PointMark(x: .value("Time", item.at), y: .value("BPM", item.value))
                            .symbolSize(11)
                            .foregroundStyle(Color(red: 1, green: 0.14, blue: 0.26))
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 166)
                    if let count = record.evidence?.heartCount, count > record.heart.count {
                        Text("Showing \(record.heart.count) of \(count) readings. The range includes them all.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .breathPanel()
            } else {
                Text("No heart rate trend was available for this session.").foregroundStyle(.secondary)
            }
        }
        .padding().background(Color.black)
    }

    private func stat(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            Text(value).font(.title.monospacedDigit())
        }.frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
    }

    private var resonance: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let winner = record.calibration {
                Text("\(winner.pace.formatted()) breaths/min")
                    .font(.title2.weight(.medium)).foregroundStyle(.white).monospacedDigit()
                Text("This pace had the largest average swing among the paces measured.")
            } else {
                Text("No new pace saved").font(.body.weight(.medium))
                Text("A full test needs steady beat intervals at three or more paces.")
            }
            if record.curve.contains(where: { $0.amplitude != nil }) {
                Text("Heart rate swing · bpm").font(.subheadline).foregroundStyle(.secondary)
                Chart(record.curve) { row in
                    if let value = row.amplitude {
                        BarMark(x: .value("Breaths per minute", row.pace.formatted()), y: .value("Heart rate swing", value))
                            .cornerRadius(2)
                            .foregroundStyle(row.pace == record.calibration?.pace ? Color.white : .breathBlue)
                    }
                }
                .chartXScale(domain: record.curve.map { $0.pace.formatted() })
                .frame(height: 150)
                Text("Breaths per minute").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("Measurement details") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Each pace starts with 30 seconds to settle. A result needs 20 usable beat intervals and three breaths with adequate coverage at that pace.")
                        .font(.footnote).foregroundStyle(.secondary)
                    ForEach(record.curve) { row in
                        Divider()
                        LabeledContent("\(row.pace.formatted()) breaths/min") {
                            if let swing = row.amplitude {
                                Text("\(swing.formatted(.number.precision(.fractionLength(1)))) bpm")
                            } else { Text("Insufficient data") }
                        }
                        Text("\(row.count) intervals · \(row.cycles) measured breaths")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.top, 10)
            }
        }
        .breathPanel()
    }
}
#endif
