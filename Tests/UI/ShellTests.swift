import XCTest

final class ShellTests: XCTestCase {
    @MainActor func sample(_ extra: [String] = []) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-reset", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extra
        app.launch()
        return app
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor func testLargeSavedHeartReading() {
        let app = sample(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        defer { app.terminate() }
        let heart = app.buttons["today.heartReading"].firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: 30))
        for _ in 0..<5 where !heart.isHittable { app.swipeUp() }
        XCTAssertTrue(heart.isHittable)
        XCTAssertFalse(heart.label.contains("Live"))
        capture("large-saved-heart", app)
        heart.tap()
        XCTAssertTrue(app.buttons["sheet.close"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.firstMatch.identifier.contains("Heart rate"))
        capture("large-heart-detail", app)
    }

    @MainActor func testTodayScoresAndHeartReadingOpenTheMatchingDetail() {
        let app = sample()
        defer { app.terminate() }
        let strain = app.buttons["today.strain"].firstMatch
        XCTAssertTrue(strain.waitForExistence(timeout: 30))
        XCTAssertTrue(strain.label.contains("14.8"))
        let scores = ["sleep", "recovery", "strain"].map { app.buttons["today." + $0].firstMatch }
        for score in scores {
            XCTAssertTrue(score.isHittable)
            XCTAssertGreaterThanOrEqual(score.frame.width, 44)
            XCTAssertGreaterThanOrEqual(score.frame.height, 44)
        }
        for (left, right) in zip(scores, scores.dropFirst()) {
            XCTAssertFalse(left.frame.intersects(right.frame))
        }
        capture("day-scores", app)
        strain.tap()
        let close = app.buttons["sheet.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars.firstMatch.identifier.contains("Strain"))
        close.tap()
        let heart = app.buttons["today.heartReading"].firstMatch
        XCTAssertTrue(heart.waitForExistence(timeout: 10))
        XCTAssertGreaterThanOrEqual(heart.frame.height, 44)
        heart.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        capture("heart-detail", app)
        XCTAssertTrue(app.navigationBars.firstMatch.identifier.contains("Heart rate"))
        close.tap()
        XCTAssertTrue(app.buttons["heart.range"].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor func testDayToNightAndBack() {
        let app = sample()
        XCTAssertTrue(app.buttons["today.recovery"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["today.recovery"].label.contains("84"))
        app.buttons["today.sleep"].tap()
        XCTAssertTrue(app.buttons["sleep.edit"].waitForExistence(timeout: 8))
        capture("sleep-overview", app)
        app.buttons["Trends"].firstMatch.tap()
        XCTAssertTrue(app.buttons["trends.compare"].waitForExistence(timeout: 8))
        capture("trends-overview", app)
        app.buttons["Today"].firstMatch.tap()
        XCTAssertTrue(app.buttons["today.heartRate"].waitForExistence(timeout: 8))
    }

    @MainActor func testEmptyStateIsActionable() {
        let app = sample(["--demo-state", "empty"])
        let action = app.buttons["today.connect"]
        XCTAssertTrue(action.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["today.recovery"].exists)
        capture("connect", app)
        action.tap()
        XCTAssertTrue(app.buttons["device.scan"].waitForExistence(timeout: 8))
        capture("pair", app)
    }

    @MainActor func testFirstLaunchAllowsExploringBeforePairing() {
        let app = sample(["--demo-state", "onboarding"])
        defer { app.terminate() }
        let skip = app.buttons["welcome.skip"].firstMatch
        XCTAssertTrue(skip.waitForExistence(timeout: 25))
        capture("welcome", app)
        skip.tap()
        XCTAssertTrue(app.buttons["today.connect"].waitForExistence(timeout: 15))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--demo-reset" }
        app.launch()
        XCTAssertTrue(app.buttons["today.connect"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["welcome.skip"].exists)
    }
}
