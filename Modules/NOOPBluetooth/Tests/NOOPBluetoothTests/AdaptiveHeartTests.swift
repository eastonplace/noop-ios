import Foundation
import Testing
@testable import NOOPBluetooth

@MainActor
private extension Fixture {
    func wake(_ code: UInt8 = 96, time: UInt32 = 1_800_000_000, channel: UInt8 = 4, high: UInt8 = 0, length: UInt8 = 0) {
        var event: [UInt8] = [48, 1, code, high]
        event.appendLE(time)
        event += [0, 0, length, 0]
        radio.notify(Wire.encode(family, event), channel)
    }

    func proof() throws -> Connection {
        verify()
        let c = try #require(client.ready)
        client.requiresLiveHeart = { false }
        c.heart.reliable = true
        c.heart.through = Captures.now
        c.lastHistory = .now
        client.refreshHeartDemand()
        return c
    }

    func pause() throws -> Connection {
        let c = try proof()
        try #require(writes.last == 96)
        response(96, [])
        radio.written()
        c.heart.requested = .now.advanced(by: .seconds(-180))
        wake()
        try #require(c.writing?.command == .realtime(false))
        radio.written()
        return c
    }

    func block(_ range: ClosedRange<Int>) {
        radio.notify(Captures.start)
        for offset in range {
            var body = Array(Captures.new.dropFirst(8).dropLast(4))
            var time = [UInt8]()
            time.appendLE(UInt32(1_800_000_000 + offset))
            body.replaceSubrange(7..<11, with: time)
            radio.notify(Wire.encode(.whoop5, body))
        }
        var end = Array(Captures.end.dropFirst(8).dropLast(4))
        end[17] &+= UInt8(-range.upperBound)
        radio.notify(Wire.encode(.whoop5, end))
    }

    func complete() { radio.notify(Wire.encode(.whoop5, [49, 1, 3])) }
}

@MainActor
struct AdaptiveHeartTests {
    @Test func requiresTwoSavedAcknowledgedTransfersAndMatchedWake() async throws {
        let f = Fixture()
        f.verify()
        let c = try #require(f.client.ready)
        f.client.requiresLiveHeart = { false }
        f.sync()
        f.block(-120 ... -60)
        try await eventually { f.writes.last == 23 }
        #expect(c.heart.through == nil)
        f.radio.written()
        f.complete()
        #expect(c.heart.through == Captures.now.addingTimeInterval(-60))
        #expect(!c.heart.reliable && !f.writes.contains(96))
        f.sync()
        f.store.pause = true
        f.block(-60 ... 0)
        try await eventually { f.store.gate != nil }
        #expect(f.writes.last == 22 && !c.heart.reliable)
        f.store.resume()
        try await eventually { f.writes.last == 23 }
        f.complete() // buffered until ATT confirms the ACK
        #expect(!c.heart.reliable && !f.writes.contains(96))
        f.radio.written()
        #expect(c.heart.reliable && f.writes.last == 96)
        #expect(f.store.batches.map(\.samples.count) == [61, 61])
        #expect(Command.syncPrompt.body(.whoop5, at: 0).data == [2, 180, 0, 32, 28])
        f.response(96, [], origin: f.seq &+ 1)
        f.response(96, [], result: 2)
        f.radio.written()
        #expect(!c.heart.accepted)
        f.response(96, [])
        #expect(c.heart.accepted && !c.heart.paused)
        f.wake(time: 1_799_999_999)
        #expect(!c.heart.paused)
        c.heart.requested = .now.advanced(by: .seconds(-180))
        f.wake(time: 1_799_999_900)
        f.wake(channel: 5)
        f.wake(high: 1)
        f.wake(length: 20)
        #expect(!c.heart.paused)
        f.wake()
        f.wake()
        #expect(c.heart.paused && f.client.signal.paused && c.promptTimer != nil)
        #expect(c.writing?.command == .realtime(false))
        #expect(f.client.ledger.counts.syncPrompts == 1)
        f.radio.written()
        c.lastLive = .now.advanced(by: .seconds(-800))
        f.client.maintain(c)
        #expect(c.writing == nil && c.signalTimer == nil)
    }

    @Test func historyGapsStaleReplayAndMissingBeatsPreventPause() {
        let source = Captures.device(.whoop5)
        func history(_ seconds: ClosedRange<Int>, beats: [Int] = [820]) -> PulseCoverage {
            var coverage = PulseCoverage()
            coverage.append(seconds.map { offset in
                var row = StrapSample(deviceID: source.id, family: .whoop5, transport: .historical,
                                      date: Captures.now.addingTimeInterval(Double(offset)))
                row.bpm = 73
                row.rr = beats
                return row
            })
            return coverage
        }
        for bad in [history(-200 ... -61), history(-120 ... -60), history(-61 ... 1), history(-50 ... 0),
                    history(-60 ... 0, beats: []), history(-60 ... 0, beats: [500, 100, 3000]), PulseCoverage()] {
            var heart = AdaptiveHeart()
            heart.completed(history(-120 ... -60), now: Captures.now)
            heart.completed(bad, now: Captures.now)
            #expect(!heart.reliable)
        }
        var heart = AdaptiveHeart()
        heart.completed(history(-120 ... -60), now: Captures.now)
        heart.completed(history(-60 ... 0), now: Captures.now)
        #expect(heart.reliable)
        heart.paused = true
        heart.completed(history(4 ... 120), now: Captures.now.addingTimeInterval(120))
        #expect(heart.rejected && !heart.reliable)
    }

    @Test func noAutomaticCommandsForExcludedClientsOrUnconfirmedPrompts() throws {
        for f in [Fixture(.whoop4), Fixture(allowsHistory: false)] {
            let c = try f.proof()
            #expect(!f.writes.contains(96) && !c.heart.paused)
        }
        for result: UInt8 in [0, 2, 3] {
            let f = Fixture()
            let c = try f.proof()
            f.response(96, [], result: result)
            f.radio.written()
            c.heart.requested = .now.advanced(by: .seconds(-180))
            f.wake()
            #expect(!c.heart.paused && !c.heart.accepted && c.writing == nil)
        }
    }

    @Test func activeUseAlwaysResumesAndDoesNotInterruptPendingWrites() throws {
        for reason in 0..<5 {
            let f = Fixture()
            let c = try f.pause()
            f.client.setBackground(true)
            switch reason {
            case 0: f.client.setWorkout(true)
            case 1: f.client.setSpotCheck(true)
            case 2: f.client.holdAutomaticHistory(true)
            case 3:
                var policy = SyncPolicy()
                policy.alwaysLive = true
                f.client.setSyncPolicy(policy)
            default:
                f.client.requiresLiveHeart = { true }
                f.client.refreshHeartDemand()
            }
            #expect(!f.client.signal.paused && c.signalTimer != nil)
            #expect(c.writing?.command == .realtime(true))
            f.client.refreshHeartDemand()
            f.radio.written()
            #expect(c.writing == nil && c.resumeTimer != nil)
            let sent = ContinuousClock.now
            c.realtimeAt = sent
            f.client.checkResume(c, sent: sent)
            #expect(c.writing == nil)
            c.realtimeAt = nil
            f.client.checkResume(c, sent: sent)
            #expect(c.writing?.command == .realtime(true))
        }
    }

    @Test func expiredOrDisabledPromptRestoresLiveAndRetirementCancelsTimers() throws {
        for disabled in [true, false] {
            let f = Fixture()
            let c = try f.pause()
            if disabled { f.wake(98) }
            else { f.client.reconcileHeart(c, at: .now.advanced(by: .seconds(211))) }
            #expect(c.heart.rejected && !c.heart.paused)
            #expect(c.writing?.command == .realtime(true))
            f.radio.written()
            f.client.disconnect()
            #expect(c.promptTimer?.isCancelled == true && c.resumeTimer?.isCancelled == true)
            #expect(!f.client.signal.paused)
            let before = f.writes
            f.client.heartPrompt(c)
            f.client.checkResume(c, sent: .now)
            #expect(before == f.writes)
        }
    }

    @Test func wakeCannotShortenTheScheduleOrDuplicateACommit() async throws {
        let f = Fixture()
        let c = try f.pause()
        f.client.setBackground(true)
        c.heart.prompt = .now.advanced(by: .seconds(-180))
        c.lastHistory = .now.advanced(by: .seconds(-899))
        f.client.heartPrompt(c)
        #expect(c.history == nil && f.client.backgroundMinutes == 15)
        c.heart.prompt = .now.advanced(by: .seconds(-180))
        c.lastHistory = .now.advanced(by: .seconds(-901))
        f.client.heartPrompt(c)
        #expect(f.writes.last == 34)
        f.response(34, [1] + Array(repeating: 0, count: 64))
        f.drain()
        f.store.pause = true
        f.block()
        try await eventually { f.store.gate != nil }
        c.heart.prompt = .now.advanced(by: .seconds(-180))
        f.client.heartPrompt(c)
        #expect(f.writes.filter { $0 == 34 }.count == 1 && f.writes.last == 22)
        f.store.resume()
        try await eventually { f.writes.last == 23 }
        f.radio.written()
        f.complete()
        #expect(c.heart.rejected && c.writing?.command == .realtime(true))
        #expect(f.store.batches.count == 1)
    }

    @Test func failedSaveWhilePausedResumesWithoutAcknowledgingOrErasingHistory() async throws {
        let f = Fixture()
        let c = try f.pause()
        f.sync()
        f.store.reject = true
        f.block()
        try await eventually { c.history == nil }
        #expect(!f.writes.contains(23) && c.heart.rejected)
        #expect(c.writing?.command == .realtime(true))
        #expect(f.client.ledger.counts.acknowledgedBlocks == 0)
        #expect(f.client.ledger.counts.syncFailures == 1)
        #expect(f.client.ledger.counts.syncCompletions == 0)
    }

    @Test func renewalAndReconnectBothRequireNewWakeEvidence() throws {
        let f = Fixture()
        let c = try f.pause()
        c.heart.requested = .now.advanced(by: .seconds(-6_660))
        c.heart.prompt = .now.advanced(by: .seconds(-180))
        f.client.heartPrompt(c)
        #expect(c.writing?.command == .realtime(true))
        #expect(!c.heart.rejected && !c.heart.paused && c.heart.requested == nil)
        f.drain()
        f.client.refreshHeartDemand()
        #expect(c.writing?.command == .syncPrompt)
        f.response(96, [])
        f.drain()
        #expect(!c.heart.paused && c.heart.prompt == nil)
        f.client.disconnect()
        f.verify()
        let next = try #require(f.client.ready)
        #expect(next !== c && next.heart.through == nil && !next.heart.reliable)
        f.wake()
        f.client.refreshHeartDemand()
        #expect(!next.heart.paused && next.heart.requested == nil)
    }

    @Test func incomingStandardReadingsStillSaveAndFailedBatchKeepsIdentity() async throws {
        let f = Fixture()
        let c = try f.pause()
        f.store.reject = true
        f.radio.notify([0, 82], 37)
        try await eventually { c.heart.rejected }
        #expect(c.writing?.command == .realtime(true))
        f.store.reject = false
        f.radio.notify([0, 83], 37)
        await f.client.flushLive()
        #expect(f.store.batches.map { $0.samples.first?.bpm } == [82, 82, 83])
        #expect(f.store.batches[0].samples == f.store.batches[1].samples)
        #expect(!c.heart.paused)
    }

    @Test func pendingPauseIsSupersededByAWorkoutWithoutLosingSync() throws {
        let f = Fixture()
        let c = try f.proof()
        f.response(96, [])
        f.drain()
        f.client.refreshBattery()
        c.heart.requested = .now.advanced(by: .seconds(-180))
        f.wake()
        #expect(c.queue.contains { $0.command == .realtime(false) })
        f.client.setWorkout(true)
        #expect(!c.queue.contains { $0.command == .realtime(false) })
        f.drain()
        #expect(!f.client.signal.paused && f.writes.last == 3)
        #expect(f.radio.writes.last?.0[f.family.headerSize + 3] == 1)
        #expect(!f.client.syncIfDue())
    }

    @Test func liveSecondsExcludeSilenceDuplicateFeedsAndDisconnects() {
        let start = ContinuousClock.now
        var ledger = WorkloadLedger(.connected, at: start)
        for i in [0, 1, 1, 2, 8, 9] { ledger.pulse(at: start.advanced(by: .seconds(i))) }
        ledger.enter(.offline, at: start.advanced(by: .seconds(9)))
        ledger.enter(.connected, at: start.advanced(by: .seconds(10)))
        ledger.pulse(at: start.advanced(by: .seconds(10)))
        #expect(ledger.snapshot(at: start.advanced(by: .seconds(11))).streamingSeconds == 3)
    }
}
