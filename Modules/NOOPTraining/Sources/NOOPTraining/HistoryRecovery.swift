import Foundation
import NOOPMetrics

/// Read the same observations as Workout Detail, only while reviewing a small page.
/// No post-workout readings are inferred from summaries or the decimated workout graph.
struct HistoryRecovery {
    struct Entry: Identifiable {
        let id: UUID
        let title: String
        let start: Date
        let pulse: PulseRecovery
    }

    struct Page: Equatable {
        static let size = 12
        let source: UUID
        let maximumHR: Int
        let workouts: ArraySlice<TrainingSummary>

        init(_ matches: ArraySlice<TrainingSummary>, offset: Int, source: UUID, maximumHR: Int) {
            self.source = source
            self.maximumHR = maximumHR
            workouts = matches.dropFirst(max(0, offset)).prefix(Self.size)
        }
    }

    let page: Page
    private(set) var entries = [Entry]()
    private(set) var unavailable = 0

    @MainActor static func load(_ page: Page, model: TrainingModel) async throws -> Self {
        var result = Self(page: page)
        func check() throws {
            try Task.checkCancellation()
            guard model.configurationID == page.source, model.maximumHR == page.maximumHR else {
                throw CancellationError()
            }
        }
        for summary in page.workouts {
            try check()
            do {
                let record = try await model.record(summary.id)
                try check()
                guard record.reviewedLegacyWorkout != true, record.start == summary.start, record.end == summary.end,
                      let pulse = try await model.analysis(for: record)?.recovery else { continue }
                result.entries.append(Entry(id: record.id, title: summary.title, start: record.start, pulse: pulse))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                result.unavailable += 1
            }
        }
        try check()
        return result
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct HistoryRecoveryView: View {
        let model: TrainingModel
        let workouts: ArraySlice<TrainingSummary>
        @State private var offset = 0
        @State private var result: HistoryRecovery?

        var body: some View {
            let page = HistoryRecovery.Page(workouts, offset: offset, source: model.configurationID, maximumHR: model.maximumHR)
            let size = HistoryRecovery.Page.size
            List {
                Section {
                    Text("BPM drop from the peak in the final 30 seconds. Negative values mean heart rate rose. Includes matching workouts from the last 90 days.")
                        .font(.footnote).foregroundStyle(Ink.secondary)
                    if workouts.count > size {
                        HStack {
                            Button("Newer") { offset -= size }.frame(minWidth: 44, minHeight: 44).disabled(offset == 0)
                            Spacer()
                            Text("\(offset + 1)–\(offset + page.workouts.count) of \(workouts.count)")
                                .font(.footnote).monospacedDigit().foregroundStyle(Ink.secondary)
                            Spacer()
                            Button("Older") { offset += size }.frame(minWidth: 44, minHeight: 44)
                                .disabled(offset + size >= workouts.count)
                        }
                        .buttonStyle(.borderless).font(.subheadline)
                    }
                    if let result, result.page == page {
                        ForEach(result.entries) { row in
                            Button { Task { await model.openDetail(row.id) } } label: {
                                reading(row)
                            }.buttonStyle(.plain)
                        }
                        if result.unavailable > 0 {
                            Text("Some workouts couldn’t be read. Pull down to retry.")
                                .font(.footnote).foregroundStyle(Ink.secondary)
                        }
                        if result.entries.isEmpty && result.unavailable == 0 {
                            Text("No recovery measurements for these workouts. Readings during and after the session are needed.")
                                .font(.subheadline).foregroundStyle(Ink.secondary)
                        }
                    } else {
                        ProgressView("Checking recovery readings…").frame(maxWidth: .infinity).padding(.vertical, 16)
                    }
                }.listRowBackground(Ink.canvas)
            }
            .listStyle(.plain).trainingCanvas()
            .navigationTitle("Heart rate recovery").navigationBarTitleDisplayMode(.inline)
            .onChange(of: workouts.count) { _, count in
                if offset >= count { offset = 0 }
            }
            .task(id: page) { await load(page) }
            .noopRefresh(active: !model.isPresented, busy: model.busy || result?.page != page) { await load(page) }
        }

        private func load(_ page: HistoryRecovery.Page) async {
            guard let values = try? await HistoryRecovery.load(page, model: model), !Task.isCancelled,
                  page == HistoryRecovery.Page(workouts, offset: offset, source: model.configurationID, maximumHR: model.maximumHR)
            else { return }
            result = values
        }

        private func reading(_ entry: HistoryRecovery.Entry) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(entry.title).font(.body.weight(.medium))
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                ReadingRow(spacing: 4) {
                    Text(entry.start, format: .dateTime.month(.abbreviated).day().hour().minute())
                    Spacer(minLength: 0)
                    Text("From \(drop(entry.pulse.endHR)) BPM")
                }.font(.caption).foregroundStyle(Ink.secondary)
                ReadingRow {
                    Reading(drop(entry.pulse.after1Minute), "1 min")
                    Reading(drop(entry.pulse.after2Minutes), "2 min")
                    Reading(drop(entry.pulse.after5Minutes), "5 min")
                }
            }
            .padding(.vertical, 6).contentShape(.rect)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Open workout")
        }

        private func drop(_ value: Double?) -> String {
            value?.formatted(.number.precision(.fractionLength(0))) ?? "—"
        }
    }
#endif
