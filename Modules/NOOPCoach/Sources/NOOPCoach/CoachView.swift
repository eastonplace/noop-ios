#if os(iOS)
import SwiftUI
import AVFAudio
import NOOPPipeline
import NOOPLogic
import NOOPVoice
import NOOPTraining

enum Ink {
    static let canvas = Color.black
    static let muted = Color(white: 0.69)
    static let line = Color(white: 0.22)
}

struct CoachRule: View {
    @Environment(\.displayScale) private var scale
    var body: some View {
        Ink.line.frame(height: 1 / scale).accessibilityHidden(true)
    }
}

struct CoachMessage: View {
    let title, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.title3.weight(.medium)).accessibilityAddTraits(.isHeader)
            Text(detail).font(.subheadline).foregroundStyle(Ink.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 12)
    }
}

struct CoachActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.black)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Color.white, in: Capsule())
            .opacity(!enabled ? 0.48 : configuration.isPressed ? 0.75 : 1)
    }
}

private enum Panel: Identifiable {
    case privacy, history, tools, routine(RoutineDraft)
    var id: String {
        switch self {
        case .privacy: "privacy"
        case .history: "history"
        case .tools: "tools"
        case .routine(let draft): draft.id.uuidString
        }
    }
}

/// Present inside a NavigationStack. The host owns routing after dismissal.
public struct CoachView: View {
    @Environment(\.locale) private var locale
    private let initialQuestion: @MainActor () -> String?
    private let onRoute: @MainActor (ExternalRoute) -> Void
    private let routeAvailable: @MainActor (ExternalRoute) -> Bool
    @State private var model: ConversationModel
    @State private var panel: Panel?
    @State private var voice = VoiceOutput()
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase

    public init(session: SourceSession, date: Date, training: TrainingModel? = nil, clock: DayClock = .init(),
                initialQuestion: @escaping @MainActor () -> String? = { nil },
                onPrivacyChange: @escaping @MainActor () -> Void = {},
                routeAvailable: @escaping @MainActor (ExternalRoute) -> Bool = { _ in true },
                onRoute: @escaping @MainActor (ExternalRoute) -> Void) {
        _model = State(initialValue: ConversationModel(session: session, date: date, training: training, clock: clock,
                                                        onPrivacyChange: onPrivacyChange))
        self.initialQuestion = initialQuestion
        self.onRoute = onRoute
        self.routeAvailable = routeAvailable
    }

    public var body: some View {
        Group {
            if model.loading { ProgressView("Opening Coach") }
            else if model.unavailable {
                CoachMessage(title: "Coach unavailable", detail: model.notice ?? "Check the selected strap.")
                    .padding(.horizontal)
            } else { chat }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Ink.canvas.ignoresSafeArea())
        .toolbarBackground(.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationTitle("Coach")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Close", systemImage: "xmark") { close() }
            }.plainChrome()
            ToolbarItem(placement: .topBarTrailing) {
                Button("Chats") { show(.history) }
                    .disabled(model.busy)
            }.plainChrome()
            ToolbarItem(placement: .topBarTrailing) {
                NOOPMenu("Coach options") {
                    NOOPOption("New chat") { voice.stop(); model.select() }
                    if !model.thread.messages.isEmpty {
                        ShareLink(item: model.thread.transcript, subject: Text(model.thread.title)) {
                            Label("Share transcript", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                    }
                    NOOPOption("Questions") { show(.tools) }
                    NOOPOption("Coach privacy") { show(.privacy) }
                } label: { Label("Coach options", systemImage: "ellipsis") }
                .disabled(model.busy)
            }.plainChrome()
        }
        .tint(Color.white)
        .preferredColorScheme(.dark)
        .privacySensitive()
        .onChange(of: locale, initial: true) { _, value in model.locale = value }
        .task {
            await model.load()
            await model.offerDraft(initialQuestion)
        }
        .onDisappear { voice.stop(); model.cancel() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)) { _ in
            voice.stop()
        }
        .onChange(of: phase) { _, state in
            if state == .active { Task { await model.verify() } }
            else { voice.stop(); model.cancel() }
        }
        .sheet(item: $panel) { choice in
            NavigationStack {
                switch choice {
                case .privacy: PrivacyPanel(model: model)
                case .history: HistoryPanel(model: model)
                case .tools: ToolPanel { question in panel = nil; model.submit(question) }
                case .routine(let draft): RoutinePanel(model: model, draft: draft)
                }
            }
            .presentationBackground(.black)
            .preferredColorScheme(.dark)
            .tint(.white)
        }
    }

    private var chat: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if model.thread.messages.isEmpty {
                        Welcome(model: model, openPrivacy: { show(.privacy) }, ask: submit)
                    }
                    ForEach(model.thread.messages) { message in
                        ConversationTurn(message: message, allowActions: !model.thread.legacy && !model.busy,
                               saved: message.body.routine.map { model.savedRoutines.contains($0.id) } == true,
                               showLink: message.body.destination.map { routeAvailable($0.route) } ?? false,
                               read: voice.read, route: route, review: { show(.routine($0)) })
                    }
                    if let partial = model.preview {
                        ConversationTurn(message: partial, allowActions: false, saved: false, read: voice.read,
                               route: route, review: { _ in })
                    }
                    if let status = model.pending {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(status).font(.subheadline).foregroundStyle(Ink.muted)
                        }
                    } else if let last = model.thread.messages.last, let next = last.body.prompt, !model.thread.legacy {
                        Button(next) { submit(next) }.buttonStyle(.plain).font(.callout.weight(.medium)).frame(minHeight: 44)
                    }
                    if let notice = model.notice {
                        Text(notice).font(.callout).foregroundStyle(Ink.muted).accessibilityLabel("Notice. \(notice)")
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: model.thread.messages.last?.id, initial: true) { _, _ in
                if !model.thread.messages.isEmpty { scroll.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: model.preview?.body.text) { _, _ in scroll.scrollTo("bottom", anchor: .bottom) }
            .onChange(of: focused) { _, value in
                if value && !model.thread.messages.isEmpty { scroll.scrollTo("bottom", anchor: .bottom) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.thread.legacy {
                Button("New chat", systemImage: "square.and.pencil") { model.select() }
                    .buttonStyle(CoachActionStyle()).padding(.horizontal, 20)
            } else {
                Composer(model: model, voice: voice, focused: $focused,
                         openPrivacy: { show(.privacy) }, send: { submit(nil) })
            }
        }
    }

    private func submit(_ prompt: String?) {
        voice.stop()
        focused = false
        model.submit(prompt)
    }
    private func show(_ page: Panel) {
        voice.stop()
        focused = false
        panel = page
    }
    private func close() {
        voice.stop()
        model.cancel()
        dismiss()
    }
    private func route(_ target: Destination) {
        Task {
            await model.verify()
            guard !model.unavailable else { return }
            close()
            onRoute(target.route)
        }
    }
}

private struct Welcome: View {
    let model: ConversationModel
    let openPrivacy: () -> Void
    let ask: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.date, format: .dateTime.weekday(.wide).month().day()).environment(\.timeZone, model.clock.calendar.timeZone)
                    .font(.footnote).foregroundStyle(Ink.muted)
                Text(model.preferences.personal ? "Ask about your day" : "Explore your scores")
                    .font(.title).accessibilityAddTraits(.isHeader)
            }
            if !model.preferences.personal {
                Button(action: openPrivacy) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Ask how a score works, or choose which WHOOP readings Coach can use for personal answers.")
                            .foregroundStyle(Ink.muted).font(.subheadline)
                        HStack(spacing: 6) {
                            Text("Review privacy").font(.subheadline.weight(.medium))
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(Ink.muted)
                                .accessibilityHidden(true)
                        }.frame(minHeight: 44)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("coach.privacy")
            }
            VStack(alignment: .leading, spacing: 0) {
                CoachRule()
                ForEach(model.suggestions, id: \.self) { item in
                    Button { ask(item) } label: {
                        HStack {
                            Text(item).font(.callout).multilineTextAlignment(.leading)
                            Spacer(minLength: 12)
                            Image(systemName: "arrow.up.right").font(.footnote).foregroundStyle(Ink.muted)
                                .accessibilityHidden(true)
                        }.padding(.vertical, 15).frame(minHeight: 50).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityHint("Ask Coach")
                    CoachRule()
                }
            }
        }
    }
}

private struct Composer: View {
    @Bindable var model: ConversationModel
    let voice: VoiceOutput
    @State private var dictating = false
    let focused: FocusState<Bool>.Binding
    let openPrivacy: () -> Void
    let send: () -> Void

    private var canSend: Bool {
        model.working || (!model.busy && !model.composer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .bottom, spacing: 4) {
                Button {
                    voice.stop()
                    focused.wrappedValue = false
                    dictating = true
                } label: {
                    Image(systemName: "mic").font(.title3).frame(width: 44, height: 44)
                        .contentShape(Rectangle()).foregroundStyle(.white)
                }
                .accessibilityLabel("Dictate on device")
                .accessibilityIdentifier("coach.dictate")
                .disabled(model.busy)
                .sheet(isPresented: $dictating) {
                    DictationReview(.coach, text: $model.composer)
                }
                TextField("Ask Coach", text: $model.composer,
                          prompt: Text("Ask Coach").foregroundColor(Ink.muted),
                          axis: .vertical)
                    .focused(focused)
                    .foregroundStyle(.white)
                    .lineLimit(1...5)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("coach.composer")
                Button {
                    if model.working { model.cancel() }
                    else { send() }
                } label: {
                    Image(systemName: model.working ? "stop.fill" : "arrow.up")
                        .font(.body.weight(.medium)).foregroundStyle(Ink.canvas)
                        .frame(width: 36, height: 36).background(canSend ? Color.white : Color(white: 0.43), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(!canSend)
                .accessibilityLabel(model.working ? "Stop answer" : "Send question")
                .accessibilityIdentifier("coach.send")
            }
            .padding(4)
            .overlay(RoundedRectangle(cornerRadius: 21, style: .continuous).strokeBorder(focused.wrappedValue ? Ink.muted : Ink.line))
            Button(action: openPrivacy) {
                Text(model.preferences.remember ? "On device · Chats saved" : "On device · Temporary chat")
                    .font(.caption).foregroundStyle(Ink.muted)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }.disabled(model.busy).accessibilityHint("Review privacy")
        }.padding(.top, 8).padding(.horizontal, 16).background(Ink.canvas)
    }
}
#endif
