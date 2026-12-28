import Foundation
import NOOPPipeline
import NOOPTraining

enum RunUpload {
    private static let endpoint = URL(string: "https://www.strava.com/api/v3/uploads")!

    struct Packet: Sendable {
        let file: Data
        let boundary: String

        init(record: TrainingRecord, sharing: RunSharing) throws {
            guard record.start > sharing.since else { throw StravaError.denied }
            let fit = try StravaRun.data(for: record, includeRoute: sharing.route, includeHeartRate: sharing.heart)
            let delimiter = "NOOP-" + UUID().uuidString
            let name = "NOOP-\(record.id.uuidString).fit"
            var bytes = Data()
            func append(_ string: String) { bytes.append(contentsOf: string.utf8) }
            func field(_ key: String, _ value: String) {
                append("--\(delimiter)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n")
            }
            field("data_type", "fit")
            field("external_id", name)
            if sharing.privateOnly { field("visibility", "only_me") }
            if record.sport == "Treadmill run" { field("trainer", "1") }
            append("--\(delimiter)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(name)\"\r\n")
            append("Content-Type: application/octet-stream\r\n\r\n")
            bytes.append(fit)
            append("\r\n--\(delimiter)--\r\n")
            file = bytes
            boundary = delimiter
        }

        func request(access: String) -> URLRequest {
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
            request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            return request
        }
    }

    static func status(_ id: Int64, access: String) -> URLRequest {
        var request = URLRequest(url: endpoint.appending(path: String(id)))
        request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
        return request
    }

    enum Result: Equatable, Sendable, Codable {
        case done, pending(Int64), refused, inaccessible, retry(Date), unauthorized, offline, uncertain
    }

    private struct Ticket: Decodable {
        var id: Int64?
        var id_str: String?
        var activity_id: Int64?
        var error: String?
    }

    /// A completed HTTP request is not a completed activity. An uncertain POST is never re-sent.
    static func result(_ data: Data, response: HTTPURLResponse?, now: Date, code: URLError.Code? = nil,
                       sent: Int64 = 0, checking id: Int64? = nil) -> Result {
        guard let response else {
            if sent == 0, let code, [.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost,
                                     .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff].contains(code) {
                return .offline
            }
            return .uncertain
        }
        switch response.statusCode {
        case 401: return .unauthorized
        case 429: return .retry(StravaAPI.retry(response, now: now))
        case 400, 403, 404, 409, 413, 415, 422:
            // A failed lookup cannot disprove that an accepted run was posted.
            return id == nil ? .refused : .inaccessible
        case 200..<300:
            guard let ticket = try? JSONDecoder().decode(Ticket.self, from: data) else { return .uncertain }
            // Never finish or reject a run using another upload's receipt.
            guard let number = ticket.id ?? ticket.id_str.flatMap(Int64.init), number > 0,
                  ticket.id_str == nil || ticket.id_str == String(number),
                  id == nil || id == number else { return .uncertain }
            guard ticket.error?.isEmpty != false else { return .refused }
            return (ticket.activity_id ?? 0) > 0 ? .done : .pending(number)
        default: return .uncertain
        }
    }

    /// After acceptance, retries can only read the status of that ticket.
    static func next(_ post: RunPost, result: Result, now: Date) -> RunPost? {
        var next = post
        next.retryAt = nil
        next.staged = nil
        // A connectivity error or rate limit does not prove the new token worked.
        if case .pending = result { next.authorizationDenied = nil }
        let checking: Bool
        if case .processing = post.state { checking = true } else { checking = false }
        func retry(after delay: TimeInterval) {
            if !checking { next.state = .queued }
            next.attempts = min(next.attempts, 20) + 1
            next.retryAt = now.addingTimeInterval(delay)
        }
        switch result {
        case .done: return nil
        case .pending(let id):
            next.state = .processing(id)
            next.attempts = checking ? min(next.attempts, 20) + 1 : 0
            next.retryAt = now.addingTimeInterval([2.0, 5, 15, 60, 300, 1_800][min(next.attempts, 5)])
        case .refused: next.state = .review(.rejected)
        case .inaccessible: next.state = .review(.uncertain)
        case .unauthorized:
            next.authorizationDenied = true
            retry(after: 1)
        case .retry(let until): retry(after: max(30, until.timeIntervalSince(now)))
        case .uncertain where !checking: next.state = .review(.uncertain)
        case .offline, .uncertain: retry(after: min(3_600, 30 * pow(2, Double(min(next.attempts, 7)))))
        }
        return next
    }
}
