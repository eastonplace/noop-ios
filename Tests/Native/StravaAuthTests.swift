#if targetEnvironment(simulator)
import Foundation
import NOOPPipeline
import Testing
@testable import NOOP

/// Synthetic callbacks and responses only. No system browser, account store or live API.
struct StravaAuthTests {
    private let now = Date(timeIntervalSince1970: 1_704_067_200) // Monday, 1 Jan 2024 00:00 UTC
    private let callback = "com.eastonplace.noop://localhost/strava"
    private let nonce = "fixture-state"
    private let client = StravaClient(id: " 42\n", secret: " fixture+&=%/?#\n")!

    @Test func nativeAndBrowserUseTheSameWriteOnlyGrantWithoutCredentials() throws {
        for native in [true, false] {
            let url = client.authorization(state: nonce, native: native)
            let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
            #expect(parts.scheme == (native ? "strava" : "https"))
            #expect(parts.host == (native ? "oauth" : "www.strava.com"))
            #expect(parts.path == (native ? "/mobile/authorize" : "/oauth/mobile/authorize"))
            #expect(parts.fragment == nil && parts.password == nil && parts.user == nil)
            let items = try #require(parts.queryItems)
            let fields = [
                "client_id": "42", "redirect_uri": callback, "response_type": "code",
                "approval_prompt": "force", "scope": "activity:write", "state": nonce
            ]
            #expect(items.count == fields.count)
            for (name, value) in fields {
                #expect(items.filter { $0.name == name }.compactMap(\.value) == [value])
            }
        }
        for id in ["", "0", "-1", "042", "4 2", "abc"] {
            #expect(StravaClient(id: id, secret: "fixture") == nil)
        }
        for key in [" ", "one two", "one\ntwo", String(repeating: "x", count: 257)] {
            #expect(StravaClient(id: "42", secret: key) == nil)
        }
    }

    @Test func callbackRequiresExactDestinationSingleCodeMatchingStateAndWriteScope() throws {
        let query = "?state=fixture-state&code=abc%2Bdef%3D&scope=read%2Cactivity%3Awrite"
        func read(_ value: String, state: String = "fixture-state") throws -> String {
            let url = try #require(URL(string: value))
            return try StravaClient.code(in: url, state: state)
        }
        #expect(try read(callback + query) == "abc+def=")
        for origin in [
            "https://localhost/strava", "com.eastonplace.noop://localhost.example/strava",
            "com.eastonplace.noop://user:pass@localhost/strava", "com.eastonplace.noop://localhost:80/strava",
            "com.eastonplace.noop://%6cocalhost/strava", "com.eastonplace.noop://localhost:/strava",
            "com.eastonplace.noop://localhost/%73trava", callback + "/", callback + "/other"
        ] {
            #expect(throws: StravaError.callback) { try read(origin + query) }
        }
        for suffix in ["&state=fixture-state", "&%63ode=other", "&code", "#fragment"] {
            #expect(throws: StravaError.callback) { try read(callback + query + suffix) }
        }
        for state in ["", "stale"] {
            #expect(throws: StravaError.callback) { try read(callback + query, state: state) }
        }
        for code in ["", "&code", "&code=", "&code=%20", "&code=a%0D%0Ab", "&code=" + String(repeating: "x", count: 4097)] {
            #expect(throws: StravaError.callback) { try read(callback + "?state=fixture-state&scope=activity:write" + code) }
        }
        for scopes in ["", "&scope=read", "&scope=activity:write_more", "&scope=activity:write&scope=read",
                       "&scope=activity:write&error=access_denied"] {
            #expect(throws: StravaError.denied) { try read(callback + "?state=fixture-state&code=test" + scopes) }
        }
    }

    @Test func staleNativeResponsesCannotConsumeAnActiveSignIn() throws {
        let current = callback + "?state=" + nonce
        let denial = try #require(URL(string: current + "&error=access_denied"))
        #expect(StravaClient.matchesReturn(denial, state: nonce))
        for candidate in [
            callback, callback + "?state=older", callback + "?code=" + nonce,
            current + "&state=older", current + "&state=" + nonce,
            callback + "/other?state=" + nonce, "other://localhost/strava?state=" + nonce
        ] {
            let url = try #require(URL(string: candidate))
            #expect(!StravaClient.matchesReturn(url, state: nonce))
        }
        let valid = try #require(URL(string: current + "&scope=activity:write&code=ok"))
        #expect(StravaClient.matchesReturn(valid, state: nonce))
        #expect(try StravaClient.code(in: valid, state: nonce) == "ok")
    }

    @Test func malformedTokensCannotBecomeAuthorizationHeadersOrRefreshRequests() throws {
        for key in ["access_token", "refresh_token"] {
            for value in ["", " ", "a b", "a\r\nb", "a\0b", "é", String(repeating: "x", count: 4097)] {
                var fields: [String: Any] = ["access_token": "a", "refresh_token": "b", "expires_at": 1_704_067_500]
                fields[key] = value
                let reply = try JSONSerialization.data(withJSONObject: fields)
                #expect(throws: StravaError.authorize) { try StravaGrant.parse(reply, athlete: 42, now: now) }
            }
        }
    }

    @Test func credentialsAreFormEncodedOnlyInThePostBody() throws {
        let base = "client_id=42&client_secret=fixture%2B%26%3D%25%2F%3F%23"
        let cases = [
            (client.token(code: "a+b&c=d%"), "token", base + "&code=a%2Bb%26c%3Dd%25&grant_type=authorization_code"),
            (client.refresh("r+r&x"), "token", base + "&grant_type=refresh_token&refresh_token=r%2Br%26x"),
            (StravaClient.revoke("t/t?+"), "deauthorize", "access_token=t%2Ft%3F%2B")
        ]
        for (request, endpoint, expected) in cases {
            #expect(request.url?.absoluteString == "https://www.strava.com/oauth/" + endpoint)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            #expect(request.httpBody == Data(expected.utf8))
        }
    }

    @Test func rotationUsesReturnedRefreshTokenAndPreservesTheAthlete() throws {
        let grant = Data(#"{"access_token":"a1","refresh_token":"r1","expires_at":1704067300,"athlete":{"id":42}}"#.utf8)
        let first = try StravaGrant.parse(grant, now: now)
        #expect(first.athlete == 42 && first.refresh == "r1")
        let rotated = Data(#"{"access_token":"a2","refresh_token":"r2","expires_at":1704067500}"#.utf8)
        let next = try StravaGrant.parse(rotated, athlete: first.athlete, now: now)
        #expect(next.access == "a2" && next.refresh == "r2" && next.athlete == first.athlete)
        #expect(next.expires == now.addingTimeInterval(300))
        let body = try #require(client.refresh(next.refresh).httpBody)
        #expect(String(decoding: body, as: UTF8.self).contains("refresh_token=r2"))
        #expect(throws: StravaError.authorize) { try StravaGrant.parse(rotated, now: now) }
        #expect(throws: StravaError.authorize) { try StravaGrant.parse(grant, athlete: 43, now: now) }
        #expect(throws: StravaError.authorize) { try StravaGrant.parse(grant, now: first.expires) }
        #expect(throws: StravaError.authorize) { try StravaGrant.parse(Data(), athlete: 42, now: now) }
        let denied = Data(#"{"access_token":"a","refresh_token":"r","expires_at":1704067400,"scope":"activity:read"}"#.utf8)
        #expect(throws: StravaError.denied) { try StravaGrant.parse(denied, athlete: 42, now: now) }
    }

    private func transport(_ status: Int, headers: [String: String] = [:]) -> StravaAPI {
        StravaAPI { request in
            let url = try #require(request.url)
            let reply = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
            return (Data("fixture-private-response".utf8), reply)
        }
    }

    @Test func errorsAndRedirectsNeverReturnTheResponseBody() async throws {
        let request = client.refresh("fixture-private-token")
        for code in [302, 307, 400, 401, 403, 500] {
            let api = transport(code)
            let expected: StravaError = [400, 401, 403].contains(code) ? .authorize : .connection
            await #expect(throws: expected) { try await api.request(request, now: now) }
            #expect(!expected.localizedDescription.contains("fixture-private"))
        }
        let accepted = try await transport(200).request(request, now: now)
        #expect(accepted == Data("fixture-private-response".utf8))
    }

    @Test func throttlingRespectsUtcBoundariesAndTheLongerRetryAfter() async {
        let cases: [(TimeInterval, [String: String], TimeInterval)] = [
            (0, [:], 905), (899, [:], 929), (900, ["Retry-After": "bad"], 1805),
            (10, ["Retry-After": "3600"], 3610),
            (10, ["Retry-After": "Mon, 01 Jan 2024 02:00:00 GMT"], 7200),
            (10, ["X-RateLimit-Limit": "200, 2000", "X-RateLimit-Usage": "200, 1999"], 905),
            (10, ["X-RateLimit-Limit": "200, 2000", "X-RateLimit-Usage": "20, 2000"], 86405)
        ]
        for (offset, headers, until) in cases {
            let api = transport(429, headers: headers)
            await #expect(throws: StravaError.throttle(now.addingTimeInterval(until))) {
                try await api.request(client.refresh("fixture"), now: now.addingTimeInterval(offset))
            }
        }
    }

    @Test func consentOnlyCoversFutureStartsAndCannotWidenQueuedRuns() throws {
        var choices = RunPermissions()
        let start = now.addingTimeInterval(1)
        #expect(choices.forRun(start: start) == nil)
        choices.set(.automatic, enabled: true, at: now)
        #expect(choices.forRun(start: now) == nil)
        let minimal = try #require(choices.forRun(start: start))
        #expect(minimal.privateOnly && !minimal.route && !minimal.heart)
        let queued = RunPost(id: UUID(), sharing: minimal, start: start)
        for choice in [RunPermissions.Choice.route, .heart, .useStravaVisibility] {
            choices.set(choice, enabled: true, at: start)
        }
        #expect(choices.forRun(start: start) == minimal)
        #expect(choices.allowed(queued) == minimal)
        let later = start.addingTimeInterval(1)
        let full = try #require(choices.forRun(start: later))
        #expect(full.route && full.heart && !full.privateOnly)
        let pending = RunPost(id: UUID(), sharing: full, start: later)
        let restricted = RunPost(id: UUID(), sharing: minimal, start: later)
        #expect(choices.allowed(restricted) == minimal)
        let other = RunSharing(id: full.id, since: start, route: true, heart: true)
        #expect(choices.allowed(RunPost(id: UUID(), sharing: other, start: later)) == nil)
        choices.set(.route, enabled: false, at: later)
        let narrowed = try #require(choices.allowed(pending))
        #expect(!narrowed.route && narrowed.heart && !narrowed.privateOnly)
        choices.set(.route, enabled: true, at: later)
        choices.set(.heart, enabled: false, at: later)
        choices.set(.useStravaVisibility, enabled: false, at: later)
        #expect(choices.allowed(pending) == minimal)
        let restored = try JSONDecoder().decode(RunPermissions.self, from: JSONEncoder().encode(choices))
        #expect(restored.allowed(pending) == minimal)
        choices.set(.automatic, enabled: false, at: later)
        #expect(choices.allowed(pending) == nil)
        choices.set(.automatic, enabled: true, at: now)
        #expect(choices.epoch != full.id)
        #expect(choices.allowed(pending) == nil)
    }
}
#endif
