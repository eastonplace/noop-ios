import Foundation

/// A silent GPS is not a zero distance measurement. Keep the distance already
/// covered, but stop updating pace when a fix falls outside the recorder's window.
struct LiveRouteReadings {
    let distance: String
    let pace: String
    let status: String

    init(session: TrainingSession, units: Units, message: String?, now: Date) {
        let fix = session.track.last
        let fresh = session.gps && !session.paused && message == nil
            && fix.map { (0...30).contains(now.timeIntervalSince($0.date)) } == true
        let meters = session.track.meters
        distance = session.gps && (meters > 0 || fresh) ? units.distance(meters) : "—"
        pace = session.gps && (session.paused || fresh)
            ? units.pace(meters: meters, seconds: session.elapsed(at: now)) : "—"
        if !session.gps {
            status = "GPS off"
        } else if session.paused {
            status = "GPS paused"
        } else if let message {
            status = message
        } else if let fix, fresh {
            let accuracy = units.metric ? fix.accuracy : fix.accuracy / 0.3048
            status = "GPS · ±\(accuracy.formatted(.number.precision(.fractionLength(0)))) \(units.metric ? "m" : "ft")"
        } else {
            status = fix == nil ? "Waiting for a GPS fix…" : "No recent GPS point"
        }
    }
}

extension TrainingModel {
    /// Reject taps left over from a dismissed recorder, a different workout, or the review transition.
    func showsRecorder(_ id: UUID) -> Bool {
        guard isPresented, !busy, case .live = screen else { return false }
        return session?.id == id
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic
    import UIKit
    import NOOPMetrics

    struct ActiveWorkout: View {
        let model: TrainingModel
        var body: some View {
            Group {
                if let session = model.session {
                    Group {
                        if session.isLift {
                            LiftLogger(model: model, session: session)
                        } else {
                            ScrollView {
                                EnduranceLive(model: model, laps: session.laps)
                                    .id(session.id)
                                    .padding(.horizontal, 18).padding(.vertical, 14)
                            }
                        }
                    }
                    .modifier(TrainingDisplayAwake(running: !session.paused && model.isPresented))
                    .safeAreaInset(edge: .top, spacing: 0) {
                        if let warning = model.checkpointMessage {
                            Button { model.checkpoint() } label: {
                                Label(warning, systemImage: "exclamationmark.icloud")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(Ink.secondary)
                                    .padding(.vertical, 8)
                            }
                        }
                    }
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if !session.isLift || session.paused {
                            SessionControls(
                                model: model, id: session.id, paused: session.paused, showLap: !session.isLift)
                        }
                    }
                    .navigationTitle(session.title)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                if model.showsRecorder(session.id) { model.minimize() }
                            } label: {
                                PlainBarIcon("chevron.down", label: "Minimize")
                            }
                            .accessibilityIdentifier("train.live.minimize")
                        }.plainChrome()
                        if session.isLift && !session.paused {
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    if model.showsRecorder(session.id) { model.send(.pause, sessionID: session.id) }
                                } label: {
                                    PlainBarIcon("pause.fill", label: "Pause")
                                }
                                .accessibilityHint("Pause to review or finish your Lift.")
                                .accessibilityIdentifier("train.live.pause")
                            }.plainChrome()
                        }
                    }
                }
            }
        }
    }

    struct TrainingDisplayAwake: ViewModifier {
        let running: Bool
        @AppStorage("workoutKeepScreenOn") private var keepAwake = false
        @Environment(\.scenePhase) private var scenePhase
        @State private var changed = false

        func body(content: Content) -> some View {
            content
                .onChange(of: running && keepAwake && scenePhase == .active, initial: true) { _, shouldStayAwake in
                    if shouldStayAwake {
                        if !UIApplication.shared.isIdleTimerDisabled {
                            UIApplication.shared.isIdleTimerDisabled = true
                            changed = true
                        }
                    } else {
                        restore()
                    }
                }
                .onDisappear { restore() }
        }

        private func restore() {
            guard changed else { return }
            UIApplication.shared.isIdleTimerDisabled = false
            changed = false
        }
    }

    struct Elapsed: View {
        let session: TrainingSession
        var body: some View {
            Group {
                if let start = session.currentStart {
                    Text(start.addingTimeInterval(-session.activeSeconds), style: .timer)
                } else {
                    Text(Units.clock(session.activeSeconds))
                }
            }.monospacedDigit().lineLimit(1).minimumScaleFactor(0.5)
        }
    }

    struct SessionControls: View {
        let model: TrainingModel
        let id: UUID
        let paused: Bool
        let showLap: Bool
        var body: some View {
            HStack(spacing: 12) {
                if paused {
                    // This only opens the review. Saving and discarding are separate actions.
                    Button {
                        if model.showsRecorder(id) { model.review() }
                    } label: {
                        Text("Finish")
                            .font(.body.weight(.medium))
                            .frame(minWidth: 96, minHeight: 46, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Review the workout before saving")
                    .accessibilityIdentifier("train.live.end")
                    Spacer(minLength: 0)
                    Button {
                        if model.showsRecorder(id) { model.send(.resume, sessionID: id) }
                    } label: {
                        Text("Resume")
                    }.buttonStyle(LiftPrimary())
                        .accessibilityIdentifier("train.live.resume")
                } else {
                    if showLap {
                        Button {
                            if model.showsRecorder(id) { model.markLap() }
                        } label: {
                            Text("Lap")
                        }
                        .buttonStyle(ActionStyle(color: .white, quiet: true))
                        .accessibilityHint("Record a split without pausing")
                        .accessibilityIdentifier("train.live.lap")
                    }
                    Button {
                        if model.showsRecorder(id) { model.send(.pause, sessionID: id) }
                    } label: {
                        Text("Pause")
                    }.buttonStyle(ActionStyle()).accessibilityIdentifier("train.live.pause")
                }
            }.padding(.horizontal, 16).padding(.vertical, 12).background(Ink.canvas).overlay(alignment: .top) {
                Divider()
            }
        }
    }

    private struct EnduranceLive: View {
        @Environment(\.dynamicTypeSize) private var type
        @State private var zone: Int?
        @ScaledMetric(relativeTo: .largeTitle) private var clockSize: CGFloat = 68
        let model: TrainingModel
        // A lap is a structural change. It can arrive between sensor updates.
        let laps: [Double]

        var body: some View {
            if let session = model.measuredSession {
                detail(session)
            }
        }

        private func detail(_ session: TrainingSession) -> some View {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.paused ? "Paused" : "Active time")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(session.paused ? .white : Ink.secondary)
                        Elapsed(session: session).font(.system(size: clockSize, weight: .regular))
                            .accessibilityIdentifier("train.live.elapsed")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if type < .xxLarge { SportArtwork(sport: session.sport, dimension: 58) }
                }
                if let last = laps.last {
                    HStack(spacing: 8) {
                        Text("Lap \(laps.count + 1)")
                        if let start = session.currentStart {
                            Text(start.addingTimeInterval(last - session.activeSeconds), style: .timer)
                        } else {
                            Text(Units.clock(session.activeSeconds - last))
                        }
                    }
                    .font(.body.monospacedDigit()).foregroundStyle(Ink.secondary)
                    .accessibilityElement(children: .combine).accessibilityIdentifier("train.live.currentLap")
                }
                Divider()
                if let interval = session.interval {
                    IntervalCard(session: session, interval: interval)
                }
                if session.gps || session.sport == "Running" {
                    LiveRoute(model: model, id: session.id, updating: session.gps && !session.paused)
                }
                TrainingSection {
                    if session.paused {
                        if let average = session.heart.average {
                            ReadingRow(spacing: 14) {
                                LiveReading(label: "Average · bpm", value: "\(average)", id: "train.live.heart")
                                LiveReading(label: "Peak · bpm", value: "\(session.heart.peak)", id: "train.live.peak")
                            }
                        } else {
                            Text("No heart rate recorded").font(.subheadline).foregroundStyle(Ink.secondary)
                                .accessibilityIdentifier("train.live.heart")
                        }
                    } else {
                        LivePulse(session: session)
                    }
                    if session.heart.zoneTimes.contains(where: { $0 > 0 }) {
                        WorkoutZoneDistribution(times: session.heart.zoneTimes, maximum: session.maxHR,
                                                active: session.activeSeconds, selection: $zone, compact: true)
                    }
                    if session.heart.graph.count > 1 {
                        LiveTrace(id: session.id, samples: session.heart.graph,
                                  highlight: zone, maximum: session.maxHR).equatable()
                    }
                    if session.paused, session.heart.count > 0, let strain = session.heart.meter?.strain {
                        LabeledContent("Strain", value: model.units.strain(strain)).monospacedDigit()
                    } else if !session.paused, session.heart.count > 0 {
                        ReadingRow {
                            Reading(session.heart.average.map(String.init) ?? "—", "Average BPM")
                            Reading(session.heart.peak > 0 ? "\(session.heart.peak)" : "—", "Peak BPM")
                            if let strain = session.heart.meter?.strain {
                                Reading(model.units.strain(strain), "Live strain", tint: Ink.zones[2])
                            }
                        }
                    }
                }
                if !laps.isEmpty { TrainingSection { LapRows(laps: laps) } }
            }
        }
    }

    private struct LiveReading: View {
        let label: String
        let value: String
        let id: String
        var tint: Color = .white
        @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 43

        var body: some View {
            VStack(alignment: .leading, spacing: 5) {
                Text(label).font(.subheadline.weight(.medium)).foregroundStyle(Ink.secondary)
                Text(value).font(.system(size: size)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.55)
                    .foregroundStyle(value == "—" ? Ink.secondary : tint)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine).accessibilityIdentifier(id)
        }
    }

    /// Only this pair of readings needs a pace tick. A paused session keeps
    /// its totals even though the sensor stops and discards its last fix.
    private struct LiveRoute: View {
        let model: TrainingModel
        let id: UUID
        let updating: Bool

        var body: some View {
            if updating {
                TimelineView(.periodic(from: .now, by: 1)) { _ in readings }
            } else {
                readings
            }
        }

        @ViewBuilder private var readings: some View {
            // Read the stream on each tick. The newest fix may have arrived
            // between published snapshots, just before GPS went silent.
            if let session = model.measuredSession, session.id == id {
                let units = model.units
                let result = LiveRouteReadings(session: session, units: units, message: model.gpsMessage, now: Date())
                TrainingSection {
                    ReadingRow(spacing: 14) {
                        LiveReading(label: "Distance · \(units.distanceUnit)", value: result.distance, id: "train.live.distance")
                        LiveReading(label: "Avg pace /\(units.distanceUnit)", value: result.pace, id: "train.live.pace")
                    }
                    Text(result.status).font(.subheadline).foregroundStyle(Ink.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("train.live.gps")
                }
            }
        }
    }

    /// A live session's trace only appends on a new segment or a ten-second boundary.
    private struct LiveTrace: View, Equatable {
        let id: UUID
        let samples: [TrainingPulse]
        let highlight: Int?
        let maximum: Int

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.id == rhs.id && lhs.highlight == rhs.highlight && lhs.maximum == rhs.maximum
                && lhs.samples.count == rhs.samples.count && lhs.samples.last == rhs.samples.last
        }
        var body: some View { PulseTrace(samples: samples, highlight: highlight, maximum: maximum) }
    }

    struct LivePulse: View {
        let session: TrainingSession
        @ScaledMetric(relativeTo: .largeTitle) private var zoneSize: CGFloat = 37

        var body: some View {
            // Trigger once as the reading expires. New samples already invalidate this view.
            let now = Date()
            let updates = [now, session.heart.previous?.date, session.heart.previous.map { LiveStatus.workoutPulseExpiry($0.date) }]
                .compactMap { $0 }.filter { $0 >= now }
            TimelineView(.explicit(updates)) { _ in
                let bpm = session.heart.fresh(at: Date())?.bpm
                ReadingRow(spacing: 14) {
                    LiveReading(label: "Heart rate · bpm", value: bpm.map(String.init) ?? "—",
                                id: "train.live.heart", tint: Ink.pulse)
                    if let bpm {
                        let zone = TrainingHeart.zone(bpm, maxHR: session.maxHR)
                        let name = zone == 0 ? "Rest" : "Zone \(zone)"
                        VStack(alignment: .leading, spacing: 5) {
                            Text(name).font(.system(size: zoneSize, weight: .medium))
                                .foregroundStyle(Ink.zones[zone]).lineLimit(1).minimumScaleFactor(0.65)
                                .accessibilityIdentifier("train.live.zone")
                            if let data = ZoneDistribution(times: session.heart.zoneTimes, maximum: session.maxHR),
                               data.times[zone] > 0 {
                                Text("\(data.time(zone)) in zone")
                                    .font(.subheadline.monospacedDigit()).foregroundStyle(Ink.secondary)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text("Waiting for WHOOP")
                            .font(.subheadline).foregroundStyle(Ink.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("train.live.zone")
                    }
                }
            }
        }
    }

    private struct IntervalCard: View {
        let session: TrainingSession
        let interval: TrainingInterval
        var body: some View {
            TimelineView(.periodic(from: .now, by: 1)) { tick in
                TrainingSection {
                    if let phase = interval.phase(at: session.elapsed(at: tick.date)) {
                        let tint = phase.title == "Work" ? Ink.zones[1] : Ink.secondary
                        ReadingRow {
                            VStack(alignment: .leading) {
                                Kicker(phase.title, tint)
                                Text("Round \(phase.round) of \(interval.rounds)").font(.body.weight(.medium))
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(Units.clock(Double(phase.remaining)))
                                .font(.largeTitle.weight(.medium)).monospacedDigit()
                                .lineLimit(1).minimumScaleFactor(0.65)
                        }
                        IntervalTimeline(plan: interval, elapsed: session.elapsed(at: tick.date))
                    } else {
                        Text("Intervals complete").font(.body.weight(.medium))
                        Text("Recording continues until you finish.").font(.subheadline)
                    }
                }
            }
        }
    }

    struct LapRows: View {
        let laps: [Double]
        var body: some View {
            HStack {
                Kicker("Laps")
                Spacer()
                Kicker("Split · Elapsed")
            }
            ForEach(laps.indices.reversed(), id: \.self) { index in
                let duration = laps[index] - (index > 0 ? laps[index - 1] : 0)
                HStack(spacing: 12) {
                    Text("Lap \(index+1)")
                    Spacer(minLength: 0)
                    Text(Units.clock(duration))
                    Text(Units.clock(laps[index])).foregroundStyle(Ink.secondary)
                }.font(.subheadline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
                    .accessibilityElement(children: .combine)
            }
        }
    }
#endif
