import XCTest

final class CoachPlanTests: XCTestCase {
    @MainActor func testScheduleOnlyAfterReviewAndReopenThreeLiftDays() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let sample = ["--noop-qa", "--demo-seed", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launchArguments = sample + ["--demo-reset", "--demo-screen", "coach"]
        app.launch()
        defer { app.terminate() }

        let privacy = app.buttons["coach.privacy"]
        XCTAssertTrue(privacy.waitForExistence(timeout: 35))
        privacy.tap()
        let personal = app.switches["Use my records"].firstMatch
        XCTAssertTrue(personal.waitForExistence(timeout: 8))
        // SwiftUI exposes the label and switch as one wide accessibility frame.
        personal.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(personal.value as? String, "1")
        app.buttons["Save"].firstMatch.tap()
        let field = app.textFields["coach.composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Build a 3-day push pull legs plan, 35 minutes, dumbbells")
        app.buttons["coach.send"].firstMatch.tap()
        let review = app.buttons["coach.plan.review"].firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 12))
        review.tap()
        let calendar = app.switches["coach.plan.calendar"].firstMatch
        XCTAssertTrue(calendar.waitForExistence(timeout: 8))
        let save = app.buttons["coach.plan.save"].firstMatch
        XCTAssertEqual(save.label, "Save to Lift")
        let preview = XCTAttachment(screenshot: app.screenshot())
        preview.name = "lift-plan-review"
        preview.lifetime = .keepAlways
        add(preview)
        calendar.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(calendar.value as? String, "1")
        let scheduled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == 'Save and schedule'"), object: save)
        XCTAssertEqual(XCTWaiter.wait(for: [scheduled], timeout: 5), .completed)
        XCTAssertTrue(app.datePickers.firstMatch.exists || app.buttons["Date Picker"].firstMatch.exists)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        let saved = app.descendants(matching: .any)["coach.plan.saved"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 8))
        XCTAssertFalse(review.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Nothing has been saved'")).firstMatch.exists)
        app.terminate()

        app.launchArguments = sample + ["--demo-tab", "train"]
        app.launch()
        let schedule = app.buttons["train.schedule"].firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 30))
        schedule.tap()
        for name in ["Push · 1", "Pull · 2", "Legs · 3"] {
            let rows = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name))
            XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 8), "Missing \(name)")
            XCTAssertEqual(rows.count, 1, "Schedule must not contain duplicate plans")
        }
        XCTAssertFalse(app.staticTexts["Completed"].exists)
        let calendarView = XCTAttachment(screenshot: app.screenshot())
        calendarView.name = "lift-schedule"
        calendarView.lifetime = .keepAlways
        add(calendarView)
        let edit = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Push · 1'")).firstMatch
        XCTAssertTrue(edit.identifier.hasPrefix("train.plan.edit."))
        let plan = String(edit.identifier.dropFirst("train.plan.edit.".count))
        let start = app.buttons["train.plan.open." + plan]
        XCTAssertTrue(start.isHittable && !start.frame.intersects(edit.frame))
        edit.tap()
        XCTAssertTrue(app.buttons["train.plan.save"].waitForExistence(timeout: 8))
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["train.setup.start"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.staticTexts["Push · 1"].firstMatch.exists)
        XCTAssertFalse(app.buttons["train.live.pause"].exists)
    }
}
