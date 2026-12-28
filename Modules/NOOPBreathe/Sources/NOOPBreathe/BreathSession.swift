#if os(iOS)
import AVFAudio
import Foundation
import NOOPLogic
import NOOPPipeline
import Observation
import UIKit

typealias Pulse = @MainActor () -> SignalPoint?
typealias Cue = @MainActor () -> Void

@MainActor @Observable
final class BreathSession {
    let ledger: BreathLedger
    let pulse: Pulse
    let wristCue: Cue
    var mode = Mode.breathe
    var rhythm = Rhythm.coherence
    var minutes = 10
    var full = false
    var vibration = true
    var audio = false
    var wrist = false
    var plan: Plan?
    var time = ActiveTime()
    var records: [BreathRecord] = []
    var locked: Calibration?
    private(set) var prior: Calibration?
    private(set) var reviewing = false
    var canLoad = false
    var result: BreathRecord?
    var error: String?
    var saving = false
    var liveHRV: Double?
    var tempo: Double?
    var tick = ContinuousClock.now
    @ObservationIgnored private var current: BreathRun?
    @ObservationIgnored private var window = Date()
    @ObservationIgnored private var previousIdle: Bool?
    @ObservationIgnored private var cueTask: Task<Void, Never>?
    @ObservationIgnored private var liveTask: Task<Void, Never>?
    @ObservationIgnored private var cues = Cues()
    @ObservationIgnored private var started = false
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var loading = false

    init(session: SourceSession, pulse: @escaping Pulse, wristCue: @escaping Cue) {
        ledger = BreathLedger(session: session)
        self.pulse = pulse
        self.wristCue = wristCue
    }

    func load(more: Bool = false) async {
        guard !loading, more || !loaded else { return }
        loading = true
        defer { loading = false }
        do {
            let values = try await ledger.read(after: more ? records.last?.storageKey ?? "" : "")
            locked = try await ledger.pace()
            if !more, locked == nil { prior = try? await ledger.priorPace() }
            records = more ? records + values : values
            canLoad = values.count == 16
            loaded = true
        } catch { self.error = "Couldn’t open your breathing history." }
    }

    func review(_ value: Calibration, use: Bool) async {
        guard prior == value, current == nil, !started, !saving, !reviewing else { return }
        reviewing = true
        defer { reviewing = false }
        do {
            try await ledger.review(value, use: use)
            prior = nil
            locked = try await ledger.pace()
            if use, let locked, locked == value {
                rhythm = .personal(locked.pace)
                mode = .breathe
            }
        } catch {
            prior = nil
            self.error = "Reopen Breathe to check the saved pace for this WHOOP."
        }
    }

    func start() async {
        guard current == nil, !started, !saving, !reviewing else { return }
        started = true
        let request = generation
        defer { started = false }
        error = nil
        do { try await ledger.session.check() }
        catch { self.error = "Reopen Breathe for your current WHOOP."; return }
        guard !Task.isCancelled, request == generation, UIApplication.shared.applicationState == .active else { return }
        if mode == .calm, Plan.target(pulse: Plan.fresh(pulse(), now: .now, calm: true), elapsed: 0) == nil {
            error = "Calm me needs a current WHOOP reading between 61 and 120 bpm."
            return
        }
        let value = Plan(mode: mode, rhythm: rhythm, minutes: minutes, full: full)
        plan = value
        current = BreathRun(plan: value, start: Date())
        result = nil
        time = ActiveTime()
        resume()
    }

    func pause() {
        generation &+= 1
        guard let plan, !time.paused, current != nil else { return }
        let elapsed = min(plan.limit ?? .infinity, time.seconds())
        let duration = max(0, elapsed - time.base)
        if duration > 0 { current?.windows.append(.init(start: window, duration: duration)) }
        time.base = elapsed
        time.paused = true
        clearTasks()
    }

    func resume() {
        guard let plan, current != nil, cueTask == nil else { return }
        previousIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        time.origin = .now
        time.paused = false
        window = .now
        if audio && (plan.mode != .breathe || !plan.rhythm.phases.isEmpty) {
            do { try cues.prepare() }
            catch { self.error = "Audio is unavailable. Visual pacing is still on." }
        }

        cueTask = Task { [weak self] in
            while !Task.isCancelled, let self {
                let elapsed = self.time.seconds()
                if let limit = plan.limit, elapsed >= limit { self.finish(); return }
                let delay: Double
                if plan.mode == .calm {
                    let bpm = Plan.fresh(self.pulse(), now: .now, calm: true)
                    guard let target = Plan.target(pulse: bpm, elapsed: elapsed) else {
                        if bpm == nil { self.error = "Calm me ended when the heart rate signal stopped." }
                        self.finish()
                        return
                    }
                    self.tempo = target
                    self.tick = .now
                    delay = 60 / target
                    self.cues.play(.inhale, haptic: self.vibration)
                } else {
                    let position = plan.position(elapsed)
                    delay = min(position.remaining, (plan.limit ?? .infinity) - elapsed)
                    if position.phase.action != .rest {
                        self.cues.play(position.phase.action, haptic: self.vibration)
                        if self.wrist, position.phase.action == .inhale {
                            do { try await self.ledger.session.check() }
                            catch { if !Task.isCancelled { self.pause() }; return }
                            guard !Task.isCancelled else { return }
                            self.wristCue()
                        }
                    }
                }
                let remaining = max(0.01, elapsed + delay - self.time.seconds())
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
            }
        }
        liveTask = Task { [weak self] in
            var count = 0
            while !Task.isCancelled, let self {
                let now = Date()
                if let reading = self.pulse(), reading.at >= self.window,
                   Plan.fresh(reading, now: now, calm: plan.mode == .calm) != nil {
                    self.current?.observe(reading)
                }
                if count > 0 && count.isMultiple(of: 10) {
                    do {
                        let recent = try await self.ledger.rolling(since: self.window, now: now)
                        guard !Task.isCancelled else { return }
                        self.liveHRV = recent
                    } catch {
                        guard !Task.isCancelled else { return }
                        self.error = "Check your active WHOOP and reopen Breathe."
                        self.pause()
                        return
                    }
                }
                count += 1
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    func finish() {
        pause()
        guard let active = current else { return }
        let elapsed = time.base
        current = nil
        plan = nil
        wrist = false
        guard elapsed >= 1 else { return }
        saving = true
        Task { [weak self, ledger] in
            defer { self?.saving = false }
            do {
                let record = try await ledger.finish(active, seconds: elapsed, now: Date())
                self?.result = record
                self?.records.insert(record, at: 0)
                if let calibration = record.calibration { self?.locked = calibration; self?.prior = nil }
            } catch { self?.error = "Couldn’t save this session. Check your active WHOOP and storage." }
        }
    }

    func clearTasks() {
        cueTask?.cancel()
        liveTask?.cancel()
        cueTask = nil
        liveTask = nil
        liveHRV = nil
        tempo = nil
        if let previousIdle { UIApplication.shared.isIdleTimerDisabled = previousIdle }
        previousIdle = nil
        cues.stop()
    }
}

/// Short nonmusical interface cues. The ambient category respects the silent switch.
@MainActor
private final class Cues {
    private let feedback = UIImpactFeedbackGenerator(style: .soft)
    private var high: AVAudioPlayer?
    private var low: AVAudioPlayer?
    private var prior: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func prepare() throws {
        let session = AVAudioSession.sharedInstance()
        guard session.category == .ambient || session.category == .soloAmbient else { throw CocoaError(.featureUnsupported) }
        prior = (session.category, session.mode, session.categoryOptions)
        do {
            try session.setCategory(.ambient)
            try session.setActive(true)
            high = try Self.sound(560)
            low = try Self.sound(340)
        } catch { stop(); throw error }
    }

    func play(_ action: Phase.Action, haptic: Bool) {
        if haptic { feedback.impactOccurred(intensity: action == .inhale ? 0.9 : 0.45) }
        let player = action == .inhale ? high : low
        player?.currentTime = 0
        player?.play()
    }

    func stop() {
        high?.stop()
        low?.stop()
        high = nil
        low = nil
        if let prior {
            let session = AVAudioSession.sharedInstance()
            if session.category == .ambient {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try? session.setCategory(prior.0, mode: prior.1, options: prior.2)
            }
        }
        prior = nil
    }

    private static func sound(_ frequency: Double) throws -> AVAudioPlayer {
        var wav = Data()
        func tag(_ value: String) { wav.append(contentsOf: value.utf8) }
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0) } }
        let rate = 24_000, count = 3600
        tag("RIFF"); add(UInt32(36 + count * 2)); tag("WAVEfmt "); add(UInt32(16))
        add(UInt16(1)); add(UInt16(1)); add(UInt32(rate)); add(UInt32(rate * 2))
        add(UInt16(2)); add(UInt16(16)); tag("data"); add(UInt32(count * 2))
        for i in 0..<count {
            let envelope = sin(Double.pi * Double(i) / Double(count))
            let wave = sin(2 * Double.pi * frequency * Double(i) / Double(rate))
            add(Int16(6000 * envelope * envelope * wave))
        }
        let player = try AVAudioPlayer(data: wav)
        player.prepareToPlay()
        return player
    }
}
#endif
