import XCTest

/// Simulator-only fixtures. The app never opens the paired library in these journeys.
final class DailyDetailTests: XCTestCase {
    @MainActor private func launch(_ tab: String, state: String = "run", reset: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-state", state, "--demo-tab", tab,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reset { app.launchArguments.append("--demo-reset") }
        app.launch()
        _ = item(tab + ".screen", app, timeout: 35)
        return app
    }

    @MainActor @discardableResult
    private func item(_ name: String, _ app: XCUIApplication, timeout: TimeInterval = 10,
                      file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = app.descendants(matching: .any)[name].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "Missing \(name)", file: file, line: line)
        return target
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "daily-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor private func move(_ app: XCUIApplication, by distance: CGFloat) {
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.1, dy: 0.8))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.1, dy: 0.8 - distance))
        start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.12)
    }

    @MainActor private func reveal(_ target: XCUIElement, _ app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 {
            if target.exists && target.isHittable { return }
            move(app, by: 0.38)
        }
        XCTAssertTrue(target.isHittable, "Unreachable \(target)", file: file, line: line)
    }

    @MainActor func testTodayOpensRangesAndHighlightWithoutDisplacingWorkouts() {
        let app = launch("today", state: "hybrid")
        defer { app.terminate() }
        let heart = item("today.heartReading", app)
        let sessions = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'today.plan.'"))
        let pending = sessions.firstMatch
        XCTAssertTrue(pending.waitForExistence(timeout: 10))
        XCTAssertLessThan(pending.frame.maxY, heart.frame.minY)
        if let finished = app.buttons.matching(identifier: "today.activity").allElementsBoundByIndex.first {
            XCTAssertLessThan(finished.frame.maxY, pending.frame.minY)
        }
        capture("today", app)
        app.swipeUp()
        let detail = item("today.ranges", app)
        XCTAssertFalse(app.buttons["link.journal"].exists || app.buttons["link.breathe"].exists)
        detail.tap()
        XCTAssertTrue(item("today.range.restingHR", app).label.contains("14 days"))
        app.swipeUp()
        capture("today-metrics", app)
        let highlight = item("today.highlight", app)
        XCTAssertTrue(highlight.label.contains("prior 7 days"))
        highlight.tap()
        _ = item("plot.recovery", app)
    }

    @MainActor func testWeekExpandsAndChangesWithDate() {
        let app = launch("train", state: "hybrid")
        defer { app.terminate() }
        let progress = item("train.week.summary", app)
        let builder = item("train.builder", app)
        XCTAssertTrue(builder.label.contains("Manage training plan"))
        XCTAssertTrue(item("train.load", app).isHittable)
        XCTAssertTrue(progress.label.contains("planned workouts completed"))
        capture("train", app)
        progress.tap()
        _ = item("train.week.details", app)
        capture("train-breakdown", app)
        app.buttons["Next week"].firstMatch.tap()
        XCTAssertTrue(app.descendants(matching: .any)["train.week.details"].firstMatch.waitForNonExistence(timeout: 6))
        XCTAssertTrue(item("train.week.summary", app).label.contains("0 of"))
    }

    @MainActor func testSleepWeekSelectsResetsAndPreviewsWithoutMovingAlarm() {
        let app = launch("sleep")
        defer { app.terminate() }
        _ = item("sleep.stages", app)
        _ = item("sleep.coach", app)
        capture("sleep", app)
        let nights = app.buttons.matching(NSPredicate(format: "identifier MATCHES 'sleep[.]week[.][0-9]{4}-[0-9]{2}-[0-9]{2}'"))
        reveal(nights.element(boundBy: 4), app)
        XCTAssertEqual(nights.count, 7)
        let selected = nights.element(boundBy: 3)
        XCTAssertGreaterThanOrEqual(selected.frame.height, 44)
        selected.tap()
        XCTAssertTrue(selected.isSelected)
        _ = item("sleep.week.open", app)
        capture("night", app)
        item("sleep.week.reset", app).tap()
        XCTAssertFalse(selected.isSelected)
        capture("sleep-week", app)
        let later = app.buttons["sleep.plan.later"]
        reveal(later, app)
        app.swipeUp()
        let alarm = item("sleep.alarms", app)
        let alarmLabel = alarm.label
        let bed = item("sleep.plan.bed", app)
        let wake = item("sleep.plan.wake", app)
        let original = (bed.label, wake.label)
        capture("tonight", app)
        later.tap()
        XCTAssertNotEqual(bed.label, original.0)
        XCTAssertNotEqual(wake.label, original.1)
        XCTAssertEqual(alarm.label, alarmLabel)
        capture("wake-preview", app)
        item("sleep.plan.reset", app).tap()
        XCTAssertEqual(bed.label, original.0)
        XCTAssertEqual(wake.label, original.1)
        XCTAssertEqual(alarm.label, alarmLabel)
    }

    @MainActor func testTrendChangesPairedDaysAndCalendarPages() {
        let app = launch("trends")
        defer { app.terminate() }
        _ = item("plot.recovery", app)
        let change = app.buttons["trends.change.recovery"]
        XCTAssertTrue(change.waitForExistence(timeout: 12))
        capture("trends", app)
        move(app, by: 0.42)
        reveal(change, app)
        change.tap()
        XCTAssertTrue(item("trends.change.detail", app).label.contains("30 of 30 days"))
        capture("trends-period", app)
        change.tap()
        let strain = app.buttons["Prior strain"].firstMatch
        reveal(strain, app)
        strain.tap()
        XCTAssertTrue(strain.isSelected)
        XCTAssertTrue(item("trends.pattern.strain", app).label.contains("29 paired days"))
        capture("trends-pairs", app)
        app.swipeUp()
        reveal(app.buttons["trends.fitness"], app)
        XCTAssertTrue(app.buttons["trends.insights"].isHittable && app.buttons["trends.fitness"].isHittable)
        capture("trends-calendar", app)
        let range = app.buttons["90 days"].firstMatch
        for _ in 0..<6 where !range.isHittable { app.swipeDown() }
        range.tap()
        XCTAssertTrue(range.isSelected)
        let prev = app.buttons["trends.calendar.previous"]
        reveal(prev, app)
        let dates = item("trends.calendar.interval", app)
        let newest = dates.label
        let next = app.buttons["trends.calendar.next"]
        XCTAssertFalse(next.isEnabled)
        prev.tap()
        XCTAssertNotEqual(dates.label, newest)
        XCTAssertTrue(next.isEnabled)
        app.swipeUp()
        XCTAssertTrue(prev.isHittable && next.isHittable)
        capture("trends-earlier", app)
        next.tap()
        XCTAssertEqual(dates.label, newest)
    }

    @MainActor func testOptionalFeaturesAreOffAndPersistAfterOptIn() {
        let app = launch("today")
        item("app.settings", app).tap()
        item("settings.features", app).tap()
        func choice(_ id: String, _ expected: Bool, change: Bool = false,
                    file: StaticString = #filePath, line: UInt = #line) {
            let control = app.switches["features." + id].firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 8), file: file, line: line)
            if change {
                reveal(control, app)
                control.coordinate(withNormalizedOffset: .init(dx: 0.93, dy: 0.5)).tap()
            }
            XCTAssertEqual(control.value as? String, expected ? "1" : "0", id, file: file, line: line)
        }
        for id in ["plans", "coach"] { choice(id, true) }
        for id in ["breathe", "journal", "hydration", "caffeine", "mood"] { choice(id, false) }
        capture("features", app)
        choice("hydration", true, change: true)
        choice("journal", true)
        choice("journal", false, change: true)
        choice("hydration", false)
        choice("journal", true, change: true)
        choice("hydration", true)
        choice("caffeine", false)
        choice("breathe", true, change: true)
        choice("coach", false, change: true)
        choice("plans", false, change: true)
        app.terminate()
        let reopened = launch("today", reset: false)
        defer { reopened.terminate() }
        _ = item("today.recovery", reopened)
        XCTAssertFalse(reopened.buttons["today.coach"].exists)
        reopened.swipeUp()
        reveal(reopened.buttons["link.breathe"], reopened)
        XCTAssertTrue(reopened.buttons["link.journal"].isHittable)
        reopened.buttons["Train"].firstMatch.tap()
        _ = item("train.screen", reopened)
        XCTAssertFalse(reopened.buttons["train.builder"].exists)
        XCTAssertFalse(reopened.buttons["train.plan"].exists)
    }
}
