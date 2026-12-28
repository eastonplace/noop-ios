#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import NOOPPipeline

    struct ImpactView: View {
        let session: SourceSession
        let clock: DayClock
        let date: Date
        let questions: [Question]
        @State private var result: JournalInsights?
        @State private var error: String?
        @State private var measure = Measure.recovery
        @State private var selection = UUID()

        var body: some View {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ChoiceRow("Next morning", options: [.recovery, .hrv, .sleep], selection: $measure) { $0.label }
                    Text(
                        "Next-morning averages over 90 days through \(date.formatted(date: .abbreviated, time: .omitted)). Only saved answers with matching scores count."
                    )
                    .font(.subheadline).foregroundStyle(Ink.muted)
                    if let error {
                        Text(error)
                        Button("Try again") {
                            self.error = nil
                            selection = UUID()
                        }
                    } else if let result {
                        let rows = result.comparisons[measure] ?? []
                        if rows.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("More check-ins needed").font(.title3.weight(.medium))
                                Text("Log at least five Yes and five No days on the same question with a matching \(measure.label) score.")
                                    .foregroundStyle(Ink.muted)
                            }.journalSection()
                        } else {
                            let upper = rows.reduce(measure == .hrv ? 1.0 : 100.0) {
                                max($0, $1.meanNo, $1.meanYes)
                            }
                            ForEach(rows) { row in
                                VStack(alignment: .leading, spacing: 14) {
                                    Text(row.question.title).font(.body.weight(.medium))
                                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                                        Text(
                                            row.difference.formatted(
                                                .number.precision(.fractionLength(1)).sign(strategy: .always()))
                                        )
                                        .font(.title).monospacedDigit()
                                        .foregroundStyle(
                                            row.difference > 0 ? Ink.accent : Ink.muted
                                        )
                                        Text(measure == .hrv ? "ms with this habit" : "points with this habit")
                                            .font(.subheadline).foregroundStyle(Ink.muted)
                                    }
                                    bar("Yes", row.meanYes, row.yes, upper, Ink.accent)
                                    bar("No", row.meanNo, row.no, upper, Ink.muted)
                                    if let effect = row.standardizedDifference, let p = row.approximateP {
                                        Text(
                                            "Cohen’s d \(effect.formatted(.number.precision(.fractionLength(2))))  ·  Approx. p \(p.formatted(.number.precision(.fractionLength(3))))"
                                        )
                                        .font(.caption).foregroundStyle(Ink.muted)
                                    }
                                }.journalSection()
                            }
                            Text(
                                "These comparisons show associations. Other habits may explain the difference. Estimates use a normal approximation and don’t adjust for multiple comparisons."
                            )
                            .font(.caption).foregroundStyle(Ink.muted)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(32)
                    }
                }.padding(16)
            }
            .journalForm().navigationTitle("Behavior insights")
            .task(id: selection) {
                do {
                    result = try await JournalInsights.load(
                        session: session, clock: clock, end: date, questions: questions)
                } catch { if !Task.isCancelled { self.error = Ink.failure(error) } }
            }
        }

        private func bar(_ name: String, _ value: Double, _ count: Int, _ upper: Double, _ color: Color) -> some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(name)
                    Text("\(count) days").foregroundStyle(Ink.muted)
                    Spacer()
                    Text(value.formatted(.number.precision(.fractionLength(1)))).monospacedDigit()
                }
                GeometryReader { proxy in
                    Ink.rule.overlay(alignment: .leading) {
                        color.frame(width: proxy.size.width * max(0, min(1, value / upper)))
                    }
                }.frame(height: 4).accessibilityHidden(true)
            }.font(.subheadline).accessibilityElement(children: .combine)
        }
    }
#endif
