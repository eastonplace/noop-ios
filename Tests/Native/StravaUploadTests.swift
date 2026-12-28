#if targetEnvironment(simulator)
import Foundation
import NOOPPipeline
import NOOPTraining
import Testing
@testable import NOOP

/// Exercise the in-memory wire format and state machine without touching URLSession or transfer files.
struct StravaUploadTests {
    private let now = Date(timeIntervalSince1970: 1_704_067_200)
    private let endpoint = "https://www.strava.com/api/v3/uploads"
    private let access = "synthetic-bearer"

    private func consent(route: Bool = false, heart: Bool = false, restricted: Bool = true) -> RunSharing {
        RunSharing(id: UUID(), since: now.addingTimeInterval(-10), route: route, heart: heart, privateOnly: restricted)
    }

    private func run() throws -> TrainingRecord {
        let base = TrainingRecord(id: UUID(), title: "Private title", sport: "Running", start: now,
                                  end: now.addingTimeInterval(10), meters: 22.24, note: "Private notes")
        // Simulate a persisted receipt without making Training's provenance setter public.
        let json = try JSONEncoder().encode(base)
        var fields = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        fields["recordedByNOOP"] = true
        let bytes = try JSONSerialization.data(withJSONObject: fields)
        var record = try JSONDecoder().decode(TrainingRecord.self, from: bytes)
        record.route = [
            TrainingPoint(date: now, latitude: 0, longitude: 0, accuracy: 4),
            TrainingPoint(date: record.end, latitude: 0, longitude: 0.0002, accuracy: 4)
        ]
        record.heartRate = [TrainingPulse(date: now.addingTimeInterval(3), bpm: 145, segment: 0)]
        return record
    }

    @Test func packetSeparatesTheBearerFromTheFileAndUsesOnlyApprovedFields() throws {
        let record = try run()
        let filename = "NOOP-\(record.id.uuidString).fit"
        for sharing in [consent(), consent(route: true), consent(heart: true), consent(route: true, heart: true, restricted: false)] {
            let packet = try RunUpload.Packet(record: record, sharing: sharing)
            let request = packet.request(access: access)
            #expect(request.httpMethod == "POST")
            #expect(request.url?.absoluteString == endpoint)
            #expect(request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + access)
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=" + packet.boundary)
            let marker = Data("Content-Type: application/octet-stream\r\n\r\n".utf8)
            let start = try #require(packet.file.range(of: marker)).upperBound
            let header = String(decoding: packet.file[..<start], as: UTF8.self)
            #expect(header.contains("name=\"external_id\"\r\n\r\n\(filename)\r\n"))
            #expect(header.contains("name=\"data_type\"\r\n\r\nfit\r\n"))
            #expect(header.contains("name=\"file\"; filename=\"\(filename)\""))
            #expect(header.contains("name=\"visibility\"\r\n\r\nonly_me\r\n") == sharing.privateOnly)
            #expect(header.components(separatedBy: "--" + packet.boundary).count == (sharing.privateOnly ? 5 : 4))
            for value in [record.note, record.title, access, sharing.id.uuidString] {
                #expect(packet.file.range(of: Data(value.utf8)) == nil)
            }
            let expected = try StravaRun.data(for: record, includeRoute: sharing.route, includeHeartRate: sharing.heart)
            let end = Data("\r\n--\(packet.boundary)--\r\n".utf8)
            #expect(packet.file[start...].elementsEqual(expected + end))
        }
    }

    @Test func sharingMustPredateTheRunEvenIfGrantedBeforeTheFinish() throws {
        let record = try run()
        for since in [record.start, record.start.addingTimeInterval(1), record.end] {
            let late = RunSharing(id: UUID(), since: since, route: true, heart: true, privateOnly: false)
            #expect(throws: StravaError.denied) { try RunUpload.Packet(record: record, sharing: late) }
        }
    }

    @Test func repeatAttemptsPreserveExternalIdentityAndTreadmillFlag() throws {
        var record = try run()
        record.sport = "Treadmill run"
        let sharing = consent(route: true)
        let first = try RunUpload.Packet(record: record, sharing: sharing)
        let second = try RunUpload.Packet(record: record, sharing: sharing)
        #expect(first.boundary != second.boundary)
        let field = Data("name=\"external_id\"\r\n\r\nNOOP-\(record.id.uuidString).fit\r\n".utf8)
        let withoutRoute = try StravaRun.data(for: record)
        for packet in [first, second] {
            #expect(packet.file.range(of: field) != nil)
            #expect(packet.file.range(of: Data("name=\"trainer\"\r\n\r\n1\r\n".utf8)) != nil)
            #expect(packet.file.range(of: withoutRoute) != nil)
        }
        record.sport = "Walking"
        #expect(throws: StravaRun.Failure.invalidRun) { try RunUpload.Packet(record: record, sharing: sharing) }
    }

    private func outcome(_ status: Int, _ json: String = "", checking id: Int64? = nil) throws -> RunUpload.Result {
        let url = try #require(URL(string: endpoint))
        let reply = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
        return RunUpload.result(Data(json.utf8), response: reply, now: now, checking: id)
    }

    @Test func acceptedIsPendingUntilTheSameTicketHasAnActivity() throws {
        let ticket: Int64 = 9_007_199_254_740_993
        let pending = try outcome(201, #"{"id_str":"9007199254740993","activity_id":null,"error":null}"#)
        #expect(pending == .pending(ticket))
        let request = RunUpload.status(ticket, access: access)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == endpoint + "/9007199254740993")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer " + access)
        #expect(request.httpBody == nil)
        let done = #"{"id":9007199254740993,"activity_id":1234}"#
        #expect(try outcome(200, done, checking: ticket) == .done)
        #expect(try outcome(200, done, checking: 1) == .uncertain)
        #expect(try outcome(200, #"{"id":1,"error":"duplicate","activity_id":9}"#, checking: 1) == .refused)
        for body in ["", "{}", "invalid", #"{"id":0}"#, #"{"id":-1}"#, #"{"activity_id":1}"#, #"{"id_str":"overflow"}"#] {
            #expect(try outcome(201, body) == .uncertain)
        }
    }

    @Test func inconsistentReceiptsCannotRejectOrCompleteThePolledTicket() throws {
        let matching = #"{"id":42,"id_str":"42","activity_id":10}"#
        #expect(try outcome(200, matching, checking: 42) == .done)
        for body in [
            #"{"id":42,"id_str":"43","activity_id":10}"#,
            #"{"id":42,"id_str":"invalid","activity_id":10}"#,
            #"{"id":43,"error":"duplicate"}"#,
            #"{"id_str":"43","error":"duplicate"}"#,
            #"{"error":"duplicate"}"#
        ] {
            #expect(try outcome(200, body, checking: 42) == .uncertain)
        }
    }

    @Test func httpAndTransportFailuresDistinguishSafeRetriesFromUnknownDelivery() throws {
        for code in [400, 403, 404, 409, 413, 415, 422] { #expect(try outcome(code) == .refused) }
        for code in [204, 301, 307, 408, 500, 503] { #expect(try outcome(code) == .uncertain) }
        #expect(try outcome(401) == .unauthorized)
        #expect(try outcome(429) == .retry(now.addingTimeInterval(905)))
        for code in [URLError.Code.notConnectedToInternet, .cannotConnectToHost, .dnsLookupFailed, .dataNotAllowed] {
            #expect(RunUpload.result(Data(), response: nil, now: now, code: code, sent: 0) == .offline)
            #expect(RunUpload.result(Data(), response: nil, now: now, code: code, sent: 1) == .uncertain)
        }
        for code in [URLError.Code.timedOut, .networkConnectionLost, .cancelled] {
            #expect(RunUpload.result(Data(), response: nil, now: now, code: code) == .uncertain)
        }
    }

    @Test func inaccessibleTicketIsNotProofOfRejectionOrPermissionToRepost() throws {
        var accepted = RunPost(id: UUID(), sharing: consent(), start: now)
        accepted.state = .processing(982)
        for code in [400, 403, 404, 409, 413, 415, 422] {
            #expect(try outcome(code) == .refused)
            let status = try outcome(code, checking: 982)
            let held = try #require(RunUpload.next(accepted, result: status, now: now))
            #expect(held.state == .review(.uncertain))
            #expect(held.retryAt == nil)
        }
        let explicit = try outcome(200, #"{"id":982,"error":"invalid file"}"#, checking: 982)
        #expect(RunUpload.next(accepted, result: explicit, now: now)?.state == .review(.rejected))
    }

    @Test func uncertainPostNeedsReviewAndPollingNeverQueuesANewUpload() throws {
        var post = RunPost(id: UUID(), sharing: consent(), start: now)
        post.state = .sending(UUID())
        let unknown = try #require(RunUpload.next(post, result: .uncertain, now: now))
        #expect(unknown.state == .review(.uncertain) && unknown.retryAt == nil)
        let rejected = try #require(RunUpload.next(post, result: .refused, now: now))
        #expect(rejected.state == .review(.rejected) && rejected.retryAt == nil)
        let offline = try #require(RunUpload.next(post, result: .offline, now: now))
        #expect(offline.state == .queued && offline.retryAt == now.addingTimeInterval(30))
        let limited = try #require(RunUpload.next(post, result: .retry(now), now: now))
        #expect(limited.state == .queued && limited.retryAt == now.addingTimeInterval(30))
        var retry = offline
        retry.state = .sending(UUID())
        let waiting = try #require(RunUpload.next(retry, result: .pending(42), now: now))
        #expect(waiting.state == .processing(42) && waiting.attempts == 0)
        #expect(waiting.retryAt == now.addingTimeInterval(2))
        for result in [RunUpload.Result.offline, .uncertain, .pending(42), .retry(now), .unauthorized] {
            let next = try #require(RunUpload.next(waiting, result: result, now: now))
            #expect(next.state == .processing(42))
            #expect(next.id == post.id && next.sharing == post.sharing && next.start == post.start)
            #expect(next.attempts == 1)
            let date = try #require(next.retryAt)
            #expect(date > now)
        }
        var delayed = waiting
        delayed.attempts = 100
        let capped = try #require(RunUpload.next(delayed, result: .pending(42), now: now))
        #expect(capped.retryAt == now.addingTimeInterval(1_800))
        let unavailable = try #require(RunUpload.next(delayed, result: .uncertain, now: now))
        #expect(unavailable.retryAt == now.addingTimeInterval(3_600))
        #expect(RunUpload.next(waiting, result: .done, now: now) == nil)
    }

    @Test @MainActor func pendingLaunchHonorsLimitsAndLocalReceiptsKeepTheirOwnDeadline() throws {
        let pending = RunPost(id: UUID(), sharing: consent(), start: now)
        let until = now.addingTimeInterval(1_800)
        #expect(StravaSharing.nextWake(for: [pending], limit: until) == until)
        var active = pending
        active.state = .sending(UUID())
        active.retryAt = now.addingTimeInterval(30)
        #expect(StravaSharing.nextWake(for: [pending, active], limit: until) == active.retryAt)
        active.retryAt = nil
        #expect(StravaSharing.nextWake(for: [active], limit: until) == nil)
        #expect(StravaTransfers.isActive(.running))
        for state in [URLSessionTask.State.suspended, .canceling, .completed] {
            #expect(!StravaTransfers.isActive(state))
        }
        let denied = try #require(RunUpload.next(active, result: .unauthorized, now: now))
        for retry in [RunUpload.Result.offline, .retry(until)] {
            let next = try #require(RunUpload.next(denied, result: retry, now: now))
            #expect(next.authorizationDenied == true)
        }
        let accepted = try #require(RunUpload.next(denied, result: .pending(42), now: now))
        #expect(accepted.authorizationDenied == nil)
    }

    @Test func taskLabelIdentifiesOneAttemptAndRejectsAmbiguousValues() {
        let first = RunTransfer(post: UUID(), attempt: UUID())
        let retry = RunTransfer(post: first.post, attempt: UUID())
        #expect(RunTransfer(first.label) == first)
        #expect(RunTransfer(retry.label) != first)
        let malformed: [String?] = [nil, "", first.post.uuidString, first.label + ".fit", "." + first.label,
                                    first.label + ".", "invalid." + first.attempt.uuidString, first.post.uuidString + ".bad"]
        for value in malformed { #expect(RunTransfer(value) == nil) }
    }
}
#endif
