import Foundation
import NOOPLogic
import NOOPMetrics
import NOOPPipeline
import NOOPStorage
import Testing
import UIKit
@testable import NOOP

struct RefreshTests {
    @MainActor @Test func syncRingStopsForReducedMotionAndWhenDetached() throws {
        let ring = SyncOrbit.Ring(frame: CGRect(x: 0, y: 0, width: 16, height: 16))
        let window = UIWindow(frame: ring.bounds)
        ring.reduced = true
        window.addSubview(ring)
        ring.layoutIfNeeded()
        let layers = try #require(ring.layer.sublayers?.compactMap { $0 as? CAShapeLayer })
        #expect(layers.count == 2)
        let arc = try #require(layers.last)
        #expect(arc.path != nil && arc.strokeEnd > 0 && arc.strokeEnd < 1)
        #expect(arc.animation(forKey: "transfer") == nil)
        ring.reduced = false
        let cycle = try #require(arc.animation(forKey: "transfer") as? CAAnimationGroup)
        #expect(cycle.animations?.count == 2)
        #expect(cycle.duration > 0 && cycle.repeatCount.isInfinite)
        ring.reduced = true
        #expect(arc.animation(forKey: "transfer") == nil)
        ring.reduced = false
        ring.removeFromSuperview()
        #expect(arc.animation(forKey: "transfer") == nil)
    }

    @Test func refreshRequiresFingerAndReleasePastThreshold() {
        var pull = RefreshPull()
        pull.track(200)
        #expect(pull.gap == 0)
        let coasting = pull.release(at: 200)
        #expect(!coasting)
        pull.begin()
        pull.track(-10)
        #expect(pull.fraction == 0)
        pull.track(.infinity)
        #expect(pull.gap == 0)
        pull.track(RefreshPull.threshold / 2)
        #expect(pull.fraction > 0 && pull.fraction < 1)
        let signaled = pull.track(RefreshPull.threshold)
        #expect(signaled && pull.fraction == 1)
        pull.track(30)
        let repeated = pull.track(110)
        #expect(!repeated)
        let reversed = pull.release(at: 24)
        #expect(!reversed && !pull.committed)
        pull.begin()
        let full = pull.release(at: RefreshPull.threshold)
        #expect(full && pull.committed)
        pull.track(40)
        #expect(pull.fraction == 1)
        let duplicate = pull.release(at: RefreshPull.threshold * 2)
        #expect(!duplicate)
        pull.begin()
        #expect(!pull.committed && pull.fraction == 0)
    }

    @MainActor @Test func revisionContinuityNeverCrossesAReadingBoundary() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try HealthStore.openSelected(under: root)
        let a = try await SourceSession.activate(Source(id: "a", model: "WHOOP"), in: store)
        let b = try await SourceSession.activate(Source(id: "b", model: "WHOOP"), in: store)
        let now = Date()
        let yesterday = now.addingTimeInterval(-86400)
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        func chart(_ revision: Int, source: SourceSession, metric: Measure = .recovery, compare: Measure? = nil,
                   days: Int = 90, offset: Double = 0, timeZone: TimeZone = .gmt,
                   owner: ObjectIdentifier? = nil) -> TrendsGraph.Query {
            .init(key: metric, compare: compare, count: days, day: now.addingTimeInterval(offset),
                  revision: revision, token: source.token, store: owner ?? ObjectIdentifier(source.store), zone: timeZone)
        }
        let initial = chart(1, source: a)
        #expect(initial.canDisplay(whileRefreshing: chart(2, source: a)))
        let other = NSObject()
        let changes = [chart(2, source: b), chart(2, source: a, metric: .strain),
                       chart(2, source: a, compare: .sleep), chart(2, source: a, days: 365),
                       chart(2, source: a, offset: -86400), chart(2, source: a, timeZone: zone),
                       chart(2, source: a, owner: ObjectIdentifier(other))]
        for change in changes { #expect(!initial.canDisplay(whileRefreshing: change)) }
        func load(_ revision: Int, source: SourceSession, failed: Bool = false) -> TrainingLoadLink.Query {
            .init(day: now, zone: zone, revision: revision, dashboardFailed: failed,
                  token: source.token, store: ObjectIdentifier(source.store))
        }
        let first = load(1, source: a)
        #expect(first.canDisplay(whileRefreshing: load(2, source: a)))
        #expect(!first.canDisplay(whileRefreshing: load(2, source: b)))
        #expect(!first.canDisplay(whileRefreshing: load(2, source: a, failed: true)))
        let night = SleepWindow(start: yesterday, end: now)
        func window(_ session: SourceSession, adjusted: Bool = false, recorded: TimeZone = .gmt) -> OvernightWindow {
            OvernightWindow(session: session, day: now, localZone: zone, recordedZone: recorded,
                            night: adjusted ? SleepWindow(start: yesterday, end: now, corrected: true) : night)
        }
        #expect(window(a) == window(a))
        #expect(window(a) != window(b))
        #expect(window(a) != window(a, adjusted: true))
        #expect(window(a) != window(a, recorded: zone))
        await store.close()
    }
}
