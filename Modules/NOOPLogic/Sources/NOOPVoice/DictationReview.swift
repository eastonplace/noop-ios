#if os(iOS)
import SwiftUI
import AVFAudio

/// Present only in response to a mic tap. The draft changes at one explicit
/// action, and only the host can save the journal or submit a question.
public struct DictationReview: View {
    private let target: DictationTarget
    @Binding private var draft: String
    @State private var voice = Capture()
    @State private var discarding = false
    @State private var attempt = UUID()
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss

    public init(_ target: DictationTarget, text: Binding<String>) {
        self.target = target
        _draft = text
    }

    public var body: some View {
        let phase = voice.take.phase
        let merged = phase == .review ? target.appending(voice.take.text, to: draft) : nil
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(phase == .review ? "Review transcript" : "Dictation")
                    .font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Cancel") {
                    voice.stop("Recording stopped.")
                    if voice.take.hasWords { discarding = true } else { dismiss() }
                }
            }
            if phase == .review {
                if let notice = voice.take.notice { Text(notice).foregroundStyle(.secondary) }
                if voice.take.hasWords && merged == nil {
                    Text("This would exceed Coach’s question limit. Shorten the transcript to add it.")
                }
                TextEditor(text: Binding(get: { voice.take.text }, set: { voice.take.text = $0 }))
                    .scrollContentBackground(.hidden)
                    .accessibilityLabel("Transcript")
                    .accessibilityIdentifier("dictation.transcript")
                if voice.take.hasWords {
                    Button(target == .journal ? "Add to note" : "Add to question", systemImage: "plus") {
                        guard let merged = target.appending(voice.take.text, to: draft) else { return }
                        draft = merged
                        dismiss()
                    }
                    .disabled(merged == nil)
                    .accessibilityIdentifier("dictation.add")
                } else {
                    Button("Try again", systemImage: "mic") {
                        voice.take = Transcript()
                        attempt = UUID()
                    }
                }
            } else {
                if phase == .listening {
                    Button("Stop recording", systemImage: "stop.circle.fill") { voice.finish() }
                } else {
                    HStack {
                        ProgressView()
                        Text(phase == .finishing ? "Finishing…" : "Getting ready…")
                    }
                }
                ScrollView {
                    Text(voice.take.hasWords ? voice.take.text : phase == .listening ? "Listening…" : "")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(voice.take.hasWords ? .primary : .secondary)
                }
            }
            Text("On this iPhone only · 1 min per recording").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.ignoresSafeArea())
        .buttonStyle(VoiceAction())
        .confirmationDialog("Discard transcript?", isPresented: $discarding, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { dismiss() }
            Button("Keep reviewing", role: .cancel) {}
        }
        .preferredColorScheme(.dark)
        .tint(.white)
        .privacySensitive()
        .interactiveDismissDisabled(voice.take.token != nil || voice.take.hasWords)
        .task(id: attempt) { if voice.take.phase == .idle { await voice.authorize() } }
        .onChange(of: scene == .active && phase == .ready) { _, ready in if ready { voice.listen() } }
        .onChange(of: scene) { _, state in
            if state == .background || (state == .inactive && voice.take.phase == .listening) {
                voice.stop("Recording interrupted. Check the transcript.")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            voice.stop("Recording interrupted. Check the transcript.")
        }
        .onDisappear { voice.stop() }
    }
}

private struct VoiceAction: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).frame(minHeight: 44)
            .opacity(enabled ? configuration.isPressed ? 0.55 : 1 : 0.4)
    }
}
#endif
