import XCTest

final class WeekBuilderTests: XCTestCase {
    @MainActor func testCreateAndReopenWeeklySchedule() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-tab", "train", "--demo-reset",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        let build = app.buttons["train.builder"].firstMatch
        XCTAssertTrue(build.waitForExistence(timeout: 30))
        if !build.isHittable { app.swipeUp() }
        build.tap()
        let next = app.buttons["builder.next"]
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        capture("mix")
        next.tap()
        let day = app.buttons["builder.day.0"]
        XCTAssertTrue(day.waitForExistence(timeout: 5))
        day.tap()
        capture("week")
        app.buttons["builder.day.5"].tap()
        capture("saturday")
        next.tap()
        XCTAssertTrue(app.staticTexts["Review your plan"].waitForExistence(timeout: 6))
        capture("review")
        next.tap()
        XCTAssertTrue(build.waitForExistence(timeout: 8))
        capture("scheduled")
        app.terminate()
        app.launchArguments.removeAll { $0 == "--demo-reset" }
        app.launch()
        XCTAssertTrue(build.waitForExistence(timeout: 30))
        build.tap()
        XCTAssertTrue(app.buttons["End plan"].waitForExistence(timeout: 6))
    }
}
