import Foundation

enum TrainDestination: Hashable {
    case lift, newRoutine, importRoutines, builder
    case routine(UUID)
    case library, progress, schedule(Date)
    case plan(Date, UUID? = nil), editPlan(TrainingPlan)
    case plates, history, highlights, manual, settings

    var protectsEditor: Bool {
        switch self {
        case .builder, .newRoutine, .importRoutines, .routine, .plan, .editPlan, .manual, .plates, .settings: true
        case .lift, .library, .progress, .schedule, .history, .highlights: false
        }
    }

    /// A request from Today can return from browsing, but cannot dismiss an editor.
    /// Routine details can also have a pushed editor outside this value-based path.
    static func requestedDay(_ request: Date?, saved: Date? = nil, path: [Self], covered: Bool) -> Date? {
        guard !covered else { return nil }
        // A local save only updates the underlying agenda. A pending link takes
        // precedence and must wait for the editor to dismiss before navigating.
        guard let request else { return saved }
        if path.contains(where: \.protectsEditor) { return nil }
        return request
    }

    static func sharesHistory(_ date: Date, host: Date?, today: Date, calendar: Calendar) -> Bool {
        calendar.startOfDay(for: date) <= calendar.startOfDay(for: today)
            && (host.map { !calendar.isDate($0, inSameDayAs: date) } ?? true)
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic

    extension EnvironmentValues {
        @Entry var savedTrainingDay: Binding<Date?>?
    }

    /// One identity per mounted owner. A nested sheet can dismiss without
    /// releasing the underlying editor. Keep this on the stack, not the form,
    /// so that pushing e.g. a sport picker doesn't drop the draft's protection.
    struct TrainingEditor: ViewModifier {
        let model: TrainingModel
        let active: Bool
        @State private var id = UUID()

        func body(content: Content) -> some View {
            content
                .onAppear { if active { model.registerEditor(id, active: true) } }
                .onChange(of: active) { _, value in model.registerEditor(id, active: value) }
                .onDisappear { model.registerEditor(id, active: false) }
        }
    }

    public struct TrainView<LoadSummary: View>: View {
        private let loadSummary: @MainActor (Date) -> LoadSummary
        private let model: TrainingModel
        @State private var path: [TrainDestination] = []
        @State private var day: Date
        @Binding private var openDay: Date?
        @State private var savedDay: Date?
        @State private var agendaRevision = 0
        @State private var calendarPresented = false
        @State private var quickLift: QuickLiftRequest?
        @Environment(\.calendar) private var calendar
        @Environment(\.dynamicTypeSize) private var type
        private let hostDate: Date?
        private let onDateChange: (@MainActor (Date) -> Void)?

        private let showPlans: Bool
        private let onCoach: (@MainActor () -> Void)?
        private let onBreathe: (@MainActor () -> Void)?
        private let onChooseDate: (@MainActor () -> Void)?
        private let onRefresh: (@MainActor () async -> Void)?
        public init(
            model: TrainingModel, date: Date? = nil, onDateChange: (@MainActor (Date) -> Void)? = nil,
            showPlans: Bool = true,
            onCoach: (@MainActor () -> Void)? = nil, onBreathe: (@MainActor () -> Void)? = nil,
            onChooseDate: (@MainActor () -> Void)? = nil, onRefresh: (@MainActor () async -> Void)? = nil,
            openDay: Binding<Date?> = .constant(nil),
            @ViewBuilder loadSummary: @escaping @MainActor (Date) -> LoadSummary = { _ in EmptyView() }
        ) {
            self.loadSummary = loadSummary
            self.model = model
            self.hostDate = date
            self.onDateChange = onDateChange
            _day = State(initialValue: openDay.wrappedValue ?? date ?? .now)
            _openDay = openDay
            self.showPlans = showPlans
            self.onCoach = onCoach
            self.onBreathe = onBreathe
            self.onChooseDate = onChooseDate
            self.onRefresh = onRefresh
        }

        public var body: some View {
            NavigationStack(path: $path) {
                Group {
                    if !model.isReady {
                        if model.errorMessage != nil || (!model.restoring && retryAvailable) {
                            ContentUnavailableView {
                                Text("Training unavailable").font(.title3.weight(.medium))
                            } description: {
                                Text("Check that your training history is accessible.")
                            } actions: {
                                Button("Retry") { Task { await model.restore() } }
                            }
                        } else {
                            ProgressView("Opening training history…").frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 14) {
                                VStack(alignment: .leading, spacing: 0) {
                                    header
                                    TrainingWeek(model: model, selection: dateBinding, showPlans: showPlans)
                                }
                                if model.interrupted != nil, !model.isActive {
                                    HStack {
                                        Button("Review interrupted 2.0 workout")
                                        {
                                            model.reviewInterrupted()
                                        }.font(.subheadline.weight(.medium))
                                        Spacer()
                                        Button {
                                            model.hideInterrupted()
                                        } label: {
                                            Image(systemName: "xmark").frame(width: 44, height: 44)
                                        }.accessibilityLabel("Hide for now")
                                    }
                                }
                                let interval = calendar.dateInterval(of: .day, for: day)
                                let training = model.index.workouts(
                                    from: interval?.start ?? day, before: interval?.end ?? day)
                                daySection(plans: showPlans ? model.plans(on: day, calendar: calendar) : [], summaries: training)
                                if showPlans && !model.isActive {
                                    let enrolled = model.hasUpcomingBlock(in: calendar)
                                    NavigationLink(value: TrainDestination.builder) {
                                        HStack(spacing: 12) {
                                            Image(systemName: enrolled ? "calendar" : "calendar.badge.plus").foregroundStyle(Ink.secondary)
                                            Text(enrolled ? "Manage training plan" : "Build a training plan").font(.body.weight(.medium))
                                            Spacer()
                                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.secondary)
                                        }.frame(minHeight: 44).contentShape(.rect)
                                    }.buttonStyle(.plain).accessibilityIdentifier("train.builder")
                                }
                                if !model.isActive, calendar.startOfDay(for: day) <= calendar.startOfDay(for: Date()) {
                                    loadSummary(day)
                                }
                                routines
                                recent
                                tools
                            }.padding(.horizontal, 16).padding(.bottom, 28)
                        }
                        .noopRefresh(
                            active: path.isEmpty && !calendarPresented && quickLift == nil && !model.isPresented,
                            busy: model.busy, action: onRefresh
                        )
                        .scrollIndicators(.hidden).accessibilityIdentifier("train.screen")
                        .id(agendaRevision)
                    }
                }
                .accessibilityHidden(model.isPresented)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: TrainDestination.self) { destination in
                    destination.view(model: model, calendar: calendar, day: day, showPlans: showPlans).plainBackButton()
                        .accessibilityHidden(model.isPresented)
                }
                .trainingCanvas()
            }
            .modifier(TrainingEditor(model: model, active: path.contains(where: \.protectsEditor)))
            .environment(\.savedTrainingDay, $savedDay)
            .tint(Ink.accent)
            .onChange(of: hostDate) { _, value in if let value { day = value } }
            .onChange(of: requestedDay, initial: true) { _, date in
                guard let date else { return }
                if openDay != nil {
                    openDay = nil
                    path = []
                }
                savedDay = nil
                dateBinding.wrappedValue = date
                agendaRevision += 1
            }
            .onChange(of: model.isReady) { _, ready in
                if !ready { path = []; savedDay = nil }
            }
            .task {
                try? await Task.sleep(for: .seconds(2))
                retryAvailable = true
            }
            .modifier(QuickLiftPicker(model: model, request: $quickLift))
            .modifier(TrainingError(model: model))
        }

        @State private var retryAvailable = false

        private var requestedDay: Date? {
            TrainDestination.requestedDay(openDay, saved: savedDay, path: path,
                covered: !model.isReady || model.isPresented || calendarPresented || quickLift != nil
                    || (openDay != nil && model.hasPendingEditor))
        }

        private var dateBinding: Binding<Date> {
            Binding(
                get: { day },
                set: { next in
                    day = next
                    if TrainDestination.sharesHistory(next, host: hostDate, today: .now, calendar: calendar) {
                        onDateChange?(next)
                    }
                })
        }

        private func shiftDay(_ offset: Int) {
            if let next = calendar.date(byAdding: .day, value: offset, to: day) { dateBinding.wrappedValue = next }
        }

        private var header: some View {
            let title = day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            let heading = Text("Train").font(.title.weight(.medium))
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
            let stamp = HStack(spacing: 4) {
                Text(title).font(.caption.weight(.medium))
                Image(systemName: "chevron.down").font(.caption2.weight(.medium))
            }.foregroundStyle(calendar.isDateInToday(day) ? Ink.secondary : Ink.accent)
            return HStack(alignment: .center, spacing: 8) {
                Button {
                    if let onChooseDate, day < calendar.startOfDay(for: .now) || calendar.isDateInToday(day) {
                        onChooseDate()
                    } else {
                        calendarPresented = true
                    }
                } label: {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            heading
                            stamp.fixedSize()
                        }.fixedSize(horizontal: true, vertical: false)
                        VStack(alignment: .leading, spacing: 2) {
                            heading
                            stamp
                        }
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Train, \(title)")
                .accessibilityHint("Choose a day")
                .accessibilityIdentifier("train.dateButton")
                .accessibilityAdjustableAction { shiftDay($0 == .increment ? 1 : -1) }
                .sheet(isPresented: $calendarPresented) {
                    VStack {
                        DatePicker(
                            "Training day",
                            selection: Binding(
                                get: { day },
                                set: {
                                    dateBinding.wrappedValue = $0
                                    calendarPresented = false
                                }), displayedComponents: .date
                        ).labelsHidden().datePickerStyle(.graphical)
                            .accessibilityIdentifier("train.calendar")
                        Button("Today") {
                            dateBinding.wrappedValue = .now
                            calendarPresented = false
                        }.frame(minHeight: 44).accessibilityIdentifier("train.calendar.today")
                    }
                    .padding(12).tint(Ink.accent)
                    .presentationBackground(Ink.canvas)
                    .presentationDetents([.height(480), .large])
                    .presentationDragIndicator(.visible)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    if let onCoach {
                        Button(action: onCoach) {
                            Image(systemName: "bubble.left.and.text.bubble.right").frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }.accessibilityLabel("Coach").accessibilityIdentifier("train.coach")
                    }
                    if showPlans {
                        Button { path.append(.schedule(day)) } label: {
                            Image(systemName: "calendar").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("Schedule").accessibilityIdentifier("train.schedule")
                    }
                    NOOPMenu("Training actions") {
                        NOOPOption("Add past workout") { path.append(.manual) }
                        NOOPOption("Create routine") { path.append(.newRoutine) }
                        NOOPOption("Import routines") {
                            guard model.isReady, !model.isActive else { return }
                            path.append(.importRoutines)
                        }
                        .disabled(!model.isReady || model.isActive)
                        NOOPOption("Intervals") { model.openIntervals() }
                        if let onBreathe { NOOPOption("Breathe") { onBreathe() } }
                        NOOPOption("Training settings") { path.append(.settings) }
                    } label: {
                        Image(systemName: "ellipsis").font(.body.weight(.medium)).foregroundStyle(Ink.accent)
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .disabled(!model.isReady || model.isActive)
                    .accessibilityLabel("Training actions").accessibilityIdentifier("train.actions")
                }
                .font(.body.weight(.medium)).buttonStyle(.plain).foregroundStyle(.white)
            }
            .padding(.top, 4)
            .gesture(
                DragGesture(minimumDistance: 45).onEnded { gesture in
                    let delta = gesture.translation
                    if abs(delta.width) > abs(delta.height) * 2 { shiftDay(delta.width > 0 ? -1 : 1) }
                })
        }

        private func startAction(_ title: String, id: String, action: @escaping () -> Void) -> some View {
            let primary = id == "workout"
            return Button(action: action) {
                HStack(spacing: 7) {
                    Image(systemName: primary ? "plus" : "dumbbell").accessibilityHidden(true)
                    Text(title).multilineTextAlignment(.center)
                }
                .font(.body.weight(.medium))
                .padding(.horizontal, 6).padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundStyle(primary ? Ink.canvas : Ink.accent)
                .background(primary ? Ink.accent : NOOPInk.raised, in: Capsule())
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("train.start." + id)
        }

        private func daySection(plans: [TrainingPlan], summaries: ArraySlice<TrainingSummary>) -> some View {
            let today = calendar.isDateInToday(day)
            let date = today ? "Today" : day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
            let title = plans.isEmpty ? (summaries.isEmpty ? date : date + " · Completed") : date + " · \(plans.count) planned"
            return VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if showPlans {
                        Button { path.append(.plan(day)) } label: {
                            Label("Plan", systemImage: "plus")
                                .font(.subheadline.weight(.medium))
                                .frame(minHeight: 44).contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .layoutPriority(1)
                        .accessibilityHint("Schedule a workout on the selected day")
                        .accessibilityIdentifier("train.plan")
                        .disabled(model.isActive || model.busy)
                    }
                }
                TrainingSection {
                    ForEach(summaries) { summary in HistoryButton(model: model, summary: summary) }
                    if !plans.isEmpty && !summaries.isEmpty { Kicker("Still to do").accessibilityAddTraits(.isHeader) }
                    ForEach(plans) { plan in
                        PlanRow(model: model, plan: plan, compact: true) {
                            path.append(.editPlan(plan))
                        }
                    }
                    if plans.isEmpty && summaries.isEmpty {
                        Text(showPlans ? (today && model.isActive ? "No other workouts scheduled" : "No workouts scheduled") : "No workouts logged")
                            .font(.subheadline).foregroundStyle(Ink.secondary)
                    }
                }
                if !model.isActive {
                    HStack(spacing: 10) {
                        startAction("Workout", id: "workout") { model.openSession() }
                        startAction("Quick Lift", id: "lift") {
                            quickLift = QuickLiftRequest(id: model.configurationID)
                        }
                        .disabled(model.busy)
                        .accessibilityHint("Choose a starting exercise, then review your lift.")
                    }
                    .padding(.vertical, 8)
                }
            }
        }

        private var routines: some View {
            VStack(spacing: 6) {
                SectionLead(title: "Routines", action: "See all") { path.append(.lift) }
                TrainingSection {
                    ForEach(model.index.routines.prefix(3)) { routine in
                        NavigationLink(value: TrainDestination.routine(routine.id)) {
                            RoutineLine(routine: routine)
                        }.buttonStyle(.plain)
                        .contextMenu {
                            if showPlans {
                                Button("Schedule for " + day.formatted(.dateTime.month(.abbreviated).day()),
                                       systemImage: "calendar.badge.plus") { path.append(.plan(day, routine.id)) }
                                    .disabled(model.isActive || model.busy)
                            }
                        }
                    }
                    if model.index.routines.isEmpty {
                        Button("Build a routine") { path.append(.newRoutine) }
                            .frame(minHeight: 44)
                    }
                }
            }
        }

        private var tools: some View {
            VStack(spacing: 0) {
                Divider()
                TrainingLink("Library", .library)
                TrainingLink("Progress", .progress)
            }
        }

        private var recent: some View {
            let otherDays = model.index.summaries.lazy.filter { !calendar.isDate($0.start, inSameDayAs: day) }.prefix(5)
            return VStack(spacing: 10) {
                SectionLead(title: "History", action: "See all") { path.append(.history) }
                if !model.index.summaries.isEmpty {
                    NavigationLink(value: TrainDestination.highlights) {
                        HStack(spacing: 12) {
                            Image(systemName: "chart.bar.xaxis").font(.title3).frame(width: 32)
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Highlights").font(.body.weight(.medium))
                                Text("Month in review · Personal records")
                                    .font(.footnote).foregroundStyle(Ink.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.secondary)
                        }.frame(minHeight: 54).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityIdentifier("train.highlights")
                    Divider()
                }
                if otherDays.isEmpty {
                    Button("Log a past workout") { path.append(.manual) }.disabled(model.isActive)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                ForEach(Array(otherDays)) { HistoryButton(model: model, summary: $0) }
            }
        }
    }

    extension TrainDestination {
        @MainActor @ViewBuilder
        func view(model: TrainingModel, calendar: Calendar, day: Date, showPlans: Bool) -> some View {
            switch self {
            case .builder: WeekBuilder(model: model, start: max(day, Date()))
            case .lift: LiftHome(model: model, day: day, showPlans: showPlans)
            case .importRoutines: ImportPlansView(model: model)
            case .newRoutine: RoutineComposer(model: model, draft: Routine(name: "", items: []))
            case .routine(let id): RoutineDetail(model: model, id: id, showPlans: showPlans)
            case .library: ExerciseLibrary(model: model, select: nil)
            case .progress: TrainingProgress(model: model)
            case .schedule(let selected): TrainingCalendar(model: model, day: selected)
            case .plan(let date, let routine): PlanComposer(model: model, day: date, selected: routine)
            case .editPlan(let plan): PlanComposer(model: model, day: plan.scheduledDate(in: calendar), existing: plan)
            case .plates: PlateCalculator(metric: model.units.metric)
            case .history: TrainingHistoryView(model: model)
            case .highlights: TrainingHighlights(model: model, month: min(day, Date()))
            case .manual: ManualWorkout(model: model)
            case .settings: TrainingSettings(model: model)
            }
        }
    }

    struct TrainingLink: View {
        let title: String
        let destination: TrainDestination

        init(_ title: String, _ destination: TrainDestination) {
            self.title = title
            self.destination = destination
        }

        var body: some View {
            NavigationLink(value: destination) {
                HStack {
                    Text(title)
                    Spacer()
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                }.frame(minHeight: 48).contentShape(.rect)
            }.buttonStyle(.plain)
            Divider()
        }
    }

    struct HistoryButton: View {
        let model: TrainingModel
        let summary: TrainingSummary
        var body: some View {
            Button {
                Task { await model.openDetail(summary.id) }
            } label: {
                HistoryLine(summary: summary, units: model.units)
            }.buttonStyle(.plain)
                .accessibilityIdentifier("train.history.\(summary.id.uuidString)")
        }
    }

    struct TrainingWeek: View {
        let model: TrainingModel
        @Binding var selection: Date
        var showPlans = true
        @Environment(\.calendar) private var calendar
        @ScaledMetric(relativeTo: .subheadline) private var dayDiameter: CGFloat = 30

        var body: some View {
            let start =
                calendar.dateInterval(of: .weekOfYear, for: selection)?.start ?? calendar.startOfDay(for: selection)
            let current = calendar.isDate(selection, equalTo: Date(), toGranularity: .weekOfYear)
            let end = calendar.date(byAdding: .day, value: 7, to: start) ?? start
            let records = model.index.workouts(from: start, before: end)
            let balance = WeekBalance(start: start, records: records, plans: showPlans ? model.index.plans : [],
                                      active: model.session?.planID, calendar: calendar)
            let week = current ? "This week" : start.formatted(.dateTime.month(.abbreviated).day())
            let totals = summary(balance)
            VStack(spacing: 5) {
                HStack(spacing: 0) {
                    Button { selection = Date() } label: {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) {
                                Text(week).font(.subheadline.weight(.medium)).foregroundStyle(Ink.accent)
                                if !totals.isEmpty { Text(totals) }
                            }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(week).font(.subheadline.weight(.medium)).foregroundStyle(Ink.accent)
                                if !totals.isEmpty { Text(totals) }
                            }
                        }
                        .font(.footnote).monospacedDigit()
                        .foregroundStyle(Ink.secondary)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Return to today")
                    shift(-1)
                    shift(1)
                }
                HStack(alignment: .top, spacing: 0) {
                    ForEach(0..<7, id: \.self) { n in
                        if let date = calendar.date(byAdding: .day, value: n, to: start) {
                            dayButton(date, day: balance.days[date] ?? WeekBalance.Day())
                        }
                    }
                }
                .padding(.horizontal, -10)
                WeeklyBreakdown(balance: balance, units: model.units).id(start)
            }
        }

        private func summary(_ balance: WeekBalance) -> String {
            guard balance.workouts > 0 else { return "" }
            let units = model.units
            var parts = [balance.workouts == 1 ? "1 workout" : "\(balance.workouts) workouts"]
            let meters = balance.meters
            let weight = units.weight(balance.volumeKg)
            if meters.isFinite, meters >= 10 { parts.append(units.distance(meters) + " " + units.distanceUnit) }
            if weight.isFinite, weight >= 0.5 {
                parts.append(weight.formatted(.number.precision(.fractionLength(0))) + " " + units.weightUnit + " lifted")
            }
            return parts.joined(separator: " · ")
        }

        private func shift(_ by: Int) -> some View {
            Button {
                selection = calendar.date(byAdding: .day, value: 7 * by, to: selection) ?? selection
            } label: {
                Image(systemName: by < 0 ? "chevron.left" : "chevron.right")
                    .font(.subheadline.weight(.medium))
                    .frame(width: 44, height: 44).contentShape(.rect)
            }
            .accessibilityLabel(by < 0 ? "Previous week" : "Next week")
            .foregroundStyle(Ink.secondary)
        }

        private func dayButton(_ date: Date, day: WeekBalance.Day) -> some View {
            let selected = calendar.isDate(date, inSameDayAs: selection)
            return Button {
                selection = date
            } label: {
                VStack(spacing: 5) {
                    Text(date.formatted(.dateTime.weekday(.narrow))).font(.caption.weight(.medium)).foregroundStyle(
                        Ink.secondary)
                    Circle().fill(selected ? Ink.accent : Color.clear)
                        .frame(width: min(dayDiameter, 38), height: min(dayDiameter, 38))
                        .overlay {
                            Text(date.formatted(.dateTime.day())).font(.subheadline.weight(selected ? .medium : .regular).monospacedDigit())
                                .lineLimit(1).minimumScaleFactor(0.55).padding(2)
                                .foregroundStyle(selected ? Ink.canvas : .white)
                        }

                    HStack(spacing: 4) {
                        ForEach(WeekBalance.Kind.allCases.filter { day.logged.contains($0) }, id: \.self) { kind in
                            Circle().fill(kind.tint).frame(width: 6, height: 6)
                        }
                        if day.pending { Circle().strokeBorder(Ink.secondary, lineWidth: 1.25).frame(width: 6, height: 6) }
                    }.frame(height: 6).accessibilityHidden(true)
                }.frame(maxWidth: .infinity).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(date.formatted(.dateTime.weekday(.wide).month().day()))
            .accessibilityValue("\(day.count) completed\(day.pending ? ", planned" : "")")
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    extension View {
        /// Attach once to the app's tab container, so a minimized workout survives tab switches.
        public func trainingSession(model: TrainingModel) -> some View {
            modifier(SessionHost(model: model))
        }
    }

    private struct SessionHost: ViewModifier {
        @Bindable var model: TrainingModel
        func body(content: Content) -> some View {
            content.safeAreaInset(edge: .bottom, spacing: 0) {
                if !model.isPresented, model.isActive, model.session?.ending == true {
                    Button("Finish saving workout") { model.openSession() }
                        .buttonStyle(ActionStyle()).padding(.horizontal, 14)
                } else if !model.isPresented, let current = model.session {
                    Button { model.openSession() } label: {
                        HStack(spacing: 10) {
                            Text(current.title).lineLimit(1).font(.subheadline.weight(.medium))
                            Spacer(minLength: 0)
                            if current.interruptedReview == true {
                                Text("Review")
                            } else if current.paused {
                                Text("Paused")
                            } else if let end = current.restUntil, end > Date() {
                                Text("Rest")
                                Text(timerInterval: end.addingTimeInterval(-Double(max(1, current.restDuration)))...end,
                                     countsDown: true)
                                    .monospacedDigit().lineLimit(1).frame(width: 62)
                            } else {
                                Elapsed(session: current).fixedSize()
                            }
                            Image(systemName: "chevron.up").font(.caption.weight(.medium)).accessibilityHidden(true)
                        }
                        .font(.subheadline).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(minHeight: 48).contentShape(.rect)
                        .background(Ink.canvas).overlay(alignment: .top) { Divider() }
                    }.buttonStyle(.plain).accessibilityIdentifier("train.resume")
                        .accessibilityHint(current.interruptedReview == true ? "Review this workout" : "Return to your workout")
                }
            }
            // Apply to the presenting content only. A retained navigation stack
            // should never intercept controls in the workout above it.
            .allowsHitTesting(!model.isPresented)
            .fullScreenCover(isPresented: $model.isPresented) {
                NavigationStack {
                    Group {
                        switch model.screen {
                        case .interrupted(let item):
                            ManualWorkout(
                                model: model, sport: item.sport, start: item.start, end: item.end, candidate: true,
                                legacy: item)
                        case .candidate(let sport, let start, let end):
                            ManualWorkout(model: model, sport: sport, start: start, end: end, candidate: true)
                        case .intervals: SilentTimerView(model: model)
                        case .setup(let launch):
                            SessionSetup(model: model, launch: launch).id(launch.plan)
                        case .countdown(let launch, let deadline):
                            Countdown(model: model, launch: launch, deadline: deadline)
                        case .live: ActiveWorkout(model: model)
                        case .review: WorkoutReview(model: model)
                        case .receipt(let record): WorkoutReceipt(model: model, record: record).id(record.id)
                        case .detail(let record):
                            // A link can open another record in the same cover. Drop the
                            // old map, export bytes and confirmation state with its ID.
                            WorkoutDetail(model: model, record: record).id(record.id)
                        }
                    }
                    .trainingCanvas()
                    .navigationBarTitleDisplayMode(.inline)
                }
                .tint(Ink.accent).interactiveDismissDisabled()
                .modifier(TrainingError(model: model))
            }
        }
    }
#endif
