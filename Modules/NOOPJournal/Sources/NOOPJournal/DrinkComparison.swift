import Foundation
import NOOPLogic

/// Read-only injection. The Journal owns neither a Health permission nor a Health store.
public typealias JournalDrinkTotal = (amount: Double, source: String, latest: Date, count: Int)
public typealias JournalDrinkRead = @MainActor () async throws -> JournalDrinkTotal?
public typealias JournalHealthComparison = @MainActor (Measure, Date, DayClock) -> JournalDrinkRead?

#if os(iOS)
import SwiftUI

struct DrinkComparison: View {
    let read: JournalDrinkRead
    let measure: DrinkAmount
    let clock: DayClock
    let journalTotal: Double?
    @Environment(\.scenePhase) private var phase
    @State private var request: UUID?
    @State private var result: JournalDrinkTotal?
    @State private var message: String?

    var body: some View {
        Section {
            if let result {
                VStack(alignment: .leading, spacing: 9) {
                    if let journalTotal {
                        LabeledContent("Journal", value: measure.display(journalTotal) + " " + measure.unit)
                    }
                    LabeledContent("Apple Health", value: measure.display(result.amount) + " " + measure.unit)
                    Text(result.source).font(.footnote).foregroundStyle(Ink.muted)
                }
                .monospacedDigit().padding(.vertical, 6).privacySensitive()
                LabeledContent {
                    Text(result.latest, style: .time).environment(\.timeZone, clock.calendar.timeZone)
                } label: {
                    Text(result.count == 1 ? "Logged" : "Latest of \(result.count)")
                }.font(.footnote).foregroundStyle(.secondary)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            Button {
                result = nil
                message = nil
                request = UUID()
            } label: {
                HStack {
                    Text(result == nil ? "Compare with Apple Health" : "Check again")
                    if request != nil { Spacer(); ProgressView() }
                }
            }
            .disabled(request != nil || phase != .active)
            .accessibilityIdentifier("journal.drink.compare")
        } footer: {
            if result != nil {
                Text("Largest total from one source when checked. It stays separate from your log.")
            }
        }
        .listRowBackground(Ink.canvas)
        .task(id: request) {
            guard let id = request, phase == .active else { return }
            defer { if request == id { request = nil } }
            do {
                let value = try await read()
                guard !Task.isCancelled, request == id, phase == .active else { return }
                result = value
                if value == nil { message = "No readings available. Apple Health may have no entries or access may be off." }
            } catch {
                guard !Task.isCancelled, request == id else { return }
                message = "Couldn’t read Apple Health. Check access and try again."
            }
        }
        .onChange(of: phase) { _, phase in
            if phase != .active { request = nil; result = nil; message = nil }
        }
    }
}
#endif
