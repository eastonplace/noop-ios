import AppIntents
import NOOPLogic
import SwiftUI
import WidgetKit

/// The extension and Settings use these faces. The Settings examples have
/// fixed times and cannot dispatch a workout command.
/// Derive all views from one immutable sample. Never tick the app to animate a clock.
struct ActivityFace: View {
    let context: ActivitySnapshot
    var frozen = false
    @Environment(\.dynamicTypeSize) private var type
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.locale) private var locale
    private var state: LiveStatus { context.state }

    var body: some View {
        Group {
            switch context.kind {
            case .heart: heart
            case .sync: syncing
            case .workout, .lift: training
            }
        }
        .environment(\.locale, (state.clockDisplay ?? .system).locale(locale))
        .padding(.horizontal, 18)
        .padding(.vertical, context.isTraining ? 11 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(.white)
        .background(.black)
    }

    private var heart: some View {
        HStack(spacing: 13) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    ActivityMark(context: context, size: 17)
                    Text("Heart rate").font(.subheadline.weight(.medium))
                }.lineLimit(1)
                subtitle
            }.layoutPriority(2)
            Spacer(minLength: 0)
            if context.hasReading {
                if let points = state.trace, type <= .xLarge {
                    ViewThatFits(in: .horizontal) {
                        MiniTrace(points: points, gap: 4, color: .white)
                            .frame(minWidth: 54, maxWidth: 104, minHeight: 24, maxHeight: 28).privacySensitive()
                        Color.clear.frame(width: 0, height: 1)
                    }
                }
                pulse(large: true).layoutPriority(2)
            } else {
                Image(systemName: "waveform.slash").font(.title2).foregroundStyle(Tint.muted)
                    .accessibilityHidden(true)
            }
        }
    }

    private var syncing: some View {
        HStack(spacing: 13) {
            ActivityMark(context: context, size: 20)
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    Text(context.title).fixedSize()
                    Text(context.isStale ? "Check sync" : "Syncing").lineLimit(1).minimumScaleFactor(0.8)
                }.font(.body.weight(.medium)).accessibilityLabel(context.title)
                subtitle
            }
            Spacer(minLength: 2)
            if context.isStale {
                Image(systemName: "arrow.up.forward").foregroundStyle(Tint.muted)
            } else {
                clock(large: true)
            }
        }
    }

    /// iOS can leave a zeroed countdown visible before it redraws a stale
    /// activity. A tap on this strip opens Lift at any point in that interval.
    /// Time-sensitive commands live in the expanded Island and the session.
    private var training: some View {
        ViewThatFits(in: .horizontal) {
            sessionRow(wideTitle: false)
            sessionRow(wideTitle: false, icon: false)
            VStack(alignment: .leading, spacing: 5) {
                sessionTitle.lineLimit(2)
                sessionRow(wideTitle: true)
            }
        }
        .buttonStyle(.plain)
    }

    private var sessionTitle: some View {
        Text(context.trainingTitle).font(.subheadline.weight(.medium)).foregroundStyle(.white)
            .minimumScaleFactor(0.82).fixedSize(horizontal: false, vertical: true)
            .privacySensitive()
    }

    private func sessionRow(wideTitle: Bool, icon: Bool = true) -> some View {
        HStack(spacing: icon ? 9 : 6) {
            if icon && !wideTitle && type <= .xLarge {
                ActivityMark(context: context, size: 24)
            }
            VStack(alignment: .leading, spacing: 4) {
                if !wideTitle { sessionTitle.lineLimit(1).fixedSize() }
                if !context.trainingSubtitle.isEmpty {
                    if context.endedRest {
                        ViewThatFits(in: .horizontal) {
                            Text("\(context.trainingSubtitle) · Ready").fixedSize()
                            VStack(alignment: .leading) {
                                Text(context.trainingSubtitle)
                                Text("Ready")
                            }
                        }
                    } else {
                        Text(context.trainingSubtitle).lineLimit(2)
                    }
                } else if context.endedRest {
                    Text("Ready")
                } else if let distance = context.distance {
                    Text(distance)
                } else if !state.paused {
                    Text("In progress")
                }
            }
            .font(.caption).foregroundStyle(Tint.muted).lineLimit(1)
            .minimumScaleFactor(0.82).privacySensitive()
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 1) {
                if let end = context.restEnd {
                    if dimmed {
                        Text(end, format: .dateTime.hour().minute().second())
                            .font(.body.weight(.medium)).monospacedDigit()
                        Text("Rest until").font(.caption).foregroundStyle(Tint.muted)
                    } else {
                        Group {
                            if frozen { Text(verbatim: Language.clockLabel(end.timeIntervalSince(state.asOf), countdown: true)) }
                            else { Text(timerInterval: state.asOf...end, countsDown: true) }
                        }
                            .font(.system(size: 27, weight: .medium)).monospacedDigit()
                            .lineLimit(1).minimumScaleFactor(0.74)
                            .multilineTextAlignment(.trailing).frame(width: 78, alignment: .trailing)
                        Text("Rest").font(.caption).foregroundStyle(Tint.muted)
                    }
                } else {
                    let hours = state.elapsed >= 3600 || (!frozen && !state.paused && Date().timeIntervalSince(state.timerOrigin) > 3420)
                    elapsedClock(size: 24, width: hours ? 98 : 72)
                    Group {
                        if context.hasReading, let bpm = state.bpm {
                            Label("\(bpm) bpm", systemImage: "heart").monospacedDigit().privacySensitive()
                        } else { Text(context.clockCaption) }
                    }.font(.caption).foregroundStyle(Tint.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint(context.kind == .lift ? "Opens Lift" : "Opens workout")
            .layoutPriority(1)
            if context.restEnd != nil || context.endedRest {
                Image(systemName: "chevron.right").font(.caption.weight(.medium)).foregroundStyle(Tint.muted)
                    .frame(width: 16).accessibilityHidden(true)
            } else {
                togglePlayback
            }
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder var subtitle: some View {
        Group {
            if context.kind == .sync {
                Text(context.isStale ? "Open NOOP for an update" : state.detail)
            } else if !context.hasReading {
                Text("Waiting for WHOOP")
            } else if !state.detail.isEmpty {
                Label(state.detail, systemImage: "arrow.triangle.2.circlepath")
            } else if let stamp = state.measuredAt {
                HStack(spacing: 4) { Text("As of"); Text(stamp, style: .time) }
            }
        }.font(.caption).foregroundStyle(Tint.muted).lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder func pulse(large: Bool) -> some View {
        if context.hasReading, let bpm = context.state.bpm {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(verbatim: "\(bpm)").font(large ? .system(size: 33, weight: .medium) : .body.weight(.medium))
                    .monospacedDigit()
                if large { Text("bpm").font(.caption.weight(.medium)).foregroundStyle(Tint.muted) }
            }.lineLimit(1).minimumScaleFactor(0.8)
                .foregroundStyle(.white).privacySensitive()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(bpm) beats per minute")
        } else {
            Text("—").foregroundStyle(Tint.muted).accessibilityLabel("Waiting for WHOOP")
        }
    }

    @ViewBuilder func clock(large: Bool) -> some View {
        let hours = state.elapsed >= 3_600 || (!frozen && !state.paused && Date().timeIntervalSince(state.timerOrigin) > 3_420)
        elapsedClock(size: large ? 32 : 15,
                     width: large ? (hours ? 146 : 98) : (hours ? 76 : 51))
    }

    private func elapsedClock(size: CGFloat, width: CGFloat) -> some View {
        Group {
            if state.paused || frozen {
                Text(verbatim: Language.clockLabel(state.elapsed))
            } else {
                Text(timerInterval: state.timerOrigin...Date.distantFuture, countsDown: false)
                    .multilineTextAlignment(.trailing)
            }
        }
        .font(.system(size: size, weight: .medium))
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.68)
        .frame(width: width, alignment: .trailing)
        .accessibilityHint(state.paused ? "Paused" : "Elapsed time")
    }

    @ViewBuilder private var playPause: some View {
        if context.endedRest {
            // Until the app publishes the next control token, tapping the
            // banner reopens the session instead of sending a stale command.
            Image(systemName: "arrow.up.forward").foregroundStyle(Tint.muted)
                .frame(width: 44, height: 44).accessibilityLabel("Open Lift")
        } else { togglePlayback }
    }

    private var togglePlayback: some View {
        let icon = Image(systemName: state.paused ? "play.fill" : "pause.fill")
            .font(.system(size: 16, weight: .medium))
            .frame(width: 44, height: 44).contentShape(.rect)
        #if NOOP_WIDGET
        return Button(intent: SessionAction(context.id, state.paused ? "resume" : "pause", matching: state)) { icon }
            .accessibilityLabel(state.paused ? "Resume" : "Pause")
            .buttonStyle(.plain).tint(.white)
        #else
        return icon.accessibilityHidden(true)
        #endif
    }

    private func restTimer(_ end: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "timer").font(.subheadline).accessibilityLabel("Rest").foregroundStyle(Tint.muted)
            Text(timerInterval: state.asOf...end, countsDown: true)
                .font(.system(size: 24, weight: .medium))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.66)
                .frame(maxWidth: 68, alignment: .leading)
        }.accessibilityElement(children: .combine)
    }

    private var restButtons: some View {
        HStack(spacing: 10) {
            Button(intent: SessionAction(context.id, "addRest", matching: state)) {
                Text("+15s").font(.subheadline.weight(.medium))
                    .frame(minWidth: 46, minHeight: 44).contentShape(.rect)
            }.accessibilityLabel("Add 15 seconds")
            Button(intent: SessionAction(context.id, "skipRest", matching: state)) {
                Text("Skip").font(.subheadline.weight(.medium)).foregroundStyle(.black)
                    .padding(.horizontal, 16).frame(minHeight: 34)
                    .background(Color.white, in: Capsule()).frame(minHeight: 44).contentShape(.rect)
            }.accessibilityLabel("Skip rest")
        }.buttonStyle(.plain).tint(.white).fixedSize()
    }

    @ViewBuilder var islandTrailing: some View {
        if context.kind == .heart {
            pulse(large: false)
        } else if context.kind == .sync {
            Text(context.isStale ? "Check" : "Sync").font(.caption.weight(.medium))
        } else if state.paused {
            Text("Paused").font(.caption.weight(.medium))
        } else if let end = context.restEnd {
            Text(timerInterval: state.asOf...end, countsDown: true).monospacedDigit()
                .font(.subheadline.weight(.medium)).frame(width: 46).minimumScaleFactor(0.7)
        } else {
            clock(large: false)
        }
    }

    @ViewBuilder var islandBottom: some View {
        if context.isTraining {
            HStack(spacing: 6) {
                if let end = context.restEnd {
                    restTimer(end)
                    Spacer(minLength: 0)
                    restButtons
                } else {
                    VStack(alignment: .leading, spacing: 3) {
                        if !context.annotation.isEmpty {
                            Text(context.annotation).lineLimit(1).font(.subheadline).privacySensitive()
                        }
                        if context.endedRest {
                            if let progress = context.liftProgress {
                                Text("\(progress) · Ready").privacySensitive()
                            } else { Text("Rest complete") }
                        } else if state.paused { Text("Paused").font(.caption.weight(.medium)) }
                        else if let progress = context.liftProgress { Text(progress).font(.caption).privacySensitive() }
                        else if context.hasReading { pulse(large: false) }
                        else if let distance = context.distance { Text(distance).font(.caption).privacySensitive() }
                    }
                    .font(.caption).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                playPause
            }.foregroundStyle(.white)
        } else {
            HStack {
                subtitle.environment(\.locale, (state.clockDisplay ?? .system).locale(locale))
                Spacer(minLength: 4)
                if context.kind == .heart && context.hasReading, let points = state.trace {
                    MiniTrace(points: points, gap: 4, color: .white)
                        .frame(maxWidth: 120, maxHeight: 38).privacySensitive()
                }
            }
        }
    }
}

/// The artwork uses only the fields already visible in the Live Activity.
/// A privacy-reduced workout never identifies the sport or routine.
struct ActivityMark: View {
    let context: ActivitySnapshot
    let size: CGFloat
    var compact = false
    var minimal = false

    var body: some View {
        Group {
            if minimal && context.state.paused {
                Image(systemName: "pause.fill")
            } else if compact && context.restEnd != nil {
                Image(systemName: "timer")
            } else {
                switch context.kind {
                case .workout:
                    SportArtwork(workoutTitle: context.title, detail: context.state.detail, dimension: size)
                case .lift:
                    SportArtwork(sport: "Lift", dimension: size)
                case .heart:
                    Image(systemName: context.hasReading ? "heart" : "heart.slash")
                case .sync:
                    Image(systemName: context.isStale ? "exclamationmark.circle" : "arrow.triangle.2.circlepath")
                }
            }
        }
        .foregroundStyle(context.symbolColor)
        .accessibilityHidden(true)
    }
}

struct ActivitySnapshot {
    let id: UUID
    let kind: SessionKind
    let state: LiveStatus
    let isStale: Bool
    let restEnd: Date?

    init(id: UUID, kind: SessionKind, state: LiveStatus, isStale: Bool, now: Date = .now) {
        self.id = id
        self.kind = kind
        self.state = state.checkingPulse(at: now, for: kind)
        let expiry = state.expires(for: kind)
        self.isStale = isStale || now >= expiry
        self.restEnd = state.restUntil.flatMap { end in
            guard kind == .lift, !state.paused, end > max(now, state.asOf),
                  !(isStale && expiry == end) else { return nil }
            return end
        }
    }

    var endedRest: Bool { kind == .lift && !state.paused && state.restUntil != nil && restEnd == nil }
    var hasReading: Bool { !state.paused && restEnd == nil && !isStale && state.bpm != nil }
    // Distance and exercise details can occupy the full subtitle. Keep the
    // pause state with the timer, independent of the sharing preference.
    var clockCaption: String { state.paused ? "Paused" : "Elapsed" }
    var isTraining: Bool { kind == .lift || kind == .workout }
    var title: String { kind == .sync && isStale ? "Check sync" : state.title }
    var symbolColor: Color {
        guard kind == .heart else { return .white }
        return hasReading ? .white : Tint.muted
    }
    var route: URL? {
        switch kind {
        case .sync: URL(string: "noop://device")
        case .heart: URL(string: "noop://heart")
        case .workout, .lift: URL(string: "noop://active")
        }
    }
    var distance: String? {
        guard kind == .workout, let meters = state.distance, meters.isFinite, meters > 0 else { return nil }
        let n = meters / (state.metric ? 1000 : 1609.344)
        return n.formatted(.number.precision(.fractionLength(2))) + (state.metric ? " km" : " mi")
    }
    var liftProgress: String? {
        guard kind == .lift, let separator = state.detail.range(of: " · ", options: .backwards) else { return nil }
        return String(state.detail[separator.upperBound...])
    }
    var trainingTitle: String {
        if liftProgress != nil, !annotation.isEmpty { return annotation }
        return title
    }
    var trainingSubtitle: String {
        if let liftProgress { return liftProgress }
        return annotation
    }
    var annotation: String {
        if liftProgress != nil, let separator = state.detail.range(of: " · ", options: .backwards) {
            return String(state.detail[..<separator.lowerBound])
        }
        if state.detail == state.title || (state.paused && state.detail == "Paused") { return "" }
        return state.detail
    }
}

private extension Language {
    static func clockLabel(_ seconds: TimeInterval, countdown: Bool = false) -> String {
        let value = max(0, Int(seconds))
        if countdown && value < 3_600 { return String(format: "%d:%02d", value / 60, value % 60) }
        let prefix = value >= 3_600 ? "\(value / 3_600):" : ""
        return prefix + String(format: "%02d:%02d", (value % 3_600) / 60, value % 60)
    }
}
