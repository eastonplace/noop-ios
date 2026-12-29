#if os(iOS)
import SwiftUI
import NOOPLogic
import NOOPPipeline

struct SportRecoveryView: View {
    let session: SourceSession
    let data: InsightSnapshot
    let units: DisplayUnits
    @State private var result: SportRecovery?
    @State private var failed = false
    @State private var retry = 0

    var body: some View {
        DetailPage(title: "Recovery by sport") {
            if let result {
                if let start = result.start {
                    Text("\(start, format: .dateTime.month().day().year()) – \(result.end, format: .dateTime.month().day().year())")
                        .note()
                }
                if result.groups.isEmpty {
                    Text("No earlier workouts in this period").figure()
                    Text("Record a workout and sync the following morning. This view uses up to 90 days ending on the selected date and respects your baseline reset.").note()
                } else {
                    Text("Next-day Recovery").figure()
                    Text("Each day counts once, even with two workouts. Averages need four scored mornings.").note()
                    ForEach(result.groups) { sport in
                        NavigationLink {
                            SportDays(sport: sport, reference: result.referenceMean, clock: data.clock, units: units)
                                .plainBackButton()
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    SportArtwork(sport: sport.name, dimension: 28).accessibilityHidden(true)
                                    Text(sport.name).font(.body.weight(.medium))
                                    Spacer()
                                    if let mean = sport.mean { Text(number(mean) + "%").figure(.body) }
                                    Image(systemName: "chevron.right").font(.caption.weight(.medium))
                                        .foregroundStyle(Ink.muted).accessibilityHidden(true)
                                }
                                Text("\(sport.pairs.count) of \(sport.days) workout days paired").note()
                                if let mean = sport.mean {
                                    ProgressView(value: mean, total: 100).tint(NOOPInk.recovery(mean))
                                        .padding(.vertical, 4).accessibilityHidden(true)
                                }
                                if let mean = sport.mean, let reference = result.referenceMean {
                                    Text(number(mean - reference, signed: true) + " pts vs. comparison days").note()
                                }
                            }.panel().contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    VStack(spacing: 9) {
                        Reading("Comparison days · \(result.reference.count)",
                                result.referenceMean.map { number($0) + "%" } ?? "Need 4 days")
                        if let reference = result.referenceMean {
                            ProgressView(value: reference, total: 100).tint(Ink.muted).accessibilityHidden(true)
                        }
                    }
                    Text("Comparison days need a Recovery score and a full week of history. They exclude days with a logged workout and the seven days after it. These patterns don’t establish cause.").note()
                }
            } else if failed {
                Text("Couldn’t read the complete workout period.").note()
                Button("Try again") { retry += 1 }.frame(minHeight: 44)
            } else {
                ProgressView("Reading workout days")
            }
        }
        .task(id: retry) {
            guard result == nil else { return }
            failed = false
            do {
                let loaded = try await SportRecovery.load(session: session, data: data)
                if !Task.isCancelled { result = loaded }
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct SportDays: View {
    let sport: SportRecovery.Sport
    let reference: Double?
    let clock: DayClock
    let units: DisplayUnits

    var body: some View {
        DetailPage(title: sport.name) {
            Text("\(sport.pairs.count) of \(sport.days) workout days paired").note()
            if let mean = sport.mean {
                Reading("Next-day Recovery", number(mean) + "%")
                if let reference { Reading("Comparison days", number(reference) + "%") }
            }
            Text(units.strain100 ? "By daily Strain · 0–100" : "By daily Strain · 0–21").font(.body.weight(.medium))
            if sport.pairs.count < SportRecovery.minimum * 2 {
                Text("Comparing higher and lower Strain needs at least eight paired days with saved Strain.").note()
            } else if let split = sport.intensity(clock: clock) {
                Reading("Median Strain", units.value(split.median, .strain, units: true))
                group("Below median · \(split.belowCount) days", mean: split.belowMean)
                group("At or above · \(split.upperCount) days", mean: split.upperMean)
                Text("Average next-day Recovery grouped by the whole day’s Strain, including activity outside workouts.").note()
            } else {
                Text("To compare next-day averages, both scores need to vary, with at least four days on each side of the Strain split.").note()
            }
            if !sport.pairs.isEmpty { Text("Paired days").font(.body.weight(.medium)) }
            Text("Workouts are grouped by local start date. Overnight workouts and days without a next-day score are left unpaired.").note()
            LazyVStack(spacing: 0) {
                ForEach(sport.pairs.reversed()) { pair in
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(pair.id, format: .dateTime.month(.abbreviated).day().year()) · \(pair.sources)")
                            .font(.subheadline.weight(.medium))
                        Reading("Daily Strain", units.value(pair.strain, .strain, units: true))
                        Reading("Recovery · " + pair.nextDay.formatted(.dateTime.month(.abbreviated).day()),
                                units.value(pair.recovery, .recovery, units: true))
                    }.panel()
                }
            }
        }
    }

    private func group(_ label: String, mean: Double) -> some View {
        VStack(spacing: 8) {
            Reading(label, number(mean) + "%")
            ProgressView(value: mean, total: 100).tint(NOOPInk.recovery(mean)).accessibilityHidden(true)
        }
    }
}
#endif
