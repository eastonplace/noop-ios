#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct DrinksView: View {
        let kind: Intake
        let date: Date
        let clock: DayClock
        let book: JournalBook
        let units: DisplayUnits
        let apply: (DrinkLog) -> Void
        let initial: DrinkLog
        let comparison: JournalDrinkRead?
        @State private var editor: DrinkEditor
        @State private var quantity = ""
        @State private var editing: UUID?
        @State private var time: Date
        @State private var preserved: Double?
        @FocusState private var entering: Bool
        @Environment(\.locale) private var locale
        @Environment(\.dismiss) private var dismiss

        init(
            kind: Intake, date: Date, clock: DayClock, book: JournalBook, units: DisplayUnits, initial: DrinkLog,
            comparison: JournalDrinkRead? = nil, apply: @escaping (DrinkLog) -> Void
        ) {
            self.kind = kind
            self.date = date
            self.clock = clock
            self.book = book
            self.units = units
            self.apply = apply
            self.initial = initial
            self.comparison = comparison
            _editor = State(initialValue: DrinkEditor(initial))
            _time = State(initialValue: clock.start(of: .now) == date ? .now : clock.occurrence(720, on: date) ?? date)
        }

        private var log: DrinkLog { editor.log }
        private var measure: DrinkAmount { DrinkAmount(kind: kind, units: units, locale: locale) }
        private var latest: Date { min(Date.now, clock.shifted(date, by: 1).addingTimeInterval(-1)) }
        private var amount: Double? { measure.parse(quantity, preserving: preserved) }
        private var valid: Bool { amount != nil || (kind == .coffee && quantity.trimmed.isEmpty) }
        private var editingEntry: Bool { editing != nil || !quantity.trimmed.isEmpty }
        private var action: String {
            if editing != nil { return "Update entry" }
            return kind == .coffee && quantity.trimmed.isEmpty ? "Log time only" : "Add entry"
        }

        private func reset() {
            editing = nil
            entering = false
            quantity = ""
            preserved = nil
            time = clock.start(of: .now) == date ? .now : clock.occurrence(720, on: date) ?? date
        }

        private func logAmount(_ value: Double?) {
            let row = Drink(id: editing ?? UUID(), at: time, amount: value)
            guard editor.save(row, kind: kind, replacing: editing != nil, date: date, clock: clock, now: Date()) else {
                return
            }
            reset()
        }

        var body: some View {
            NavigationStack {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day())
                                .font(.subheadline).foregroundStyle(Ink.muted)
                            Text(log.total.map { measure.display($0) + " " + measure.unit } ?? "—")
                                .font(.largeTitle).monospacedDigit()
                                .accessibilityLabel("Total " + (log.total.map { measure.display($0) + " " + measure.unit } ?? "Unavailable"))
                            if log.rows.count > 1 && !log.needsReview {
                                DrinkTimeline(rows: log.rows, date: date, clock: clock)
                            }
                        }.padding(.vertical, 8)
                        if kind == .coffee { caffeineSummary }
                        if editor.previous != nil {
                            Button("Undo last change", systemImage: "arrow.uturn.backward") {
                                editor.undo()
                                reset()
                            }.disabled(editingEntry).accessibilityIdentifier("journal.drink.revert")
                        }
                    } footer: {
                        if kind == .coffee {
                            Text("Estimate based on a 5.5-hour half-life. Unknown doses are excluded. Individual responses vary.")
                        }
                    }.listRowBackground(Ink.canvas)
                    if log.needsReview {
                        reconciliation
                    } else {
                        entryForm
                    }
                    if !log.rows.isEmpty { history }
                    if let comparison {
                        DrinkComparison(read: comparison, measure: measure, clock: clock,
                                        journalTotal: log.needsReview ? nil : log.total)
                    }
                }.journalForm().navigationTitle(kind.title)
                    .interactiveDismissDisabled(initial != log || editingEntry)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { dismiss() }
                        }.plainChrome()
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Apply") {
                                apply(log)
                                dismiss()
                            }.disabled(editingEntry || log.needsReview || initial == log).fontWeight(.medium)
                        }.plainChrome()
                        ToolbarItem(placement: .keyboard) {
                            HStack {
                                Button(action) { logAmount(amount) }.disabled(!valid).fontWeight(.medium)
                                Spacer()
                                Button("Done") { entering = false }.fontWeight(.medium)
                            }
                        }.plainChrome()
                    }
            }.environment(\.timeZone, clock.calendar.timeZone)
        }

        private var reconciliation: some View {
            Section {
                Text("Saved total differs from the itemized list (\(measure.display(log.sum ?? 0)) \(measure.unit)). Choose which to keep before editing.")
                Button("Keep saved total as one entry") { editor.reconcile(usingTotal: true, at: time) }
                Button("Use itemized list") { editor.reconcile(usingTotal: false, at: time) }
            } header: {
                Text("Review imported hydration").font(.subheadline.weight(.medium)).textCase(nil)
            }.listRowBackground(Ink.canvas)
        }

        private var entryForm: some View {
            Section {
                DatePicker("Time", selection: $time, in: date...latest, displayedComponents: .hourAndMinute)
                if kind == .coffee && clock.start(of: .now) == date {
                    JournalRow {
                        ForEach(0...3, id: \.self) { hours in
                            if let at = DrinkEditor.recentTime(hoursAgo: hours, date: date, clock: clock, now: .now) {
                                Button { time = at } label: {
                                    Text(hours == 0 ? "Now" : "\(hours)h ago").font(.subheadline.weight(.medium))
                                        .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
                HStack {
                    TextField(kind == .water ? "Amount" : "Amount (optional)", text: Binding(
                        get: { quantity }, set: { quantity = $0; preserved = nil }))
                        .keyboardType(.decimalPad).focused($entering)
                        .accessibilityIdentifier("journal.drink.amount")
                    Text(measure.unit).foregroundStyle(Ink.muted)
                }
                JournalRow {
                    ForEach(measure.presets, id: \.self) { value in
                        Button {
                            if editingEntry {
                                preserved = value
                                quantity = measure.display(value)
                            } else {
                                logAmount(value)
                            }
                        } label: {
                            Text((editingEntry ? "" : "+ ") + measure.display(value) + " " + measure.unit)
                                .font(.subheadline.weight(.medium)).monospacedDigit()
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Button(action) { logAmount(amount) }.disabled(!valid).fontWeight(.medium)
                    .accessibilityIdentifier("journal.drink.commit")
                if editingEntry { Button("Cancel edit") { reset() }.foregroundStyle(Ink.muted) }
            } header: {
                Text(editing == nil ? "New entry" : "Edit entry").font(.subheadline.weight(.medium)).textCase(nil)
            } footer: {
                Text("Apply changes, then save the day. To change quick amounts, use the sliders beside Habits.")
            }.listRowBackground(Ink.canvas)
        }

        private var history: some View {
            Section {
                ForEach(log.rows.reversed()) { drink in
                    Button {
                        editing = drink.id
                        quantity = drink.amount.map(measure.display) ?? ""
                        preserved = drink.amount
                        time = min(latest, max(date, drink.at))
                    } label: {
                        HStack {
                            Text(drink.at, style: .time)
                            Spacer()
                            Text(drink.amount.map { measure.display($0) + " " + measure.unit } ?? "Time only")
                        }.frame(minHeight: 44).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint("Edit entry").disabled(log.needsReview || editingEntry)
                        .swipeActions(allowsFullSwipe: false) {
                            if !log.needsReview && !editingEntry {
                                Button("Delete", role: .destructive) { editor.remove(drink.id) }
                            }
                        }
                }
            } header: {
                Text(date.formatted(date: .long, time: .omitted)).font(.subheadline.weight(.medium)).textCase(nil)
            } footer: {
                Text("Tap an entry to edit it or swipe to remove.")
            }.listRowBackground(Ink.canvas)
        }

        @ViewBuilder private var caffeineSummary: some View {
            let known = log.rows.compactMap { $0.remaining(at: .now) }
            if !known.isEmpty && clock.start(of: .now) == date {
                LabeledContent(
                    "From today’s doses now",
                    value: "\(known.reduce(0, +).formatted(.number.precision(.fractionLength(0)))) mg"
                )
                .font(.subheadline)
            }
            if let bed = clock.occurrence(book.bedtime, on: date) {
                let cutoff = bed.addingTimeInterval(-11 * 3600)
                Text(
                    "At \(cutoff.formatted(.dateTime.hour().minute().showingTime(in: locale))), an estimated 25% of a dose would remain by \(bed.formatted(.dateTime.hour().minute().showingTime(in: locale)))."
                )
                .font(.footnote).foregroundStyle(Ink.muted)
            }
        }
    }

    /// Show exact logged times, leaving gaps between observations.
    private struct DrinkTimeline: View {
        let rows: [Drink]
        let date: Date
        let clock: DayClock

        var body: some View {
            let end = clock.shifted(date, by: 1)
            let times = rows.map(\.at).filter { $0 >= date && $0 < end }
            if times.count == rows.count {
                VStack(spacing: 4) {
                    Canvas { context, size in
                        let duration = end.timeIntervalSince(date)
                        guard duration > 0 else { return }
                        func x(_ time: Date) -> CGFloat { time.timeIntervalSince(date) / duration * size.width }
                        var track = Path()
                        track.move(to: CGPoint(x: 0, y: size.height / 2))
                        track.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                        for hour in [0, 6, 12, 18] {
                            guard let stamp = clock.occurrence(hour * 60, on: date) else { continue }
                            track.move(to: CGPoint(x: x(stamp), y: size.height / 2 - 4))
                            track.addLine(to: CGPoint(x: x(stamp), y: size.height / 2 + 4))
                        }
                        context.stroke(track, with: .color(Ink.muted), lineWidth: 0.6)
                        var entries = Path()
                        for time in times {
                            entries.move(to: CGPoint(x: x(time), y: 3))
                            entries.addLine(to: CGPoint(x: x(time), y: size.height - 3))
                        }
                        context.stroke(entries, with: .color(.white), style: .init(lineWidth: 3, lineCap: .round))
                    }.frame(height: 24).padding(.horizontal, 2)
                    HStack {
                        Text(date, format: .dateTime.hour())
                        Spacer()
                        Text("\(times.count) entries")
                        Spacer()
                        Text(end, format: .dateTime.hour())
                    }.font(.caption).foregroundStyle(Ink.muted)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(times.count) entries in the daily log")
            }
        }
    }
#endif
