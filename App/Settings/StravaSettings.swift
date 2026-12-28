import SwiftUI
import NOOPLogic
import NOOPPipeline
import NOOPStorage

struct StravaSettings: View {
    @Environment(Hub.self) private var hub
    @Environment(\.locale) private var locale
    @Environment(\.dynamicTypeSize) private var type
    @State private var clientID = ""
    @State private var secret = ""
    @State private var confirmation: Confirmation?

    private var sharing: StravaSharing { hub.strava }

    var body: some View {
        SettingsList {
            if sharing.differentOwner {
                overview("Linked to another WHOOP", detail: "Switch to that history to change sharing or disconnect.")
            } else {
                if let message = sharing.message {
                    Text(message).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                if sharing.unreadableRegistration {
                    Section {
                        Button("Remove saved connection", role: .destructive) { confirmation = .forget }
                            .disabled(sharing.busy)
                            .accessibilityIdentifier("strava.forget")
                    } footer: {
                        SettingsHint("Remove this iPhone’s saved sign-in, then revoke access in Strava under My Apps.")
                    }
                } else if sharing.signingIn {
                    Section {
                        if sharing.signInPhase == .saving {
                            ProgressView("Saving connection…")
                        } else {
                            ProgressView("Waiting for Strava…")
                            Button("Cancel sign-in", role: .cancel) { sharing.cancelSignIn() }
                        }
                    }
                } else if sharing.connected {
                    connected
                } else if sharing.available {
                    setup
                } else {
                    overview("Connect your WHOOP", detail: "Use your original library to share new runs with Strava.")
                }
            }
            Section {
                NavigationLink("Privacy & data") { StravaPrivacy().plainBackButton() }
                    .accessibilityIdentifier("strava.privacy")
                if sharing.connected && !sharing.differentOwner && !sharing.signingIn {
                    Button("Disconnect Strava", role: .destructive) { confirmation = .disconnect }
                        .disabled(sharing.busy)
                        .accessibilityIdentifier("strava.disconnect")
                }
            }
        }
        .navigationTitle("Strava")
        .scrollDismissesKeyboard(.interactively)
        .privacySensitive()
        .onDisappear { clearFields() }
        .onChange(of: hub.source?.token) { _, _ in clearFields(); confirmation = nil }
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            Button(action.button, role: .destructive) { confirm(action) }
            Button("Cancel", role: .cancel) {}
        } message: { action in Text(action.detail) }
    }

    private func overview(_ title: String, detail: String) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.title2.weight(.medium)).accessibilityAddTraits(.isHeader)
                Text(detail).font(.subheadline).foregroundStyle(Palette.soft)
                    .fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !type.isAccessibilitySize { SportArtwork(sport: "Running", dimension: 55) }
        }.padding(.vertical, 6)
    }

    @ViewBuilder private var setup: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 20) {
                    Image("NOOPMark").resizable().scaledToFit().frame(width: 78, height: 58).accessibilityLabel("NOOP")
                    Divider().frame(height: 28)
                    Image("StravaCompatible").renderingMode(.original).accessibilityLabel("Compatible with Strava")
                }.frame(maxWidth: .infinity)
                Text("Share new outdoor and treadmill runs. You choose when sharing starts.")
                    .font(.subheadline).foregroundStyle(Palette.soft).fixedSize(horizontal: false, vertical: true)
            }
        }
        Section {
            if let url = URL(string: "https://www.strava.com/settings/api") {
                Link(destination: url) {
                    HStack {
                        Text("Open Strava API settings")
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.footnote.weight(.medium))
                    }.foregroundStyle(Color(hex: 0xFC5200))
                }
            }
            LabeledContent("Callback domain") {
                Text("localhost").foregroundStyle(Palette.ink).textSelection(.enabled)
            }.font(.subheadline)
        } header: {
            Text("1  ·  Register your app")
        } footer: {
            SettingsHint("Create a personal app with a Strava subscription. Use localhost for the callback domain.")
        }
        Section {
            LabeledContent("Client ID") {
                TextField("Required", text: $clientID, prompt: Text("Required").foregroundStyle(Palette.faint))
                    .keyboardType(.numberPad)
                    .accessibilityLabel("Client ID").accessibilityIdentifier("strava.clientID")
                    .multilineTextAlignment(.trailing)
            }
            LabeledContent("Client secret") {
                SecureField("Required", text: $secret, prompt: Text("Required").foregroundStyle(Palette.faint))
                    .keyboardType(.asciiCapable)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("Client secret").accessibilityIdentifier("strava.secret")
                    .multilineTextAlignment(.trailing)
            }
            if !clientID.isEmpty, !secret.isEmpty, StravaClient(id: clientID, secret: secret) == nil {
                SettingsHint("Check the numeric client ID and client secret in Strava API settings.")
            }
        } header: {
            Text("2  ·  Enter your app details")
        } footer: {
            SettingsHint("Copy both values from Strava. NOOP keeps them in this iPhone’s Keychain.")
        }
        Section {
            Button {
                guard let client = StravaClient(id: clientID, secret: secret) else { return }
                clearFields()
                let owner = hub.source?.token
                Task {
                    guard owner == hub.source?.token, !hub.changingSource else { return }
                    await sharing.connect(client)
                }
            } label: {
                Image("StravaConnect").renderingMode(.original)
                    .resizable().scaledToFit().frame(maxWidth: 237, maxHeight: 48)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Connect with Strava")
            .disabled(sharing.busy || StravaClient(id: clientID, secret: secret) == nil)
            .accessibilityIdentifier("strava.authorize")
        } footer: {
            SettingsHint("Auto-post, GPS and heart rate start off. NOOP requests Only Me for new uploads.")
        }
    }

    private func clearFields() {
        clientID = ""
        secret = ""
    }

    @ViewBuilder private var connected: some View {
        Section {
            overview(sharing.reconnectNeeded ? "Sign-in needed" : "Connected",
                     detail: sharing.lastPosted.map { "Last upload confirmed " + stamp($0, inSentence: true) }
                        ?? "No confirmed uploads yet.")
            if !sharing.available {
                SettingsHint("Reconnect your WHOOP to change sharing. You can still disconnect Strava here.")
            } else if sharing.reconnectNeeded {
                SettingsHint("Sign in to the same Strava account to resume pending uploads with your existing choices.")
                Button("Authorize again") { Task { await sharing.reconnect() } }
                    .disabled(sharing.busy)
                    .accessibilityIdentifier("strava.reconnect")
            }
            control("Auto-post new runs", .automatic)
                .accessibilityIdentifier("strava.automatic")
        } footer: {
            SettingsHint("Only new runs recorded in NOOP. For treadmill runs, enter the distance when you finish or share recorded heart rate.")
            if sharing.damagedQueue {
                SettingsHint("NOOP couldn’t read some pending uploads. Those runs stay in Train. Turn off Auto-post to clear all pending uploads.")
            }
        }
        Section {
            NOOPChoice("Who can see runs", selection: binding(.useStravaVisibility), options: [false, true]) {
                $0 ? "Strava default" : "Only Me"
            }
            .tint(Palette.ink)
            .accessibilityIdentifier("strava.visibility")
            .disabled(disabled(.useStravaVisibility))
            control("GPS route", .route).accessibilityIdentifier("strava.route")
            control("Heart rate", .heart).accessibilityIdentifier("strava.heart")
        } header: {
            Text("What to share")
        } footer: {
            SettingsHint(sharing.choices.enabled(.useStravaVisibility)
                ? "Your Strava settings may make runs and shared routes public."
                : "NOOP requests Only Me. Check visibility in Strava before sharing a route.")
            if sharing.choices.enabled(.heart) {
                SettingsHint("Heart rate samples are about 10 seconds apart.")
            }
        }
        if !sharing.posts.isEmpty {
            Section {
                ForEach(sharing.posts) { post in pending(post) }
            } header: {
                HStack {
                    Text("Pending runs · \(sharing.posts.count)")
                    Spacer()
                    Button("Refresh") { sharing.refresh() }
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink)
                        .frame(minHeight: 44)
                        .disabled(sharing.busy || !sharing.available || sharing.reconnectNeeded)
                }
            } footer: {
                SettingsHint("Removing an upload keeps your run in Train.")
            }
        }
    }

    private func control(_ title: String, _ choice: RunPermissions.Choice) -> some View {
        Toggle(title, isOn: binding(choice)).disabled(disabled(choice))
    }

    private func disabled(_ choice: RunPermissions.Choice) -> Bool {
        sharing.busy || !sharing.available || (sharing.reconnectNeeded && !sharing.choices.enabled(choice))
    }

    private func binding(_ choice: RunPermissions.Choice) -> Binding<Bool> {
        Binding(get: { sharing.choices.enabled(choice) }, set: { enabled in
            if choice == .automatic && !enabled && !sharing.posts.isEmpty { confirmation = .stop }
            else {
                let owner = hub.source?.token
                Task {
                    guard owner == hub.source?.token, !hub.changingSource else { return }
                    await sharing.change(choice, to: enabled)
                }
            }
        })
    }

    private func stamp(_ date: Date, inSentence: Bool = false) -> String {
        let time = date.formatted(.dateTime.hour().minute().showingTime(in: locale))
        if Calendar.current.isDateInToday(date) { return (inSentence ? "today" : "Today") + " at " + time }
        if Calendar.current.isDateInYesterday(date) { return (inSentence ? "yesterday" : "Yesterday") + " at " + time }
        return date.formatted(.dateTime.month(.abbreviated).day().hour().minute().showingTime(in: locale))
    }

    private func pending(_ post: RunPost) -> some View {
        FlexibleRow {
            VStack(alignment: .leading, spacing: 4) {
                Text(stamp(post.start)).font(.subheadline.weight(.medium))
                SettingsHint(status(post))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            Button {
                confirmation = .remove(post)
            } label: {
                Text("Remove").font(.subheadline).frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Remove pending run from " + stamp(post.start))
            .disabled(sharing.busy)
        }.padding(.vertical, 4)
    }

    private func status(_ post: RunPost) -> String {
        switch post.state {
        case .queued, .processing:
            if sharing.reconnectNeeded { return "Waiting for authorization" }
            let date = post.wakeDate(limit: sharing.account?.limitedUntil)
            if case .processing = post.state {
                return date.map { "Checking " + stamp($0, inSentence: true) } ?? "Processing on Strava"
            }
            return date.map { "Retry " + stamp($0, inSentence: true) } ?? "Waiting to upload"
        case .sending: return sharing.reconnectNeeded ? "Waiting for authorization" : "Sending when connected"
        case .review(.uncertain): return "Check Strava for this run. NOOP couldn’t confirm delivery and won’t resend it."
        case .review(.rejected): return "Couldn’t post this run. NOOP won’t retry it."
        case .review(.missingSamples): return "No upload. This run had no distance and too few shared measurements."
        case .review(.expired): return "The seven-day upload window has closed."
        }
    }

    private enum Confirmation {
        case disconnect, forget, stop, remove(RunPost)
        var title: String {
            switch self {
            case .disconnect: "Disconnect Strava?"
            case .forget: "Remove this saved connection?"
            case .stop: "Stop posting and clear pending runs?"
            case .remove: "Remove this pending run?"
            }
        }
        var button: String {
            switch self {
            case .disconnect: "Disconnect"
            case .forget: "Remove connection"
            case .stop: "Turn off and clear"
            case .remove: "Remove"
            }
        }
        var detail: String {
            let effect = switch self {
            case .disconnect: "This clears Strava credentials and pending uploads from this iPhone."
            case .forget: "This removes the saved sign-in and clears pending uploads only for the selected WHOOP history. Other histories keep their local records."
            case .stop: "New runs will stay in NOOP."
            case .remove: "NOOP will stop the transfer or status checks. Your workout stays in Train."
            }
            return effect + " A run may already have reached Strava or still finish uploading. Check Strava for posted runs."
        }
    }

    private func confirm(_ action: Confirmation) {
        let owner = hub.source?.token
        Task {
            guard owner == hub.source?.token, !hub.changingSource, !sharing.differentOwner,
                  !sharing.busy else { return }
            switch action {
            case .forget: await sharing.forgetUnreadable()
            case .disconnect: await sharing.disconnect()
            case .stop: await sharing.change(.automatic, to: false)
            case .remove(let post): await sharing.remove(post)
            }
        }
    }
}

private struct StravaPrivacy: View {
    var body: some View {
        SettingsList {
            Section {
                Text("After you connect Strava, NOOP can share runs you start with Auto-post turned on.")
                    .font(.subheadline)
                SettingsHint("NOOP checks upload status and never downloads your Strava activity history.")
            } header: {
                Text("When sharing starts")
            }
            Section {
                item("Run details", "NOOP sends a FIT file directly to Strava with the run type, timestamps, pauses and recorded distance.")
                item("Optional measurements", "You choose outdoor GPS routes and heart rate separately. Heart rate samples are about 10 seconds apart and may miss short peaks.")
                item("Changing permissions", "Adding data applies only to future runs. Turning it off also limits queued runs. Uploads in progress may still finish.")
                Link("Strava privacy policy", destination: URL(string: "https://www.strava.com/legal/privacy")!)
            } header: {
                Text("What leaves this iPhone")
            } footer: {
                SettingsHint("Strava may monitor and collect API usage to run, support and improve its services.")
            }
            Section("Access and removal") {
                item("On this iPhone", "NOOP stores your connection, athlete ID and access tokens in Keychain. Disconnecting clears them and pending uploads. Your workouts stay in NOOP.")
                item("On Strava", "View, export or delete posted runs in Strava. You can also revoke NOOP’s access there.")
                if let url = URL(string: "https://www.strava.com/settings/apps") {
                    Link("Manage connected apps on Strava", destination: url)
                }
            }
        }.navigationTitle("Privacy & data")
    }

    private func item(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.subheadline.weight(.medium)).accessibilityAddTraits(.isHeader)
            SettingsHint(detail)
        }.padding(.vertical, 4)
    }
}
