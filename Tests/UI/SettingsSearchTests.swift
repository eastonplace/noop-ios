import XCTest

final class SettingsSearchTests: XCTestCase {
    @MainActor func testFindCalibrationByItsVisibleName() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "today",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let settings = app.buttons["app.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 35))
        settings.tap()
        let field = app.textFields["settings.search"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("Calibration")
        let hidden = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
                                               object: app.buttons["settings.live"])
        XCTAssertEqual(XCTWaiter.wait(for: [hidden], timeout: 5), .completed)
        let row = app.buttons["settings.calibration"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(row.isHittable)
        let clear = app.buttons["settings.search.clear"]
        clear.tap()
        XCTAssertTrue(app.buttons["settings.live"].waitForExistence(timeout: 5))
        field.typeText("no-such-setting")
        XCTAssertTrue(app.staticTexts["No matching settings"].waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(app.buttons["settings.profile"].waitForExistence(timeout: 5))
    }
}
