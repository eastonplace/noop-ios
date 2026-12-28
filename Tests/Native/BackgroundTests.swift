import Foundation
import Testing
@testable import NOOP

private final class BackgroundLog: @unchecked Sendable {
    enum Event: Equatable {
        case request(ApplicationServices.Job), cancel(ApplicationServices.Job), completed(Bool), started
    }
    private let lock = NSLock()
    private var log: [Event] = []
    private var pending: [ApplicationServices.Job: Date] = [:]
    var events: [Event] { lock.withLock { log } }
    var dates: [ApplicationServices.Job: Date] { lock.withLock { pending } }

    func update(_ job: ApplicationServices.Job, _ date: Date?) {
        lock.withLock {
            log.append(date == nil ? .cancel(job) : .request(job))
            pending[job] = date
        }
    }

    func record(_ event: Event) { lock.withLock { log.append(event) } }
}

@Suite(.timeLimit(.minutes(1)))
@MainActor
struct BackgroundTests {
    private func plan(quiet: Bool = false, isolated: Bool = false, enabled: Bool = true,
                      ready: Bool = true, alarm: Date? = nil) -> BackgroundPlan {
        BackgroundPlan(quiet: quiet, isolated: isolated, enabled: enabled, ready: ready, paired: ready,
                       alarm: alarm, historyMinutes: 15)
    }

    @Test func expiryBeforeStartupRearmsOnlyDeliveredJobOnce() async {
        let log = BackgroundLog()
        let delivery = BackgroundJob(plan(ready: false))
        let expire = delivery.begin(.history, update: log.update, complete: { log.record(.completed($0)) }) {
            log.record(.started)
            return true
        }
        expire()
        expire()
        #expect(log.events == [.request(.history), .completed(false)])
        await Task.yield()
        #expect(log.events == [.request(.history), .completed(false)])
    }

    @Test func expiryDoesNotWaitForSharedStartupOrCompleteTwice() async throws {
        let log = BackgroundLog()
        let delivery = BackgroundJob(plan(ready: false))
        let (entered, gate) = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        let (returned, done) = AsyncStream.makeStream(of: Bool.self)
        let expire = delivery.begin(.refresh, update: log.update, complete: { log.record(.completed($0)) }) {
            await withCheckedContinuation { waiter in gate.yield(waiter) }
            done.yield(Task.isCancelled)
            return true
        }
        var waiting = entered.makeAsyncIterator()
        let waiter = try #require(await waiting.next())
        await Task.detached { expire() }.value
        #expect(log.events == [.request(.refresh), .completed(false)])
        waiter.resume()
        var ending = returned.makeAsyncIterator()
        let cancelled = await ending.next()
        #expect(cancelled == true)
        expire()
        #expect(log.events == [.request(.refresh), .completed(false)])
    }

    @Test func normalCompletionWinsLateExpiryAndRespectsChangedEligibility() async {
        let log = BackgroundLog()
        let delivery = BackgroundJob(plan(ready: false))
        let (stream, signal) = AsyncStream.makeStream(of: Bool.self)
        let expire = delivery.begin(.history, update: log.update, complete: {
            log.record(.completed($0))
            signal.yield($0)
        }) {
            delivery.refresh(self.plan(enabled: false))
            return true
        }
        var completions = stream.makeAsyncIterator()
        _ = await completions.next()
        expire()
        #expect(log.events == [.cancel(.history), .completed(true)])
    }

    @Test func failedStartupRearmsDeliveredRequestBeforeReturningFailure() async {
        let log = BackgroundLog()
        let delivery = BackgroundJob(plan(ready: false))
        let (stream, signal) = AsyncStream.makeStream(of: Bool.self)
        let expire = delivery.begin(.alarm, update: log.update, complete: {
            log.record(.completed($0))
            signal.yield($0)
        }) { false }
        var completions = stream.makeAsyncIterator()
        _ = await completions.next()
        expire()
        #expect(log.events == [.request(.alarm), .completed(false)])
    }

    @Test func historyWakesPreserveEarlierMaintenanceAndAlarmDeadlines() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let schedule = plan(alarm: now.addingTimeInterval(30 * 60))
        let log = BackgroundLog()
        schedule.apply(only: nil, now: now, update: log.update)
        for wake in 1...14 {
            schedule.apply(only: .history, now: now.addingTimeInterval(Double(wake * 900)), update: log.update)
        }
        #expect(log.dates[.refresh] == now.addingTimeInterval(3 * 3600))
        #expect(log.dates[.alarm] == now.addingTimeInterval(600))
        #expect(log.dates[.history] == now.addingTimeInterval(15 * 900))
        #expect(log.events.count == 17)
    }

    @Test func quietAndIsolatedLibrariesNeverScheduleEvenDuringColdRetry() {
        let log = BackgroundLog()
        for snapshot in [plan(quiet: true), plan(isolated: true), plan(quiet: true, ready: false),
                         plan(isolated: true, ready: false)] {
            snapshot.apply(only: nil, update: log.update)
            for job in ApplicationServices.Job.allCases {
                snapshot.apply(only: job, update: log.update)
            }
        }
        #expect(log.events.isEmpty)
    }
}

extension BackgroundTests {
    @Test func coldReconnectJoinsRetryWithoutDuplicateRequests() async {
        let wait = BackgroundHistoryWait()
        var requests = 0
        // Repeated ready/syncing transitions from one link aren't another request.
        wait.connected()
        wait.connected()
        wait.reconnecting()
        wait.connected()
        wait.synced()
        wait.synced()
        let log = BackgroundLog()
        let success = await wait.wait(request: {
            requests += 1
            return .pending
        }, flush: {
            log.record(.started)
            return true
        })
        #expect(success && requests == 2)
        #expect(log.events == [.started])
    }

    @Test func warmCurrentAndBlockedHistoryNeverStartAWriter() async {
        let log = BackgroundLog()
        for outcome in [BackgroundHistoryWait.Admission.blocked, .current] {
            let success = await BackgroundHistoryWait().wait(verified: true, request: { outcome }, flush: {
                log.record(.started)
                return true
            })
            #expect(success == (outcome == .current))
        }
        #expect(log.events.isEmpty)
    }

    @Test func disconnectedRadioAndSilentTransferEndWithoutPolling() async {
        let log = BackgroundLog()
        for verified in [false, true] {
            let success = await BackgroundHistoryWait().wait(
                verified: verified, connectionLimit: .milliseconds(5), totalLimit: .milliseconds(20),
                request: { log.record(.started); return .pending },
                flush: { log.record(.completed(true)); return true })
            #expect(!success)
        }
        #expect(log.events == [.started])
    }

    @Test func workoutOrTaskExpiryStopsWaitAndIgnoresLateSync() async {
        for expireTask in [false, true] {
            let wait = BackgroundHistoryWait()
            let log = BackgroundLog()
            let (began, gate) = AsyncStream.makeStream(of: Bool.self)
            let result = Task { @MainActor in
                await wait.wait(verified: true, request: {
                    gate.yield(true)
                    return .pending
                }, flush: {
                    log.record(.started)
                    return true
                })
            }
            var iterator = began.makeAsyncIterator()
            _ = await iterator.next()
            if expireTask { result.cancel() } else { wait.cancel() }
            wait.synced()
            #expect(await result.value == false)
            #expect(log.events.isEmpty)
        }
    }

    @Test func stalledStorageCannotKeepWakeAliveOrReportSuccess() async throws {
        let wait = BackgroundHistoryWait()
        let (began, gate) = AsyncStream.makeStream(of: CheckedContinuation<Void, Never>.self)
        let result = Task { @MainActor in
            await wait.wait(verified: true, flushLimit: .milliseconds(20), request: {
                wait.synced()
                return .pending
            }, flush: {
                await withCheckedContinuation { writer in gate.yield(writer) }
                return true
            })
        }
        var iterator = began.makeAsyncIterator()
        let writer = try #require(await iterator.next())
        #expect(await result.value == false)
        writer.resume()
    }
}
