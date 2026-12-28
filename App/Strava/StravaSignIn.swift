import AuthenticationServices
import UIKit

@MainActor
protocol StravaLogin: AnyObject {
    func start(_ client: StravaClient) async throws -> String
    func receive(_ url: URL)
    func cancel()
}

/// Prefer Strava's installed iPhone app. ASWebAuthenticationSession also works without the app.
@MainActor
final class StravaSignIn: NSObject, StravaLogin, ASWebAuthenticationPresentationContextProviding {
    private var state: String?
    private var completion: CheckedContinuation<String, Error>?
    private var browser: ASWebAuthenticationSession?
    private weak var window: UIWindow?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        window ?? ASPresentationAnchor()
    }

    func start(_ client: StravaClient) async throws -> String {
        guard completion == nil else { throw StravaError.callback }
        let key = UUID().uuidString
        let native = client.authorization(state: key, native: true)
        state = key
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                guard !Task.isCancelled else { cancel(); return }
                if UIApplication.shared.canOpenURL(native) {
                    UIApplication.shared.open(native) { [weak self] opened in
                        if !opened { self?.openBrowser(client, state: key) }
                    }
                } else {
                    openBrowser(client, state: key)
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in if self?.state == key { self?.cancel() } }
        }
    }

    private func openBrowser(_ client: StravaClient, state: String) {
        guard self.state == state else { return }
        window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first(where: { $0.activationState == .foregroundActive })?.keyWindow
        guard window != nil else { finish(.failure(StravaError.callback)); return }
        let session = ASWebAuthenticationSession(
            url: client.authorization(state: state, native: false), callbackURLScheme: StravaClient.scheme
        ) { [weak self] url, _ in
            Task { @MainActor in
                guard let self, self.state == state else { return }
                if let url { self.finish(Result { try StravaClient.code(in: url, state: state) }) }
                else { self.cancel() }
            }
        }
        browser = session
        session.presentationContextProvider = self
        if !session.start() { finish(.failure(StravaError.callback)) }
    }

    func receive(_ url: URL) {
        guard let state, StravaClient.matchesReturn(url, state: state) else { return }
        finish(Result { try StravaClient.code(in: url, state: state) })
    }

    func cancel() {
        let session = browser
        finish(.failure(CancellationError()))
        session?.cancel()
    }

    private func finish(_ result: Result<String, Error>) {
        let callback = completion
        completion = nil
        state = nil
        browser = nil
        callback?.resume(with: result)
    }
}
