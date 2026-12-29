import XCTest

final class TrainingJourneyTests: XCTestCase {
    @MainActor private func start(_ tab: String, reset: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-tab", tab,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + (reset ? ["--demo-reset"] : [])
        app.launch()
        return app
    }

    @MainActor @discardableResult private func button(_ id: String, in app: XCUIApplication,
                    timeout: TimeInterval = 12, file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: timeout), "Missing \(id)", file: file, line: line)
        return button
    }

    @MainActor private func capture(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor private func finishAndVerify(_ app: XCUIApplication) {
        button("train.live.end", in: app).tap()
        let save = button("train.review.save", in: app)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        button("train.receipt.detail", in: app).tap()
        XCTAssertTrue(app.navigationBars.firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testStartPauseReviewSaveFromToday() {
        let app = start("today")
        let workoutRows = NSPredicate(format: "identifier BEGINSWITH 'train.history.' AND label BEGINSWITH[c] 'Running,'")
        button("today.start", in: app, timeout: 35).tap()
        let gps = app.switches["Record GPS route"].firstMatch
        if gps.waitForExistence(timeout: 4), gps.value as? String == "1" { gps.tap() }
        button("train.setup.start", in: app).tap()
        button("train.live.pause", in: app, timeout: 16).tap()
        button("train.live.resume", in: app).tap()
        button("train.live.pause", in: app).tap()
        button("train.live.end", in: app).tap()
        _ = button("train.review.save", in: app)
        button("Back", in: app).tap()
        XCTAssertTrue(button("train.live.resume", in: app).isHittable)
        XCTAssertFalse(app.buttons["train.receipt.detail"].exists)
        finishAndVerify(app)
        app.terminate()
        let relaunched = start("train", reset: false)
        XCTAssertTrue(button("train.start.workout", in: relaunched).isHittable)
        XCTAssertFalse(relaunched.buttons["train.return"].exists)
        let workout = relaunched.buttons.matching(workoutRows).firstMatch
        XCTAssertTrue(workout.waitForExistence(timeout: 8))
        XCTAssertFalse(workout.label.contains("41:12"), "Should show the new workout before the pre-existing example")
        workout.tap()
        XCTAssertTrue(relaunched.navigationBars.firstMatch.waitForExistence(timeout: 8))
    }

    @MainActor func testLogSetThenRestorePausedLift() {
        let app = start("train")
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Full body,'")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 35))
        capture("train", in: app)
        first.tap()
        let startButton = button("Start Lift", in: app)
        XCTAssertTrue(startButton.isHittable)
        let todayTab = button("Today", in: app)
        XCTAssertTrue(todayTab.isHittable)
        capture("routine", in: app)
        startButton.tap()
        let input = app.textFields["train.set.load"]
        XCTAssertTrue(input.waitForExistence(timeout: 16))
        let log = button("train.set.save", in: app)
        XCTAssertFalse(log.isEnabled, "Missing load cannot save as zero")
        XCTAssertFalse(app.buttons["train.setup.start"].exists)
        // XCTest may retain obscured elements in its snapshot. A user must
        // still be unable to hit the tab or routine through this presentation.
        XCTAssertTrue(input.isHittable)
        XCTAssertFalse(todayTab.exists && todayTab.isHittable)
        XCTAssertFalse(startButton.exists && startButton.isHittable)
        capture("lift-ready", in: app)
        input.tap()
        input.typeText("95")
        expectText("95", in: input)
        let quickSave = button("train.keyboard.save", in: app)
        XCTAssertTrue(quickSave.isHittable)
        XCTAssertFalse(log.exists)
        capture("lift-keyboard", in: app)
        quickSave.tap()
        let extend = button("+15s", in: app)
        XCTAssertTrue(extend.isHittable)
        capture("lift-rest", in: app)
        extend.tap()
        button("train.live.pause", in: app).tap()
        XCTAssertTrue(button("train.live.resume", in: app).exists)
        capture("lift-paused", in: app)
        app.terminate()
        let resumed = start("today", reset: false)
        XCTAssertTrue(button("train.live.resume", in: resumed).isHittable)
        let set = resumed.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Set 1,' AND label CONTAINS '95'")).firstMatch
        XCTAssertTrue(set.waitForExistence(timeout: 8))
        finishAndVerify(resumed)

        let note = "Paused squats"
        reveal(resumed.buttons["train.correction.open"].firstMatch, in: resumed).tap()
        let save = button("train.correction.save", in: resumed)
        XCTAssertFalse(save.isEnabled)
        let edit = resumed.buttons["train.correction.open"].firstMatch
        XCTAssertFalse(edit.exists && edit.isHittable)
        capture("lift-edit", in: resumed)
        let notes = resumed.descendants(matching: .any)["train.correction.notes"].firstMatch
        reveal(notes, in: resumed).tap()
        notes.typeText(note)
        replaceNumber("train.correction.weight", with: "105", in: resumed)
        replaceNumber("train.correction.reps", with: "6", in: resumed)
        XCTAssertTrue(save.isEnabled)
        save.tap()
        button("Save changes", in: resumed).tap()
        verifyCorrection(note: note, in: resumed)
        capture("lift-corrected", in: resumed)
        resumed.terminate()

        let reopened = start("train", reset: false)
        button("train.start.workout", in: reopened, timeout: 35)
        let history = reopened.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'train.history.' AND label BEGINSWITH[c] 'Full body,'"
        )).firstMatch
        reveal(history, in: reopened).tap()
        verifyCorrection(note: note, in: reopened)
        capture("lift-corrected-relaunched", in: reopened)
    }

    @MainActor private func replaceNumber(_ id: String, with value: String, in app: XCUIApplication) {
        let field = reveal(app.textFields[id].firstMatch, in: app)
        let old = field.value as? String ?? ""
        XCTAssertFalse(old.isEmpty)
        XCTAssertNotEqual(old, value)
        field.tap()
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count) + value)
        expectText(value, in: field)
    }

    @MainActor private func expectText(_ text: String, in field: XCUIElement) {
        // The keyboard service may return before the last accessibility value
        // commits on first use. Never type a second time or accept a prefix.
        if field.value as? String != text {
            let exact = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: field)
            XCTAssertEqual(XCTWaiter.wait(for: [exact], timeout: 3), .completed)
        }
        XCTAssertEqual(field.value as? String, text)
    }

    @MainActor private func verifyCorrection(note: String, in app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts[note].firstMatch.waitForExistence(timeout: 15))
        let corrected = app.staticTexts.matching(NSPredicate(
            format: "label == '105 lb × 6' OR label == '105 kg × 6'"
        )).firstMatch
        _ = reveal(corrected, in: app)
        XCTAssertEqual(app.buttons["workout.sets.exercise"].firstMatch.value as? String, "Expanded")
    }

    @MainActor private func reveal(_ target: XCUIElement, in app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        for _ in 0..<3 {
            if target.waitForExistence(timeout: 2), target.isHittable { return target }
            app.swipeUp()
        }
        XCTAssertTrue(target.waitForExistence(timeout: 3) && target.isHittable,
                      "Could not reveal \(target)", file: file, line: line)
        return target
    }
}
