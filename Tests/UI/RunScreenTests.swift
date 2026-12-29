import XCTest

final class RunScreenTests: XCTestCase {
    @MainActor private func launch(_ tab: String, state: String = "run", reset: Bool = true,
                                   large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-state", state, "--demo-tab", tab,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("--demo-reset") }
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launch()
        return app
    }

    @MainActor @discardableResult
    private func element(_ id: String, _ app: XCUIApplication, timeout: TimeInterval = 10,
                         file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = app.descendants(matching: .any)[id].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "Missing \(id)", file: file, line: line)
        return target
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "studio-" + name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor private func findDay(_ app: XCUIApplication) {
        let midnight = Calendar.current.startOfDay(for: Date())
        if Date().timeIntervalSince(midnight) < 2472 {
            element("Trends", app).tap()
            element("calendar.day.28", app).tap()
            _ = element("Back to today", app)
        }
    }

    @MainActor func testTodayRunRouteZoneScrubAndSplits() throws {
        let app = launch("today")
        defer { app.terminate() }
        element("today.start", app, timeout: 35)
        findDay(app)
        let activity = app.buttons["today.activity"].firstMatch
        for _ in 0..<4 where !activity.isHittable { app.swipeUp() }
        XCTAssertTrue(activity.isHittable)
        activity.tap()
        let route = element("workout.route.preview", app)
        XCTAssertTrue(element("workout.run.distance", app).label.contains("4.28"))
        XCTAssertTrue(element("workout.run.duration", app).label.contains("41:12"))
        XCTAssertTrue(element("workout.run.pace", app).label.contains("9:38"))
        let strip = element("workout.zones.strip", app)
        let initial = try XCTUnwrap(strip.value as? String)
        XCTAssertTrue(initial.contains("41:12"), initial)
        XCTAssertFalse(initial.lowercased().contains("nan"))
        capture("run-detail", app)
        let mile = element("workout.run.split.2", app)
        XCTAssertTrue(mile.isHittable)
        XCTAssertGreaterThanOrEqual(mile.frame.height, 44)
        XCTAssertGreaterThanOrEqual(mile.frame.width, 44)
        mile.tap()
        XCTAssertTrue(mile.isSelected)
        XCTAssertTrue(element("workout.split.selection", app).label.contains("Mile 3"))
        XCTAssertTrue(route.isHittable)
        capture("run-split-selected", app)
        route.tap()
        element("workout.route.fit", app).tap()
        let done = element("workout.route.close", app)
        capture("run-map", app)
        done.tap()
        XCTAssertTrue(route.waitForExistence(timeout: 8))
        XCTAssertTrue(mile.isSelected)
        mile.tap()
        XCTAssertFalse(mile.isSelected)
        XCTAssertFalse(app.staticTexts["workout.split.selection"].exists)
        let last = element("workout.run.split.4", app)
        XCTAssertTrue(last.label.contains("0.28"), last.label)
        XCTAssertTrue(last.isHittable)
        capture("run-splits", app)
        // The zone legend is a lazy grid. Bring the whole control on screen
        // before a coordinate gesture, including the 44 pt buttons below it.
        if !strip.isHittable || strip.frame.maxY > app.frame.maxY - 100 {
            let from = app.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.75))
            from.press(forDuration: 0.08, thenDragTo: from.withOffset(.init(dx: 0, dy: -320)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        XCTAssertTrue(strip.isHittable)
        XCTAssertTrue(element("workout.zones.3", app).isHittable)
        let frame = strip.frame
        XCTAssertGreaterThanOrEqual(frame.height, 44)
        let third = strip.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.5))
        third.tap()
        let selected = element("workout.zones.3", app)
        XCTAssertTrue(selected.isSelected)
        XCTAssertTrue(selected.label.contains("13:00"), selected.label)
        XCTAssertTrue(selected.label.contains("134–152"), selected.label)
        capture("run-zone", app)
        third.press(forDuration: 0.1, thenDragTo: strip.coordinate(withNormalizedOffset: .init(dx: 0.77, dy: 0.5)),
                    withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertTrue(element("workout.zones.4", app).isSelected)
        XCTAssertTrue((strip.value as? String)?.contains("21:50") == true)
        XCTAssertEqual(strip.frame.minY, frame.minY, accuracy: 3)
        for zone in [0, 1, 2, 5] {
            let segment = element("workout.zones.\(zone)", app)
            XCTAssertGreaterThanOrEqual(segment.frame.height, 44)
            segment.tap()
            XCTAssertTrue(segment.isSelected)
        }
        element("workout.zones.5", app).tap()
        XCTAssertEqual(strip.value as? String, initial)
        third.press(forDuration: 0.05, thenDragTo: third.withOffset(.init(dx: 0, dy: -142)))
        XCTAssertLessThan(strip.frame.minY, frame.minY - 20)
        XCTAssertEqual(strip.value as? String, initial)
        let export = element("workout.route.export", app)
        if !export.isHittable { app.swipeUp() }
        XCTAssertTrue(export.isHittable)
    }

    @MainActor func testRecorderPauseResumeLapFinishAndReopen() {
        let app = launch("train", state: "live-run")
        defer { app.terminate() }
        let pause = element("train.live.pause", app, timeout: 35)
        XCTAssertTrue(element("train.live.gps", app).label.contains("±"))
        XCTAssertTrue(element("train.live.zone", app).label.contains("Zone"))
        capture("run-live", app)
        pause.tap()
        let resume = element("train.live.resume", app)
        let clock = element("train.live.elapsed", app)
        let frozen = clock.label
        XCTAssertTrue(element("train.live.gps", app).label.contains("paused"))
        capture("run-pause", app)
        XCTAssertEqual(clock.label, frozen)
        resume.tap()
        let lap = element("train.live.lap", app)
        lap.tap()
        element("train.live.currentLap", app)
        capture("run-lap", app)
        pause.tap()
        element("train.live.end", app).tap()
        let save = element("train.review.save", app)
        let pace = element("train.review.pace", app).label
        let zone = element("workout.zones.3", app).label
        capture("run-review", app)
        save.tap()
        let preview = element("workout.route.preview", app)
        let time = element("workout.run.duration", app).label
        let distance = element("workout.run.distance", app).label
        XCTAssertTrue(preview.isHittable)
        XCTAssertEqual(element("workout.run.pace", app).label, pace)
        XCTAssertEqual(element("workout.zones.3", app).label, zone)
        XCTAssertTrue(element("train.receipt.average", app).label.contains("Average BPM"))
        capture("run-receipt", app)
        element("train.receipt.detail", app).tap()
        XCTAssertTrue(app.navigationBars["Outdoor run"].waitForExistence(timeout: 10))
        XCTAssertEqual(element("workout.run.duration", app).label, time)
        XCTAssertEqual(element("workout.run.distance", app).label, distance)
        element("workout.route.preview", app)
        capture("run-saved", app)
        app.terminate()
        let again = launch("train", state: "live-run", reset: false)
        defer { again.terminate() }
        element("train.start.workout", again, timeout: 30)
        XCTAssertFalse(again.buttons["train.return"].exists)
        XCTAssertFalse(again.buttons["train.live.pause"].exists)
        // The editor preserves a custom title. Find the saved run, not a generic history entry.
        let completed = again.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'train.history.' AND label BEGINSWITH 'Morning run,'")).firstMatch
        XCTAssertTrue(completed.waitForExistence(timeout: 8))
        completed.tap()
        XCTAssertEqual(element("workout.run.duration", again).label, time)
        XCTAssertEqual(element("workout.run.distance", again).label, distance)
        element("workout.route.preview", again)
    }

    @MainActor func testCalendarAnnouncesEachRecoveryBand() {
        let app = launch("trends")
        defer { app.terminate() }
        element("plot.recovery", app, timeout: 35)
        let low = element("calendar.day.6", app)
        let high = element("calendar.day.29", app)
        XCTAssertTrue(low.label.contains("Low recovery"), low.label)
        XCTAssertTrue(high.label.contains("High recovery"), high.label)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar.day.' AND label CONTAINS 'Moderate recovery'")).firstMatch.exists)
        capture("trends-recovery", app)
        if !high.isHittable { app.swipeUp() }
        capture("calendar-recovery", app)
        low.tap()
        XCTAssertTrue(element("today.recovery", app).label.contains("29"))
    }

    @MainActor func testLargeTextKeepsRunZoneTargetsSeparate() {
        let app = launch("today", large: true)
        defer { app.terminate() }
        element("today.start", app, timeout: 35)
        findDay(app)
        let row = app.buttons["today.activity"].firstMatch
        for _ in 0..<6 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.isHittable)
        row.tap()
        _ = element("workout.route.preview", app)
        capture("run-large", app)
        let zone = app.buttons["workout.zones.4"].firstMatch
        for _ in 0..<4 where !zone.isHittable { app.swipeUp() }
        XCTAssertTrue(zone.isHittable)
        let neighbor = element("workout.zones.5", app)
        XCTAssertFalse(zone.frame.intersects(neighbor.frame))
        XCTAssertGreaterThanOrEqual(zone.frame.height, 44)
        XCTAssertGreaterThanOrEqual(zone.frame.width, 44)
        zone.tap()
        XCTAssertTrue(zone.isSelected)
        capture("run-large-zones", app)
    }

    @MainActor func testPlannedRunWithGPSOffNeverInventsRoute() {
        let app = launch("today")
        defer { app.terminate() }
        element("today.start", app, timeout: 35)
        let planned = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'today.plan.' AND label CONTAINS 'Easy run'")).firstMatch
        XCTAssertTrue(planned.waitForExistence(timeout: 10))
        planned.tap()
        XCTAssertEqual(element("Record GPS route", app).value as? String, "0")
        element("train.setup.start", app).tap()
        let pause = element("train.live.pause", app, timeout: 18)
        XCTAssertTrue(element("train.live.gps", app).label.contains("off"))
        XCTAssertTrue(element("train.live.distance", app).label.contains("—"))
        XCTAssertTrue(element("train.live.pace", app).label.contains("—"))
        capture("run-gps-off", app)
        pause.tap()
        element("train.live.end", app).tap()
        XCTAssertTrue(element("train.review.noDistance", app).label.contains("GPS was off"))
        element("train.review.save", app).tap()
        element("train.receipt.detail", app).tap()
        _ = element("workout.run.noRoute", app)
        XCTAssertFalse(app.buttons["workout.route.preview"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["workout.route.export"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["workout.run.split.0"].exists)
        capture("run-no-route", app)
    }
}
