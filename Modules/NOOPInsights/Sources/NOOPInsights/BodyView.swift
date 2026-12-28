#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPPipeline
import NOOPStorage

struct BodyView: View {
    let data: InsightSnapshot
    let session: SourceSession
    let units: DisplayUnits
    let profile: Personalization?
    let publish: @MainActor (InsightSnapshot) -> Void
    @State private var field = Attribute.weight
    @State private var editing = false
    @State private var refreshed: InsightSnapshot?

    var body: some View {
        let snapshot = refreshed ?? data
        let recent = snapshot.days.filter { !$0.body.empty }
        DetailPage(title: "Body measurements") {
            VStack(alignment: .leading, spacing: 15) {
                Text(data.current.date.formatted(date: .complete, time: .omitted)).note()
                ForEach(Attribute.allCases) { item in
                    if let quantity = snapshot.current.body[item] {
                        Reading(item.rawValue, number(item.converted(quantity, units: units)) + " " + item.unit(units))
                    }
                }
                if snapshot.current.body.empty {
                    Text("No measurements for this day").font(.body.weight(.medium))
                } else if snapshot.current.body.weight != nil && snapshot.selectedLog.weight == nil {
                    Text("Synced weight can reflect the latest available value from an earlier day.").note()
                }
                Button {
                    editing = true
                } label: {
                    Text(snapshot.selectedLog.empty ? "Add measurements" : "Edit measurements")
                        .font(.body.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
                }
                .disabled(data.current.date > Date())
            }
            .panel()
            if !recent.isEmpty {
                HistoryChoices(values: Attribute.allCases, selection: $field, label: { $0.rawValue })
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Measurement")
                .onAppear {
                    if !recent.contains(where: { $0.body[field] != nil }) {
                        field = Attribute.allCases.first { item in recent.contains { $0.body[item] != nil } } ?? .weight
                    }
                }
                TrendPanel(field.rawValue, unit: field.unit(units), color: Ink.blue, days: snapshot.days) { day in
                    day.body[field].map { field.converted($0, units: units) }
                }
            }
            if !editing, session.store.legacyUpgrade != nil, session.store.restoredLibraryID == nil {
                EarlierMeasurements(session: session, day: snapshot.current.id, units: units)
                    .id(snapshot.current.id)
            }
            if let profile, profile.weight != nil || profile.waist != nil {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Profile values").font(.subheadline.weight(.medium))
                    if let weight = profile.weight { Reading("Weight", units.value(weight, .weight, units: true)) }
                    if let waist = profile.waist { Reading("Waist", number(Attribute.waist.converted(waist, units: units)) + " " + Attribute.waist.unit(units)) }
                }
                .panel()
            }
            Text("Entries here stay with this WHOOP. They take priority over synced values for the selected date. Profile and past scores stay unchanged.").note()
        }
        .sheet(isPresented: $editing) {
            NavigationStack {
                EditBody(original: snapshot.selectedLog, session: session, day: snapshot.current.id, units: units) {
                    let updated = try await InsightReader.load(session, through: data.current.date, clock: data.clock,
                                                               reset: data.baselineStart)
                    refreshed = updated
                    publish(updated)
                }
            }
            .preferredColorScheme(.dark)
            .tint(Color.white)
        }
    }
}

private struct EarlierMeasurements: View {
    let session: SourceSession
    let day: String
    let units: DisplayUnits
    @Environment(\.scenePhase) private var phase
    @State private var eligible = false
    @State private var requested = false
    @State private var result: BodyReview?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if eligible {
                Text("Saved in NOOP 2.0.4").font(.body.weight(.medium))
                Text("Review Apple Health measurements already saved for \(day). This won’t open Health, copy values or change sharing. Manual entries take priority.").note()
                if requested && phase == .active {
                    if let result {
                        if result.previous.empty { Text("No saved measurements for this day.").note() }
                        ForEach(Attribute.allCases) { item in
                            if let reading = result.reading(item) {
                                let label = item.rawValue + (reading.manual ? " · manual" : " · 2.0.4")
                                let value = number(item.converted(reading.value, units: units))
                                Reading(label, value + (item.unit(units).isEmpty ? "" : " " + item.unit(units)))
                            }
                        }
                    } else if failed {
                        Text("Couldn’t verify these measurements. Reopen the original WHOOP history.").note()
                    } else { ProgressView() }
                }
                Button(requested ? "Hide measurements" : "Review saved measurements") {
                    result = nil
                    failed = false
                    requested.toggle()
                }
                .accessibilityIdentifier("body.reviewLegacy")
                .frame(minHeight: 44)
            }
        }
        .task(id: requested) {
            if !requested {
                eligible = (try? await session.store.canReviewLegacyBody(for: session.token)) == true
                return
            }
            do {
                let review = try await BodyReview.load(session, day: day, requested: requested)
                guard !Task.isCancelled, requested, phase == .active else { return }
                result = review
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onChange(of: phase) { if phase != .active { clear() } }
        .onDisappear { clear() }
    }

    private func clear() {
        requested = false
        result = nil
        failed = false
    }
}

private struct EditBody: View {
    let original: BodyLog
    let session: SourceSession
    let day: String
    let units: DisplayUnits
    let didSave: @MainActor () async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: [Attribute: String] = [:]
    @State private var working = false
    @State private var confirm = false
    @State private var problem: String?

    var body: some View {
        List {
            Section {
                ForEach(Attribute.allCases) { item in
                    LabeledContent(item.rawValue) {
                        TextField(item.unit(units), text: Binding(get: { text(item) }, set: { draft[item] = $0 }))
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel(item.rawValue + " " + item.unit(units))
                    }
                }
            } header: { Text(day).font(.subheadline.weight(.medium)).textCase(nil) }
            .listRowBackground(Ink.background)
            Text("Enter only measured values. Clearing an entry reveals any saved source value underneath.")
                .note().listRowBackground(Ink.background)
            if let problem { Text(problem).foregroundStyle(.orange).listRowBackground(Ink.background) }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 51)
        .disabled(working)
        .scrollContentBackground(.hidden).background(Color.black)
        .navigationTitle("Measurements")
        .navigationBarTitleDisplayMode(.inline)
        .interactiveDismissDisabled(working)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(working) }
            .plainChrome()
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    if Attribute.allCases.allSatisfy({ text($0).isEmpty }) { confirm = true }
                    else { submit() }
                }
                .disabled(working || draft.isEmpty)
            }
            .plainChrome()
        }
        .confirmationDialog("Clear manual measurements for this date?", isPresented: $confirm) {
            Button("Clear entries", role: .destructive) { submit() }
        }
    }

    private func text(_ item: Attribute) -> String {
        draft[item] ?? original[item].map { number(item.converted($0, units: units)) } ?? ""
    }

    private func submit() {
        var next = original
        for (item, input) in draft {
            let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { next[item] = nil; continue }
            guard let value = try? Double(text, format: .number, lenient: false),
                  item.range.contains(item.canonical(value, units: units)) else {
                problem = "Check \(item.rawValue.lowercased()) and its units."
                return
            }
            next[item] = item.canonical(value, units: units)
        }
        working = true
        Task {
            defer { working = false }
            do {
                try await next.save(session, day: day, replacing: original)
                try await didSave()
                dismiss()
            } catch StorageError.concurrentChange {
                problem = "These measurements changed. Reopen the page to edit them."
            } catch {
                problem = "Check your measurements and the active WHOOP, then reopen this page."
            }
        }
    }
}
#endif
