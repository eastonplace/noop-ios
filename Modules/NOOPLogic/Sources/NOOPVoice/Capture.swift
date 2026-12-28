#if os(iOS)
import Foundation
import Observation
@preconcurrency import AVFoundation
@preconcurrency import Speech

/// The audio callback captures only the request, never main actor state.
private final class AudioSink: @unchecked Sendable {
    let request = SFSpeechAudioBufferRecognitionRequest()
}

@MainActor @Observable
final class Capture {
    var take = Transcript()
    private var engine: AVAudioEngine?
    private var sink: AudioSink?
    private var transcription: SFSpeechRecognitionTask?
    private var timeout: Task<Void, Never>?
    private var recognizer: SFSpeechRecognizer?
    private var original: (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions)?

    func authorize() async {
        guard !Task.isCancelled, let id = take.begin() else { return }
        guard Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil,
              Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            stop("Voice input isn’t enabled in this build.")
            return
        }
        guard let speech = SFSpeechRecognizer(), speech.supportsOnDeviceRecognition else {
            stop("On-device dictation isn’t available for this language. You can type instead.")
            return
        }
        let status = await withCheckedContinuation { callback in
            SFSpeechRecognizer.requestAuthorization { @Sendable result in callback.resume(returning: result) }
        }
        guard id == take.token, !Task.isCancelled else { return }
        let allowed = status == .authorized ? await AVAudioApplication.requestRecordPermission() : false
        guard id == take.token, !Task.isCancelled else { return }
        guard allowed else {
            stop("Allow microphone and speech recognition access in Settings to dictate.")
            return
        }
        recognizer = speech
        take.authorize(id)
    }

    /// The view waits for the foreground after iOS permission dialogs.
    func listen() {
        guard take.phase == .ready, let id = take.token else { return }
        guard let speech = recognizer, speech.isAvailable, speech.supportsOnDeviceRecognition else {
            stop("On-device recognition is unavailable. You can type instead.")
            return
        }
        do {
            let audio = AVAudioSession.sharedInstance()
            original = (audio.category, audio.mode, audio.categoryOptions)
            try audio.setCategory(.record, mode: .measurement, options: [])
            try audio.setActive(true)
            let engine = AVAudioEngine()
            self.engine = engine
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.channelCount > 0 && format.sampleRate > 0 else {
                stop("No microphone is available.")
                return
            }
            let tap = AudioSink()
            tap.request.shouldReportPartialResults = true
            tap.request.requiresOnDeviceRecognition = true
            sink = tap
            take.listen()
            transcription = speech.recognitionTask(with: tap.request) { @Sendable [weak self] result, error in
                let words = result?.bestTranscription.formattedString
                let final = result?.isFinal == true
                let failed = error != nil
                Task { @MainActor in
                    guard let self, id == self.take.token else { return }
                    self.take.receive(words, id: id)
                    if final { self.stop() }
                    else if failed { self.stop("Dictation stopped early. Check the transcript before adding it.") }
                }
            }
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
                tap.request.append(buffer)
            }
            engine.prepare()
            try engine.start()
            timeout = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, self?.take.token == id else { return }
                self?.finish(limit: true)
            }
        } catch {
            stop("Couldn’t start the microphone. You can still type.")
        }
    }

    func finish(limit: Bool = false) {
        guard take.phase == .listening, let id = take.token else { return }
        take.finish(limit: limit)
        releaseMicrophone()
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, self?.take.token == id else { return }
            self?.stop("Only a partial transcript arrived. Check the last words.")
        }
    }

    private func releaseMicrophone() {
        if let sink {
            engine?.stop()
            engine?.inputNode.removeTap(onBus: 0)
            sink.request.endAudio()
        }
        engine = nil
        sink = nil
        if let original {
            let audio = AVAudioSession.sharedInstance()
            try? audio.setActive(false, options: .notifyOthersOnDeactivation)
            try? audio.setCategory(original.0, mode: original.1, options: original.2)
            self.original = nil
        }
    }

    func stop(_ reason: String? = nil) {
        take.stop(reason)
        timeout?.cancel()
        timeout = nil
        releaseMicrophone()
        transcription?.cancel()
        transcription = nil
        recognizer = nil
    }
}
#endif
