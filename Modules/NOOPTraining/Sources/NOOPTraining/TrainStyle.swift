#if os(iOS)
    import SwiftUI
    import NOOPLogic

    enum Ink {
        static let canvas = Color.black
        static let secondary = Color(white: 0.68)
        static let accent = Color.white
        static let pulse = Color(red: 1, green: 0.43, blue: 0.48)
        static let zones: [Color] = [
            secondary, Color(red: 0.58, green: 0.80, blue: 1), Color(red: 0.31, green: 0.59, blue: 1),
            Color(red: 0.99, green: 0.81, blue: 0.32), .orange, pulse,
        ]
        static let rule = Color.white.opacity(0.15)
    }

    struct TrainingSection<Content: View>: View {
        @ViewBuilder var content: Content

        var body: some View {
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.bottom, 16)
                .overlay(alignment: .bottom) { Divider() }
        }
    }

    struct Kicker: View {
        let text: String
        var tint: Color = Ink.secondary
        init(_ text: String, _ tint: Color = Ink.secondary) {
            self.text = text
            self.tint = tint
        }
        var body: some View {
            Text(text).font(.footnote.weight(.medium)).foregroundStyle(tint)
        }
    }

    struct SectionLead: View {
        let title: String
        var action: String?
        var open: (() -> Void)?
        var body: some View {
            HStack {
                Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
                Spacer()
                if let open, let action {
                    Button(action: open) {
                        Text(action).font(.subheadline.weight(.medium))
                            .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                            .contentShape(Rectangle())
                    }.tint(Ink.accent)
                }
            }
            .frame(minHeight: 44)
        }
    }

    /// Use the same readings in a single column when larger text needs the width.
    struct ReadingRow<Content: View>: View {
        @Environment(\.dynamicTypeSize) private var type
        var spacing: CGFloat? = nil
        @ViewBuilder var content: Content

        var body: some View {
            let layout = type.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                : AnyLayout(HStackLayout(spacing: spacing))
            layout { content }.fixedSize(horizontal: false, vertical: type.isAccessibilitySize)
        }
    }

    struct Reading: View {
        let value: String
        let label: String
        var tint: Color = .white
        init(_ value: String, _ label: String, tint: Color = .white) {
            self.value = value
            self.label = label
            self.tint = tint
        }
        var body: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text(value).font(.title2.weight(.medium)).monospacedDigit()
                    .minimumScaleFactor(0.65).lineLimit(1).foregroundStyle(tint)
                Text(label).font(.caption).foregroundStyle(Ink.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
        }
    }

    struct ActionStyle: ButtonStyle {
        var color: Color = Ink.accent
        var quiet = false
        @Environment(\.isEnabled) private var enabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.body.weight(.medium))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: 52)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(quiet ? Color.clear : color, in: .capsule)
                .contentShape(.rect)
                .foregroundStyle(quiet ? color : Ink.canvas)
                .opacity(configuration.isPressed || !enabled ? 0.55 : 1)
        }
    }

    struct ExerciseImage: View {
        let move: Movement
        var dimension: CGFloat = 52
        // The catalog PNGs already have transparent backgrounds. Avoid repeated file
        // reads as sensor updates redraw the logger, and cap retained 180 px images.
        private static let cache: NSCache<NSString, UIImage> = {
            let result = NSCache<NSString, UIImage>()
            result.countLimit = 48
            return result
        }()

        private var picture: UIImage? {
            guard let name = move.image, !name.contains("/") else { return nil }
            if let image = Self.cache.object(forKey: name as NSString) { return image }
            guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Moves"),
                let image = UIImage(contentsOfFile: url.path)
            else { return nil }
            Self.cache.setObject(image, forKey: name as NSString)
            return image
        }

        var body: some View {
            Group {
                if let image = picture {
                    Image(uiImage: image).resizable().scaledToFit()
                        .frame(width: dimension, height: dimension)
                } else {
                    SportArtwork(sport: "Lift", dimension: dimension)
                }
            }.accessibilityHidden(true)
        }
    }

    public struct PlanArtwork: View {
        let plan: TrainingPlan
        let training: TrainingModel
        let dimension: CGFloat

        public init(plan: TrainingPlan, training: TrainingModel, dimension: CGFloat = 40) {
            self.plan = plan
            self.training = training
            self.dimension = dimension
        }

        public var body: some View {
            let routine = plan.routineID.map { id in
                training.index.routines.first { $0.id == id }?.name ?? plan.title
            }
            SportArtwork(sport: plan.sport ?? "Lift", dimension: dimension, routine: routine)
        }
    }

    /// Imported custom exercises can shadow a catalog ID. A renamed movement
    /// must not inherit an unrelated illustration.
    @_spi(Coach) public struct CoachExerciseArtwork: View {
        let id: UUID
        let name: String
        let dimension: CGFloat

        public init(id: UUID, name: String, dimension: CGFloat = 44) {
            self.id = id
            self.name = name
            self.dimension = dimension
        }

        public var body: some View {
            if let move = Movement.byID[id], move.name == name, move.image != nil {
                ExerciseImage(move: move, dimension: dimension)
            }
        }
    }

    struct HistoryLine: View {
        var summary: TrainingSummary
        var units: Units
        @Environment(\.dynamicTypeSize) private var type
        var body: some View {
            HStack(spacing: 10) {
                if !type.isAccessibilitySize {
                    SportArtwork(sport: summary.isLift ? "Lift" : summary.sport, dimension: 32,
                                 routine: summary.isLift ? summary.title : nil)
                }
                ReadingRow(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary.title).font(.body.weight(.medium)).lineLimit(type.isAccessibilitySize ? nil : 2)
                        Text(summary.start, format: .dateTime.month(.abbreviated).day().hour().minute())
                            .font(.caption).foregroundStyle(Ink.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: type.isAccessibilitySize ? .leading : .trailing, spacing: 4) {
                        Text(Units.clock(summary.seconds)).font(.subheadline.weight(.medium))
                        if summary.isLift {
                            Text(summary.sets == 1 ? "1 set" : "\(summary.sets) sets")
                        } else if summary.meters > 0 {
                            Text("\(units.distance(summary.meters)) \(units.distanceUnit)")
                        }
                    }
                    .font(.caption).monospacedDigit()
                }
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
            .frame(minHeight: 52)
            .contentShape(.rect)
            .accessibilityElement(children: .combine)
        }
    }

    /// The trace spans the first to last observed sample, including pauses.
    /// Segment breaks must remain blank even when samples are close together.
    struct PulseTrace: View {
        let samples: [TrainingPulse]
        var highlight: Int?
        var maximum: Int?
        var start: Date?
        var end: Date?
        @ScaledMetric(relativeTo: .caption) private var chartHeight: CGFloat = 96

        var body: some View {
            if let first = samples.first, let last = samples.last, first.date < last.date {
                let low = Double(samples.lazy.map(\.bpm).min() ?? first.bpm)
                let high = Double(samples.lazy.map(\.bpm).max() ?? first.bpm)
                let base = max(0, floor((low - 5) / 10) * 10)
                let top = max(base + 30, ceil((high + 5) / 10) * 10)
                let from = min(start ?? first.date, first.date)
                let through = max(end ?? last.date, last.date)
                let duration = through.timeIntervalSince(from)
                let band = highlight.flatMap { index in
                    ZoneDistribution.bpm(index, maximum: maximum)
                }
                VStack(spacing: 3) {
                    HStack(spacing: 10) {
                        Canvas { context, size in
                            for step in 0...2 {
                                let y = Double(step) * size.height / 2
                                var rule = Path()
                                rule.move(to: .init(x: 0, y: y))
                                rule.addLine(to: .init(x: size.width, y: y))
                                context.stroke(rule, with: .color(Ink.rule), style: .init(lineWidth: 1, dash: [3, 5]))
                            }
                            var line = Path()
                            var segment: Int?
                            var point = CGPoint.zero
                            for sample in samples {
                                let x = sample.date.timeIntervalSince(from) / duration * size.width
                                let y = (top - Double(sample.bpm)) / (top - base) * size.height
                                point = CGPoint(x: x, y: y)
                                if segment == sample.segment {
                                    line.addLine(to: point)
                                } else {
                                    line.move(to: point)
                                    context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)),
                                                 with: .color(band == nil ? Ink.pulse : Ink.secondary.opacity(0.45)))
                                }
                                segment = sample.segment
                            }
                            let style = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                            context.stroke(line, with: .color(band == nil ? Ink.pulse : Ink.secondary.opacity(0.45)), style: style)
                            if let band, let highlight {
                                let upper = (top - Double(band.upperBound) - 0.5) / (top - base) * size.height
                                let lower = (top - Double(band.lowerBound) + 0.5) / (top - base) * size.height
                                let rect = CGRect(x: 0, y: upper, width: size.width, height: lower - upper)
                                context.clip(to: Path(rect))
                                context.stroke(line, with: .color(Ink.zones[highlight]), style: style)
                            } else {
                                context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)),
                                             with: .color(Ink.pulse))
                            }
                        }.padding(.vertical, 8)
                        VStack(alignment: .trailing, spacing: 0) {
                            Text(top.formatted())
                            Spacer()
                            Text(((top + base) / 2).formatted())
                            Spacer()
                            Text(base.formatted())
                        }.fixedSize(horizontal: true, vertical: false)
                    }.frame(height: chartHeight)
                    HStack {
                        Text(from, style: .time)
                        Spacer()
                        Text(through, style: .time)
                    }
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Ink.secondary)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Heart rate from \(first.bpm) to \(last.bpm) beats per minute")
                .accessibilityValue("Range \(low.formatted()) to \(high.formatted()) over \(Units.clock(duration))")
            } else if let first = samples.first {
                Text("\(first.bpm) BPM at \(first.date, style: .time)").font(.subheadline).foregroundStyle(Ink.secondary)
            }
        }
    }

    /// Duration sets the width. A short recovery is lower than a work period,
    /// so the pattern remains legible without color. No rest follows the final round.
    struct IntervalTimeline: View {
        let plan: TrainingInterval
        var elapsed: Double?

        var body: some View {
            let work = Double(plan.work)
            let rest = Double(plan.recovery)
            let duration = (work + rest) * Double(plan.rounds) - rest
            if (1...100).contains(plan.rounds), work > 0, rest >= 0 {
                Canvas { context, size in
                    let scale = size.width / duration
                    let gap = min(2, work * scale / 6)
                    for round in 0..<plan.rounds {
                        let x = Double(round) * (work + rest) * scale
                        let bar = CGRect(x: x, y: 4, width: work * scale - gap, height: size.height - 8)
                        context.fill(Path(roundedRect: bar, cornerRadius: min(2, bar.width / 4)),
                                     with: .color(Ink.zones[1]))
                        if rest > 0 && round < plan.rounds - 1 {
                            let recovery = CGRect(x: x + work * scale, y: size.height - 12,
                                                  width: max(0, rest * scale - min(gap, rest * scale / 5)), height: 8)
                            context.fill(Path(recovery), with: .color(Ink.secondary))
                        }
                    }
                    if let elapsed {
                        let x = min(size.width, max(0, elapsed * scale))
                        context.fill(Path(CGRect(x: 0, y: 0, width: x, height: size.height)),
                                     with: .color(.black.opacity(0.66)))
                        context.fill(Path(CGRect(x: x - 1, y: 0, width: 2, height: size.height)), with: .color(.white))
                    }
                }
                .frame(height: 38)
                .accessibilityHidden(true)
            }
        }
    }

    struct TrainingError: ViewModifier {
        var model: TrainingModel
        func body(content: Content) -> some View {
            content.alert(
                "Training",
                isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.dismissError() } })
            ) {
                Button("OK", role: .cancel) { model.dismissError() }
            } message: {
                Text(model.errorMessage ?? "")
            }
        }
    }

    extension View {
        func trainingCanvas() -> some View {
            self.scrollContentBackground(.hidden).background(Ink.canvas.ignoresSafeArea())
                .tint(Ink.accent)
                .environment(\.defaultMinListRowHeight, 50)
                .toggleStyle(SwitchToggleStyle(tint: Color(white: 0.56)))
                .navigationBarTitleDisplayMode(.inline)
                .preferredColorScheme(.dark)
        }
    }
#endif
