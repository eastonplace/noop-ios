import Foundation

/// An unrecorded workout clock. Dates carry elapsed time across suspension, ticks only refresh the screen.
struct SilentTimer: Sendable {
    var plan = TrainingInterval(work: 30, recovery: 15)
    private(set) var started: Date?
    private(set) var accumulated = 0.0
    var duration: Double { Double(plan.rounds * plan.work + (plan.rounds - 1) * plan.recovery) }
    var running: Bool { started != nil }

    func elapsed(at date: Date) -> Double {
        min(duration, accumulated + max(0, started.map { date.timeIntervalSince($0) } ?? 0))
    }

    mutating func toggle(at date: Date) {
        if running {
            accumulated = elapsed(at: date)
            started = nil
        } else {
            if accumulated >= duration { accumulated = 0 }
            started = date
        }
    }

    mutating func reset() {
        started = nil
        accumulated = 0
    }

    /// Suppress cues if the UI was suspended or skipped a boundary.
    mutating func advance(from previous: Date, to now: Date) -> TrainingCue? {
        guard let started else { return nil }
        let previousElapsed = elapsed(at: previous)
        let elapsed = elapsed(at: now)
        let delta = now.timeIntervalSince(previous)
        if elapsed >= duration { toggle(at: now) }
        guard previous >= started, (0...1.8).contains(delta), let old = plan.phase(at: previousElapsed) else {
            return nil
        }
        guard let next = plan.phase(at: elapsed) else { return .intervalsComplete }
        guard old.round != next.round || old.title != next.title else { return nil }
        return next.title == "Work" ? .work : .recover
    }
}

#if os(iOS)
    import SwiftUI
    import NOOPLogic

    struct SilentTimerView: View {
        let model: TrainingModel
        @Environment(\.scenePhase) private var scenePhase
        @State private var timer = SilentTimer()
        @State private var tick = Date.now
        @State private var confirm = false

        var body: some View {
            let elapsed = timer.elapsed(at: tick)
            let phase = timer.plan.phase(at: elapsed)
            let editing = !timer.running && elapsed == 0
            ScrollView {
                VStack(spacing: 20) {
                    dial(phase)
                    if editing {
                        TrainingSection { IntervalFields(plan: $timer.plan) }
                    } else {
                        IntervalTimeline(plan: timer.plan, elapsed: elapsed)
                        LabeledContent("Total", value: Units.clock(timer.duration)).monospacedDigit()
                    }
                    Text("No workout saved. Keep this timer open for haptic cues.")
                        .foregroundStyle(Ink.secondary).font(.footnote).multilineTextAlignment(.center)
                    HStack {
                        if !editing {
                            Button("Reset") { timer.reset() }.buttonStyle(ActionStyle(quiet: true))
                        }
                        Button(timer.running ? "Pause" : phase == nil ? "Repeat" : editing ? "Start" : "Resume") {
                            tick = .now
                            timer.toggle(at: tick)
                            if timer.running && timer.accumulated == 0 { model.timerCue(.work) }
                        }.buttonStyle(ActionStyle())
                            .accessibilityIdentifier("train.timer.toggle")
                    }
                    if editing {
                        Button("Record as a HIIT workout") {
                            model.setup(TrainingLaunch(sport: "HIIT", gps: false, interval: timer.plan))
                        }.frame(minHeight: 44)
                    }
                }.padding(16)
            }
            .modifier(TrainingDisplayAwake(running: timer.running))
            .navigationTitle("Intervals")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        if timer.running { confirm = true } else { model.minimize() }
                    }
                }.plainChrome()
            }
            .confirmationDialog("Stop this timer?", isPresented: $confirm, titleVisibility: .visible) {
                Button("Stop", role: .destructive) { model.minimize() }
            }
            .task(id: scenePhase == .active ? timer.started : nil) {
                guard scenePhase == .active, let start = timer.started else { return }
                tick = .now
                _ = timer.advance(from: tick, to: tick)
                while !Task.isCancelled && timer.started == start {
                    let offset = timer.elapsed(at: tick).truncatingRemainder(dividingBy: 1)
                    do { try await Task.sleep(for: .seconds(1 - offset)) } catch { return }
                    guard !Task.isCancelled, scenePhase == .active, timer.started == start else { return }
                    let previous = tick
                    tick = .now
                    if let cue = timer.advance(from: previous, to: tick) {
                        model.timerCue(cue)
                    } else if model.index.haptics, let phase = timer.plan.phase(at: timer.elapsed(at: tick)),
                        phase.remaining <= 3
                    {
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
            }
        }

        private func dial(_ phase: TrainingInterval.Phase?) -> some View {
            let accent = phase?.title == "Recover" ? Ink.secondary : Ink.zones[1]
            let progress = phase.map { Double($0.remaining) / Double($0.duration) } ?? 1
            return ZStack {
                Circle().stroke(Ink.rule, lineWidth: 12)
                Circle().trim(from: 0, to: progress).stroke(accent, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 8) {
                    Kicker(phase?.title ?? "Complete", accent)
                    Text(Units.clock(Double(phase?.remaining ?? 0)))
                        .font(.system(size: 54, weight: .medium)).monospacedDigit()
                    Text("Round \(phase?.round ?? timer.plan.rounds) of \(timer.plan.rounds)")
                        .font(.subheadline).foregroundStyle(Ink.secondary)
                }.lineLimit(1).minimumScaleFactor(0.6).padding(16)
            }.aspectRatio(1, contentMode: .fit).frame(maxWidth: 242).padding(.vertical, 12)
        }
    }
#endif
