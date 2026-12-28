import XCTest

final class PairedTrendUITests: XCTestCase {
    @MainActor func testPairsRespectBothEndsOfSelectedRange() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "trends",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let pairs = app.buttons["trends.pairs"]
        let summary = app.staticTexts["trends.pairs.summary"]
        XCTAssertTrue(app.descendants(matching: .any)["plot.recovery"].waitForExistence(timeout: 30))
        XCTAssertFalse(pairs.exists)
        app.buttons["7 days"].tap()
        app.buttons["trends.compare"].tap()
        app.buttons["trends.option.hrv"].tap()
        XCTAssertTrue(pairs.waitForExistence(timeout: 10))
        XCTAssertFalse(summary.exists)
        if !pairs.isHittable { app.swipeUp() }
        pairs.tap()
        XCTAssertTrue(summary.waitForExistence(timeout: 5))
        XCTAssertTrue(summary.label.contains("7 pairs"))
        let next = app.buttons["Compare on the next day"]
        if !next.isHittable { app.swipeUp() }
        next.tap()
        XCTAssertTrue(next.isSelected)
        XCTAssertTrue(summary.label.contains("6 pairs"))
        app.buttons["Compare on the same day"].tap()
        XCTAssertTrue(summary.label.contains("7 pairs"))
        pairs.tap()
        XCTAssertTrue(summary.waitForNonExistence(timeout: 5))
    }
}
