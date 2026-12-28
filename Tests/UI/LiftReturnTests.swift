import XCTest

final class LiftReturnTests: XCTestCase {
    @MainActor private func openLift() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-reset", "--demo-tab", "train",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let routine = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Full body,'")).firstMatch
        XCTAssertTrue(routine.waitForExistence(timeout: 35))
        routine.tap()
        tap("Start Lift", in: app)
        XCTAssertTrue(app.textFields["train.set.load"].waitForExistence(timeout: 16))
        return app
    }

    @MainActor private func tap(_ id: String, in app: XCUIApplication,
                                file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[id].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), "Missing \(id)", file: file, line: line)
        button.tap()
    }

    @MainActor private func capture(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testUnloggedLiftFieldsSurviveMinimize() {
        let app = openLift()
        defer { app.terminate() }
        let load = app.textFields["train.set.load"]
        load.tap()
        load.typeText("115")
        tap("train.live.minimize", in: app)
        tap("Today", in: app)
        XCTAssertTrue(app.buttons["today.dateButton"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["train.resume"].isHittable)
        XCTAssertFalse(app.buttons["today.start"].exists)
        tap("Train", in: app)
        XCTAssertTrue(app.buttons["train.resume"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["train.return"].exists)
        capture("lift-return-strip", in: app)
        tap("train.resume", in: app)
        XCTAssertTrue(load.waitForExistence(timeout: 8))
        XCTAssertEqual(load.value as? String, "115")
        XCTAssertFalse(app.buttons["train.set.undo"].exists)
        tap("train.set.save", in: app)
        load.tap()
        XCTAssertTrue(app.buttons["+15s"].isHittable)
        XCTAssertTrue(app.buttons["Skip"].isHittable)
        XCTAssertTrue(app.buttons["train.keyboard.save"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["train.keyboard.save"].isHittable)
        capture("lift-keyboard-during-rest", in: app)
    }

    @MainActor func testQuickLiftOpensExerciseReviewAndKeepsSavedRoutinesSeparate() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-reset", "--demo-tab", "train",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let quick = app.buttons["train.start.lift"].firstMatch
        XCTAssertTrue(quick.waitForExistence(timeout: 30))
        let picker = app.navigationBars["Add exercise"].firstMatch
        quick.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        tap("Cancel", in: app)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 8))
        XCTAssertFalse(app.buttons["train.return"].exists)
        XCTAssertFalse(app.buttons["train.resume"].exists)
        quick.tap()
        XCTAssertTrue(picker.waitForExistence(timeout: 8))
        let add = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Add ' AND label != 'Add exercise'")).firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 8))
        let name = String(add.label.dropFirst(4))
        XCTAssertFalse(name.isEmpty)
        add.tap()
        XCTAssertTrue(app.buttons["train.setup.start"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Choose a routine"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists)
        XCTAssertFalse(app.buttons["train.live.end"].exists)
        capture("quick-lift-review", in: app)
        tap("Cancel", in: app)
        XCTAssertTrue(quick.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["train.resume"].exists)
        tap("See all", in: app)
        XCTAssertTrue(app.navigationBars["Lift"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Full body,'")).firstMatch.exists)
        capture("saved-routines", in: app)
    }

    @MainActor func testPickerSeparatesInstructionsAndAdd() {
        let app = openLift()
        defer { app.terminate() }
        tap("train.move.choose", in: app)
        tap("Add exercise", in: app)
        let search = app.textFields["train.exercise.search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        let unrelated = app.buttons["Add 3/4 sit-up"].firstMatch
        XCTAssertTrue(unrelated.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("dumbbell goblet")
        XCTAssertTrue(unrelated.waitForNonExistence(timeout: 8))
        tap("train.exercise.search.clear", in: app)
        XCTAssertTrue(unrelated.waitForExistence(timeout: 8))
        search.typeText("dumbbell goblet")
        XCTAssertEqual(search.value as? String, "dumbbell goblet")
        let name = "Dumbbell goblet squat"
        let inspect = "View \(name) instructions"
        XCTAssertTrue(app.buttons[inspect].waitForExistence(timeout: 8))
        capture("lift-exercise-picker", in: app)
        tap(inspect, in: app)
        XCTAssertTrue(app.navigationBars["Exercise"].waitForExistence(timeout: 8))
        tap("Done", in: app)
        tap("Add \(name)", in: app)
        XCTAssertTrue(app.buttons["train.move.choose"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS %@", name)).firstMatch.exists)
        XCTAssertFalse(app.buttons["train.set.undo"].exists)
    }
}
