import XCTest

final class TrainingInsightsTests: XCTestCase {
    @MainActor private func launch(_ tab: String, fixture: String = "run", large: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-reset", "--demo-state", fixture, "--demo-tab", tab,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"] }
        app.launch()
        return app
    }

    @MainActor private func item(_ name: String, _ app: XCUIApplication, timeout: TimeInterval = 12,
                                 file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = app.descendants(matching: .any)[name].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: timeout), "Missing \(name)", file: file, line: line)
        return target
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "studio-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testTrainingLoadOpensFromPlanAndScrubsByDay() throws {
        let app = launch("train")
        defer { app.terminate() }
        let link = item("train.load", app, timeout: 35)
        XCTAssertTrue(link.isHittable)
        XCTAssertTrue(link.label.contains("7 days") && link.label.contains("42 days"), link.label)
        capture("train-with-load", app)
        link.tap()
        let chart = item("trends.trainingLoad.chart", app)
        let before = try XCTUnwrap(chart.value as? String)
        XCTAssertFalse(before.lowercased().contains("nan"))
        capture("load", app)
        let first = chart.coordinate(withNormalizedOffset: .init(dx: 0.87, dy: 0.51))
        let last = chart.coordinate(withNormalizedOffset: .init(dx: 0.29, dy: 0.51))
        first.press(forDuration: 0.12, thenDragTo: last, withVelocity: .slow, thenHoldForDuration: 0.1)
        XCTAssertNotEqual(chart.value as? String, before)
        capture("load-cursor", app)
        let y = chart.frame.minY
        last.press(forDuration: 0.05, thenDragTo: last.withOffset(.init(dx: 0, dy: -135)))
        XCTAssertLessThan(chart.frame.minY, y - 20)
        capture("load-weeks", app)
        let slider = item("trends.trainingLoad.slider", app)
        if !slider.isHittable || slider.frame.maxY > app.frame.height * 0.75 { app.swipeUp() }
        XCTAssertTrue(slider.isHittable)
        let value = try XCTUnwrap(slider.value as? String)
        slider.adjust(toNormalizedSliderPosition: 0.92)
        XCTAssertNotEqual(slider.value as? String, value)
        capture("load-tomorrow", app)
    }

    @MainActor func testPinningTrainingLoadKeepsOneComparisonAcrossTabs() throws {
        let app = launch("today")
        defer { app.terminate() }
        _ = item("today.start", app, timeout: 35)
        let edit = app.buttons["today.customize"].firstMatch
        for _ in 0..<4 where !edit.isHittable { app.swipeUp() }
        XCTAssertTrue(edit.isHittable)
        edit.tap()
        _ = item("sheet.close", app)
        let add = app.buttons["Add Training load"].firstMatch
        for _ in 0..<4 where !add.isHittable { app.swipeUp() }
        XCTAssertTrue(add.isHittable)
        add.tap()
        _ = item("Remove Training load", app)
        item("sheet.close", app).tap()
        let reading = app.buttons["today.trainingLoad"].firstMatch
        for _ in 0..<4 where !reading.isHittable { app.swipeUp() }
        XCTAssertTrue(reading.isHittable)
        XCTAssertFalse(reading.label.contains("Unavailable"))
        capture("load-today", app)
        reading.tap()
        let label = "trends.trainingLoad.chart"
        let original = try XCTUnwrap(item(label, app).value as? String)
        capture("load-pinned", app)
        item("sheet.close", app).tap()
        item("Train", app).tap()
        item("train.load", app).tap()
        XCTAssertEqual(item(label, app).value as? String, original)
        item("Today", app).tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        edit.tap()
        let remove = app.buttons["Remove Training load"].firstMatch
        for _ in 0..<4 where !remove.isHittable { app.swipeUp() }
        XCTAssertTrue(remove.isHittable)
        remove.tap()
        item("sheet.close", app).tap()
        XCTAssertTrue(reading.waitForNonExistence(timeout: 8))
        item("Train", app).tap()
        XCTAssertEqual(item(label, app).value as? String, original)
    }

    @MainActor func testTrainingLoadWithoutEnoughHistoryDoesNotShowFakeValues() {
        let app = launch("train", fixture: "calibrating")
        defer { app.terminate() }
        let link = item("train.load", app, timeout: 35)
        XCTAssertTrue(link.label.contains("3 of 14"), link.label)
        link.tap()
        let hero = item("trends.trainingLoad.hero", app)
        XCTAssertTrue(hero.label.contains("3 of 14"), hero.label)
        XCTAssertFalse(app.descendants(matching: .any)["trends.trainingLoad.tomorrow"].exists)
        capture("load-progress", app)
    }

    @MainActor private func openFitness(_ app: XCUIApplication) {
        // Calibration intentionally has no Recovery chart, but Insights is always reachable.
        _ = item("trends.screen", app, timeout: 35)
        let link = app.buttons["trends.fitness"].firstMatch
        for _ in 0..<6 where !link.isHittable { app.swipeUp() }
        XCTAssertTrue(link.isHittable)
        link.tap()
        XCTAssertTrue(app.navigationBars["Fitness age & VO₂ max"].waitForExistence(timeout: 12))
    }

    @MainActor func testFitnessChartsShareTheSelectedCivilDay() throws {
        let app = launch("trends")
        defer { app.terminate() }
        openFitness(app)
        let age = item("fitness.age.chart", app)
        let oxygen = item("fitness.oxygen.chart", app)
        let first = try XCTUnwrap(age.value as? String)
        let initial = try XCTUnwrap(oxygen.value as? String)
        XCTAssertTrue(first.contains("years"), first)
        XCTAssertTrue(initial.contains("mL/kg/min"), initial)
        let range = item("fitness.oxygen.range", app)
        XCTAssertTrue(range.label.contains("Middle 80 percent"), range.label)
        capture("fitness", app)
        age.coordinate(withNormalizedOffset: .init(dx: 0.3, dy: 0.6)).tap()
        let ageLabel = try XCTUnwrap(age.value as? String)
        let oxygenLabel = try XCTUnwrap(oxygen.value as? String)
        XCTAssertNotEqual(first, ageLabel)
        XCTAssertNotEqual(initial, oxygenLabel)
        XCTAssertEqual(ageLabel.split(separator: ",").dropLast(), oxygenLabel.split(separator: ",").dropLast())
        capture("fitness-cursor", app)
        item("fitness.latest", app).tap()
        XCTAssertEqual(age.value as? String, first)
        XCTAssertEqual(oxygen.value as? String, initial)
        app.swipeUp()
        let edit = item("fitness.edit", app)
        if !edit.isHittable { app.swipeUp() }
        capture("fitness-inputs", app)
        edit.tap()
        XCTAssertTrue(app.navigationBars["Profile"].waitForExistence(timeout: 8))
    }

    @MainActor func testIncompleteFitnessShowsInputsAndNeverDrawsAnEstimate() {
        let app = launch("trends", fixture: "calibrating")
        defer { app.terminate() }
        openFitness(app)
        let edit = item("fitness.edit", app)
        XCTAssertTrue(edit.isEnabled)
        XCTAssertFalse(app.descendants(matching: .any)["fitness.age.chart"].exists)
        XCTAssertFalse(app.descendants(matching: .any)["fitness.oxygen.chart"].exists)
        capture("fitness-learning", app)
    }

    @MainActor func testFitnessAtAccessibilitySize() {
        let app = launch("trends", large: true)
        defer { app.terminate() }
        openFitness(app)
        let age = item("fitness.age.chart", app)
        let oxygen = item("fitness.oxygen.chart", app)
        XCTAssertFalse(age.frame.intersects(oxygen.frame))
        XCTAssertGreaterThan(age.frame.height, 44)
        capture("fitness-large", app)
        for _ in 0..<4 where !oxygen.isHittable { app.swipeUp() }
        XCTAssertTrue(oxygen.isHittable)
        oxygen.tap()
        _ = item("fitness.latest", app)
    }
}
