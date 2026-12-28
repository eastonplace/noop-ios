import Foundation

/// A personal Strava registration. Neither credential is embedded in the application.
struct StravaClient: Codable, Sendable, Equatable {
    let id: String
    let secret: String

    init?(id: String, secret: String) {
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let number = UInt64(id), number > 0, String(number) == id,
              (1...256).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        self.id = id
        self.secret = key
    }

    static let scheme = "com.eastonplace.noop"
    private static let redirect = scheme + "://localhost/strava"

    func authorization(state: String, native: Bool) -> URL {
        let endpoint = native ? "strava://oauth/mobile/authorize" : "https://www.strava.com/oauth/mobile/authorize"
        var parts = URLComponents(string: endpoint)!
        parts.queryItems = [
            .init(name: "client_id", value: id), .init(name: "redirect_uri", value: Self.redirect),
            .init(name: "response_type", value: "code"), .init(name: "approval_prompt", value: "force"),
            .init(name: "scope", value: "activity:write"), .init(name: "state", value: state)
        ]
        return parts.url!
    }

    static func matchesReturn(_ url: URL, state: String) -> Bool {
        guard !state.isEmpty, url.absoluteString.hasPrefix(redirect + "?"),
              let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        let values = fields.filter { $0.name == "state" }
        return values.count == 1 && values.first?.value == state
    }

    static func code(in url: URL, state: String) throws -> String {
        guard url.absoluteString.hasPrefix(redirect + "?"),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == scheme, parts.host == "localhost", parts.percentEncodedPath == "/strava",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems, !state.isEmpty else { throw StravaError.callback }
        func one(_ key: String) -> String? {
            let values = items.filter { $0.name == key }
            guard values.count == 1 else { return nil }
            return values[0].value
        }
        guard one("state") == state else { throw StravaError.callback }
        guard !items.contains(where: { $0.name == "error" }) else { throw StravaError.denied }
        let scopes = (one("scope") ?? "").split { ", +".contains($0) }
        guard scopes.contains("activity:write") else { throw StravaError.denied }
        guard let code = one("code"), credential(code) else { throw StravaError.callback }
        return code
    }

    static func credential(_ input: String) -> Bool {
        (1...4096).contains(input.utf8.count) && input.utf8.allSatisfy { (33...126).contains($0) }
    }

    func token(code: String) -> URLRequest {
        request(["grant_type": "authorization_code", "code": code])
    }

    func refresh(_ token: String) -> URLRequest {
        request(["grant_type": "refresh_token", "refresh_token": token])
    }

    private func request(_ fields: [String: String]) -> URLRequest {
        var fields = fields
        fields["client_id"] = id
        fields["client_secret"] = secret
        return Self.form("token", fields: fields)
    }

    static func revoke(_ token: String) -> URLRequest {
        form("deauthorize", fields: ["access_token": token])
    }

    // application/x-www-form-urlencoded treats literal '+' differently from URLComponents.
    private static func form(_ endpoint: String, fields: [String: String]) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://www.strava.com/oauth/" + endpoint)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let body = fields.sorted(by: { $0.key < $1.key }).map { key, value in
            key + "=" + (value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")
        }.joined(separator: "&")
        request.httpBody = Data(body.utf8)
        return request
    }
}

enum StravaError: LocalizedError, Equatable {
    case callback, denied, authorize, connection, storage, unreadable, notAvailable, throttle(Date)
    var errorDescription: String? {
        switch self {
        case .callback: "The sign-in link expired or didn’t match. Start again from NOOP."
        case .denied: "Allow activity uploads in Strava to share runs."
        case .authorize: "Check the client ID and secret, then authorize Strava again."
        case .connection: "Couldn’t reach Strava. Check your connection and try again."
        case .storage: "Unlock this iPhone and try again. NOOP couldn’t access the saved connection."
        case .unreadable: "NOOP couldn’t verify this saved connection. Sharing has stopped."
        case .notAvailable: "Connect your WHOOP in the original library to share runs."
        case .throttle: "Strava is limiting requests. Try again later."
        }
    }
}

struct StravaGrant: Codable, Sendable, Equatable {
    let access: String
    let refresh: String
    let expires: Date
    let athlete: Int64

    private struct Reply: Decodable {
        struct Athlete: Decodable { let id: Int64 }
        let access_token: String
        let refresh_token: String
        let expires_at: Int64
        let athlete: Athlete?
        let scope: String?
    }

    static func parse(_ data: Data, athlete: Int64? = nil, now: Date) throws -> Self {
        guard let result = try? JSONDecoder().decode(Reply.self, from: data),
              let id = result.athlete?.id ?? athlete, id > 0, athlete == nil || athlete == id,
              StravaClient.credential(result.access_token), StravaClient.credential(result.refresh_token),
              Double(result.expires_at) > now.timeIntervalSince1970 else { throw StravaError.authorize }
        if let scope = result.scope, !scope.split(whereSeparator: { ", ".contains($0) }).contains("activity:write") {
            throw StravaError.denied
        }
        return Self(access: result.access_token, refresh: result.refresh_token,
                    expires: Date(timeIntervalSince1970: Double(result.expires_at)), athlete: id)
    }
}

/// Never cache credentials or forward a token request through a redirect.
private final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct StravaAPI: Sendable {
    static let live = StravaAPI { request in
        let (data, reply) = try await session.data(for: request)
        guard let response = reply as? HTTPURLResponse else { throw StravaError.connection }
        return (data, response)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    }()

    let send: @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    func request(_ request: URLRequest, now: Date = Date()) async throws -> Data {
        let (data, response) = try await send(request)
        switch response.statusCode {
        case 200..<300: return data
        case 400, 401, 403: throw StravaError.authorize
        case 429: throw StravaError.throttle(Self.retry(response, now: now))
        default: throw StravaError.connection
        }
    }

    static func retry(_ response: HTTPURLResponse, now: Date) -> Date {
        let seconds = now.timeIntervalSince1970
        // Strava resets at UTC quarter-hours and midnight. Respect a longer Retry-After.
        func counts(_ key: String) -> [Int] {
            (response.value(forHTTPHeaderField: key) ?? "").split(separator: ",")
                .compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        }
        let usage = counts("X-RateLimit-Usage")
        let limits = counts("X-RateLimit-Limit")
        let interval: Double = usage.count >= 2 && limits.count >= 2 && usage[1] >= limits[1] ? 86_400 : 900
        let reset = (floor(seconds / interval) + 1) * interval + 5
        var earliest = max(seconds + 30, reset)
        if let raw = response.value(forHTTPHeaderField: "Retry-After") {
            if let delta = Int(raw) {
                earliest = max(earliest, seconds + Double(delta))
            } else {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .gmt
                formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
                if let time = formatter.date(from: raw) { earliest = max(earliest, time.timeIntervalSince1970) }
            }
        }
        return Date(timeIntervalSince1970: earliest)
    }
}
