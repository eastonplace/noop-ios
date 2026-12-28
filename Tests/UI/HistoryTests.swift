import XCTest

final class HistoryTests: XCTestCase {
    @MainActor private func sample(_ tab: String, missed: Bool = false, reset: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-tab", tab, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if missed { app.launchArguments += ["--demo-state", "missed"] }
        if reset { app.launchArguments += ["--demo-reset"] }
        app.launch()
        return app
    }

    @MainActor func testChangingADayUpdatesEveryVisibleTabAndKeepsTheCalendarComplete() {
        let app = sample("trends")
        let first = app.buttons["calendar.day.0"]
        XCTAssertTrue(first.waitForExistence(timeout: 35))
        XCTAssertTrue(app.buttons["calendar.day.29"].isSelected)
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'calendar.day.'")).count, 30)
        first.tap()
        XCTAssertTrue(app.buttons["today.dateButton"].waitForExistence(timeout: 12))
        let past = app.buttons["today.dateButton"].label.replacingOccurrences(of: "Today, ", with: "")
        XCTAssertTrue(app.buttons["Back to today"].exists)
        app.buttons["Train"].firstMatch.tap()
        XCTAssertTrue(app.buttons["train.dateButton"].waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["train.dateButton"].label.contains(past))
        app.buttons["Sleep"].firstMatch.tap()
        XCTAssertTrue(app.buttons["sleep.dateButton"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["sleep.dateButton"].label.contains(past))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label == 'Back to today'")).count, 1)
        XCTAssertFalse(app.buttons["today.dateButton"].exists)
        XCTAssertFalse(app.buttons["train.dateButton"].exists)
        XCTAssertFalse(app.buttons["trends.dateButton"].exists)
        app.buttons["Back to today"].tap()
        XCTAssertFalse(app.buttons["Back to today"].exists)
        app.buttons["Today"].firstMatch.tap()
        XCTAssertTrue(app.buttons["today.recovery"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["today.recovery"].label.contains("84"))
    }

    @MainActor func testMissingScoresArePreviewedAndOnlySavedAfterConfirmation() {
        let app = sample("today", missed: true)
        let link = app.buttons["history.review"]
        XCTAssertTrue(link.waitForExistence(timeout: 25))
        link.tap()
        XCTAssertTrue(app.buttons["history.preview"].waitForExistence(timeout: 10))
        app.buttons["history.preview"].tap()
        let save = app.buttons["history.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 12))
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "scores-preview"
        preview.lifetime = .keepAlways
        add(preview)
        save.tap()
        let cancel = app.alerts.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 8))
        cancel.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 10))
        app.terminate()
        let again = sample("today", missed: true, reset: false)
        XCTAssertTrue(again.buttons["history.review"].waitForExistence(timeout: 25))
        again.buttons["history.review"].tap()
        again.buttons["history.preview"].tap()
        XCTAssertTrue(again.buttons["history.save"].waitForExistence(timeout: 12))
        again.buttons["history.save"].tap()
        let confirm = again.alerts.buttons["Save estimates"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.tap()
        XCTAssertTrue(again.descendants(matching: .any)["history.saved"].waitForExistence(timeout: 12)
            || again.descendants(matching: .any)["today.estimated"].exists)
        again.terminate()
        let reopened = sample("today", missed: true, reset: false)
        XCTAssertTrue(reopened.descendants(matching: .any)["today.estimated"].waitForExistence(timeout: 25))
        XCTAssertFalse(reopened.buttons["history.review"].exists)
        let result = XCTAttachment(screenshot: reopened.screenshot())
        result.name = "scores-reopened"
        result.lifetime = .keepAlways
        add(result)
    }

    @MainActor func testMissedNightReviewRequiresAnExplicitSaveAndSurvivesRestart() {
        let app = sample("sleep", missed: true)
        let find = app.buttons["sleep.find"]
        XCTAssertTrue(find.waitForExistence(timeout: 35))
        find.tap()
        let review = app.buttons["sleep.review"]
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["sleep.none"].exists)
        XCTAssertFalse(app.buttons["sleep.manual"].exists)
        XCTAssertFalse(app.buttons["sleep.edit"].exists)
        review.tap()
        XCTAssertTrue(app.buttons["sleep.edit.save"].waitForExistence(timeout: 8))
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["sleep.none"].exists)
        XCTAssertFalse(app.buttons["sleep.manual"].exists)
        XCTAssertFalse(app.buttons["sleep.edit"].exists)
        review.tap()
        app.buttons["sleep.edit.save"].tap()
        XCTAssertTrue(app.buttons["sleep.edit"].waitForExistence(timeout: 10))
        app.terminate()
        let reopened = sample("sleep", missed: true, reset: false)
        XCTAssertTrue(reopened.buttons["sleep.edit"].waitForExistence(timeout: 30))
        XCTAssertFalse(reopened.buttons["sleep.review"].exists)
    }

    @MainActor func testDismissedSleepDoesNotReturnOrCreateADay() {
        let app = sample("sleep", missed: true)
        let find = app.buttons["sleep.find"]
        XCTAssertTrue(find.waitForExistence(timeout: 35))
        find.tap()
        let dismiss = app.buttons["sleep.dismiss"]
        XCTAssertTrue(dismiss.waitForExistence(timeout: 10))
        dismiss.tap()
        XCTAssertTrue(find.waitForExistence(timeout: 10))
        app.terminate()
        let reopened = sample("sleep", missed: true, reset: false)
        XCTAssertTrue(reopened.buttons["sleep.find"].waitForExistence(timeout: 30))
        reopened.buttons["sleep.find"].tap()
        XCTAssertTrue(reopened.staticTexts["sleep.find.status"].waitForExistence(timeout: 10))
        XCTAssertFalse(reopened.buttons["sleep.review"].exists)
        XCTAssertFalse(reopened.buttons["sleep.edit"].exists)
    }
}
