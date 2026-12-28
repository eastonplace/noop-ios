#if os(iOS)
import AVFAudio

@MainActor
final class VoiceOutput {
    private var speaker: AVSpeechSynthesizer?

    func read(_ text: String) {
        if speaker?.isSpeaking == true { stop(); return }
        let speaker = AVSpeechSynthesizer()
        self.speaker = speaker
        let item = AVSpeechUtterance(string: text)
        item.voice = AVSpeechSynthesisVoice(language: "en-US")
        speaker.speak(item)
    }

    func stop() {
        speaker?.stopSpeaking(at: .immediate)
        speaker = nil
    }
}
#endif
