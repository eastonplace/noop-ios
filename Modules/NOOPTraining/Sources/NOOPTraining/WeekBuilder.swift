#if os(iOS)
import SwiftUI
import NOOPLogic

struct WeekBuilder: View {
    let model: TrainingModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.calendar) private var calendar
    @Environment(\.savedTrainingDay) private var savedDay
    @Environment(\.dynamicTypeSize) private var size
    @State private var draft: TrainingWeekPlan
    @State private var step = 0
    @State private var selected = 0
    @State private var problem: String?
    @State private var removing: UUID?
    private let lift = Color(red: 0.61, green: 0.79, blue: 1)
    private let cardio = Color(red: 0.47, green: 0.9, blue: 0.72)
    private let labels = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private let sports = ["Running", "Treadmill run", "Cycling", "Indoor cycle", "Rowing", "Walking", "Pool swim", "Pickleball"]
    private var routines: [Routine] { model.index.routines.filter { !$0.items.isEmpty } }
    private var end: Date { calendar.date(byAdding: .day, value: 7 * draft.weeks - 1, to: draft.start) ?? draft.start }
    private var existing: [TrainingPlan] {
        model.index.plans.filter { $0.blockID != nil && $0.completedID == nil &&
            $0.scheduledDate(in: calendar) >= calendar.startOfDay(for: Date()) }
    }

    init(model: TrainingModel, start: Date) {
        self.model = model
        _draft = State(initialValue: TrainingWeekPlan(start: start))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                HStack(spacing: 5) {
                    ForEach(0..<3) { i in Capsule().fill(i <= step ? lift : Ink.rule).frame(height: 3) }
                }.accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 8) {
                    Text(["Choose your mix", "Shape your week", "Review your plan"][step])
                        .font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(["Choose a starting point. You can change every day next.",
                          "Tap a day to set your time. Add both sessions for a double, or turn both off to rest.",
                          "Your first week is below. Edit any workout in Train after saving."][step])
                        .font(.subheadline).foregroundStyle(Ink.secondary)
                }
                switch step {
                case 0: setup
                case 1: availability
                default: review
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(Ink.pulse) }
            }.padding(.horizontal, 18).padding(.vertical, 12)
        }.id(step)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 12) {
                if step > 0 {
                    Button("Back") { problem = nil; step -= 1 }.frame(minWidth: 58, minHeight: 48)
                }
                Button {
                    problem = nil
                    if step < 2 { step += 1 }
                    else { Task { await save() } }
                } label: {
                    Text(["Set my week", "Review plan", "Add to Train"][step])
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                        .background(.white, in: Capsule()).foregroundStyle(.black)
                }.accessibilityIdentifier("builder.next")
                .disabled(model.busy || (step > 0 && !draft.canSave) || (draft.focus != .cardio && routines.isEmpty))
            }.buttonStyle(.plain).padding(.horizontal, 18).padding(.vertical, 10).background(.black)
        }
        .navigationTitle("Training plan  ·  \(step + 1) of 3").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Remove the remaining workouts in this plan?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }
        ), presenting: removing) { group in
            Button("Remove remaining workouts", role: .destructive) {
                let today = calendar.startOfDay(for: Date())
                Task {
                    _ = await model.editIndex { index in
                        index.plans.removeAll { $0.blockID == group && $0.completedID == nil && $0.scheduledDate(in: calendar) >= today }
                    }
                }
            }
        } message: { _ in Text("Your completed sessions and separately scheduled workouts stay in Train.") }
    }

    @ViewBuilder private var setup: some View {
        if let first = existing.min(by: { $0.date < $1.date }), let group = first.blockID {
            HStack {
                Text("\(existing.filter { $0.blockID == group }.count) workouts left in your plan").font(.subheadline)
                Spacer()
                Button("End plan") { removing = group }.foregroundStyle(Ink.pulse)
            }
        }
        VStack(spacing: 10) {
            ForEach(TrainingWeekPlan.Focus.allCases, id: \.self) { option in
                let chosen = draft.focus == option
                Button { draft.focus = option } label: {
                    HStack(spacing: 14) {
                        HStack(spacing: -4) {
                            if option != .cardio { SportArtwork(sport: "Lift", dimension: 34) }
                            if option != .lift { SportArtwork(sport: "Running", dimension: 34) }
                        }.frame(width: 66)
                        Text(option == .mixed ? "Lift + cardio" : option == .lift ? "Lifting only" : "Cardio only")
                            .font(.headline)
                        Spacer()
                        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(chosen ? lift : Ink.secondary)
                    }.padding(14).background(chosen ? lift.opacity(0.13) : Color.white.opacity(0.065), in: .rect(cornerRadius: 18))
                    .overlay { if chosen { RoundedRectangle(cornerRadius: 18).stroke(lift, lineWidth: 1) } }
                }.buttonStyle(.plain).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        if draft.focus != .lift {
            HStack {
                Text("Cardio activity")
                Spacer()
                Picker("Cardio", selection: $draft.sport) {
                    ForEach(sports, id: \.self) { Text($0) }
                }.labelsHidden().pickerStyle(.menu).tint(cardio)
            }
        }
        if routines.isEmpty && draft.focus != .cardio {
            Text("Create a routine with exercises in Train first.").foregroundStyle(Ink.pulse)
        }
        VStack(spacing: 14) {
            Stepper(draft.weeks == 1 ? "1 week" : "\(draft.weeks) weeks", value: $draft.weeks, in: 1...16)
            Divider()
            DatePicker("Start date", selection: $draft.start, in: calendar.startOfDay(for: Date())..., displayedComponents: .date)
            HStack {
                Text("Ends").foregroundStyle(Ink.secondary)
                Spacer()
                Text(end, format: .dateTime.weekday().month().day().year())
            }.font(.subheadline)
        }
    }

    private var availability: some View {
        let slots = draft.week
        let peak = CGFloat(max(1, slots.map(\.minutes).max() ?? 0))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                ForEach(0..<7) { i in
                    let slot = slots[i]
                    Button { selected = i } label: {
                        VStack(spacing: 8) {
                            Text(slot.minutes == 0 ? "–" : "\(slot.minutes)").font(.caption.weight(.medium)).monospacedDigit()
                            VStack(spacing: 3) {
                                Spacer(minLength: 0)
                                if slot.cardio > 0 { Capsule().fill(cardio).frame(height: CGFloat(slot.cardio) * 84 / peak) }
                                if slot.lift > 0 { Capsule().fill(lift).frame(height: CGFloat(slot.lift) * 84 / peak) }
                                if slot.minutes == 0 { Capsule().fill(Ink.secondary).frame(height: 2) }
                            }.frame(width: 16, height: 90)
                            Text(labels[i]).font(.caption.weight(.medium)).foregroundStyle(i == selected ? .white : Ink.secondary)
                        }.lineLimit(1).minimumScaleFactor(0.65).dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .frame(maxWidth: .infinity).padding(.vertical, 10)
                        .background(i == selected ? Color.white.opacity(0.13) : .clear, in: .rect(cornerRadius: 14)).contentShape(.rect)
                    }.buttonStyle(.plain).accessibilityLabel(labels[i])
                        .accessibilityValue("\(slot.lift) minutes lifting, \(slot.cardio) minutes cardio")
                        .accessibilityAddTraits(i == selected ? .isSelected : []).accessibilityIdentifier("builder.day.\(i)")
                }
            }
            totals
            Divider()
            let slot = slots[selected]
            HStack {
                Text(["Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday"][selected]).font(.title2.bold())
                Spacer()
                Text(slot.minutes == 0 ? "Rest" : "\(slot.minutes) min").foregroundStyle(Ink.secondary)
            }
            if draft.focus != .cardio {
                duration("Lift", minutes: $draft.days[selected].lift, color: lift, initial: 45)
                if slot.lift > 0 {
                    HStack {
                        Text("Routine").foregroundStyle(Ink.secondary)
                        Spacer()
                        Picker("Routine", selection: $draft.days[selected].routineID) {
                            Text("Rotate routines").tag(UUID?.none)
                            ForEach(routines) { Text($0.name).tag(Optional($0.id)) }
                        }.labelsHidden().tint(.white)
                    }.font(.subheadline)
                }
            }
            if draft.focus != .lift {
                duration(draft.sport, minutes: $draft.days[selected].cardio, color: cardio, initial: 20)
            }
            if !draft.canSave { Text("Add at least one session for each activity you chose.").font(.footnote).foregroundStyle(Ink.secondary) }
        }
    }

    private func duration(_ name: String, minutes: Binding<Int>, color: Color, initial: Int) -> some View {
        let layout = size >= .xxLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        return layout {
            Toggle(isOn: Binding(get: { minutes.wrappedValue > 0 }, set: { minutes.wrappedValue = $0 ? initial : 0 })) {
                HStack {
                    Text(name).font(.headline).fixedSize(horizontal: false, vertical: true)
                }
            }.toggleStyle(SwitchToggleStyle(tint: color))
            if minutes.wrappedValue > 0 {
                Stepper("\(minutes.wrappedValue) min", value: minutes, in: 5...180, step: 5)
                    .font(.subheadline).monospacedDigit().fixedSize(horizontal: true, vertical: false)
                    .accessibilityIdentifier("builder.duration.\(name)")
            }
        }
    }

    private var totals: some View {
        let week = draft.week
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 18) { counts(week) }
            VStack(alignment: .leading, spacing: 5) { counts(week) }
        }.font(.subheadline.weight(.medium))
    }

    @ViewBuilder private func counts(_ week: [TrainingWeekPlan.Slot]) -> some View {
        let lifts = week.filter { $0.lift > 0 }.count, runs = week.filter { $0.cardio > 0 }.count
        let doubles = week.filter { $0.lift > 0 && $0.cardio > 0 }.count
        Text(lifts == 1 ? "1 lift" : "\(lifts) lifts").foregroundStyle(lift)
        Text("\(runs) cardio").foregroundStyle(cardio)
        Text(doubles == 1 ? "1 double" : "\(doubles) doubles").foregroundStyle(Ink.secondary)
    }

    @ViewBuilder private var review: some View {
        totals
        if let plans = draft.build(calendar: calendar, routines: routines) {
            VStack(alignment: .leading, spacing: 9) {
                Text("\(plans.count) sessions  ·  \(draft.start, format: .dateTime.month().day()) – \(end, format: .dateTime.month().day())")
                    .font(.headline)
                ForEach(0..<7) { i in
                    let day = calendar.date(byAdding: .day, value: i, to: draft.start) ?? draft.start
                    let entries = plans.filter { calendar.isDate($0.date, inSameDayAs: day) }
                    Divider()
                    HStack(alignment: .top) {
                        Text(day, format: .dateTime.weekday(.abbreviated)).frame(width: 50, alignment: .leading)
                        VStack(alignment: .leading, spacing: 6) {
                            if entries.isEmpty { Text("Rest").foregroundStyle(Ink.secondary) }
                            ForEach(entries) { plan in
                                HStack {
                                    Text(plan.title).foregroundStyle(plan.sport == nil ? lift : cardio)
                                    Spacer()
                                    Text("\(plan.minutes ?? 0) min").monospacedDigit()
                                }
                            }
                        }
                    }.font(.subheadline.weight(.medium))
                }
            }
            Text("A different lift still counts. Indoor and outdoor runs match. Each workout counts once.")
                .font(.footnote).foregroundStyle(Ink.secondary)
        }
    }

    private func save() async {
        guard calendar.startOfDay(for: draft.start) >= calendar.startOfDay(for: Date()),
              let plans = draft.build(calendar: calendar, routines: routines) else {
            problem = "Check your start date and routines."; return
        }
        var next = model.index
        guard next.scheduleBlock(plans, calendar: calendar) else {
            problem = "Another plan covers these dates. Go back to choose a later start or end the existing plan."; return
        }
        if await model.editIndex({ $0 = next }) {
            savedDay?.wrappedValue = draft.start
            dismiss()
        } else { problem = "Couldn’t save the week. Try again." }
    }
}
#endif
