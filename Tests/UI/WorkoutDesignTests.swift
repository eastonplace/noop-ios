import XCTest

/// A completed prior day is available even in the first minute after midnight.
final class WorkoutDesignTests: XCTestCase {
    @MainActor private func launch(_ tab: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-reset", "--demo-state", "studio",
                               "--demo-tab", tab, "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        item(tab + ".screen", app, timeout: 40)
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
        shot.name = "workout-" + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor private func reveal(_ target: XCUIElement, _ app: XCUIApplication,
                                   file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 {
            if target.exists, target.isHittable, target.frame.maxY <= app.frame.maxY - 65 { return }
            let from = app.coordinate(withNormalizedOffset: .init(dx: 0.15, dy: 0.8))
            from.press(forDuration: 0.05, thenDragTo: from.withOffset(.init(dx: 0, dy: -308)),
                       withVelocity: .slow, thenHoldForDuration: 0.12)
        }
        XCTAssertTrue(target.isHittable, "Unreachable \(target)", file: file, line: line)
    }

    @MainActor func testWorkingSetsPersonalBestAndComparison() {
        let app = launch("trends")
        defer { app.terminate() }
        item("calendar.day.28", app, timeout: 15).tap()
        item("Back to today", app)
        let lift = app.buttons.matching(NSPredicate(format: "identifier == 'today.activity' AND label CONTAINS '14 sets'")).firstMatch
        XCTAssertTrue(lift.waitForExistence(timeout: 12))
        XCTAssertTrue(lift.label.contains("12,850 lb"))
        capture("day", app)
        lift.tap()
        let chest = item("workout.muscle.Chest", app)
        let back = item("workout.muscle.Back", app)
        XCTAssertTrue(chest.label.contains("4 working sets"))
        XCTAssertTrue(app.staticTexts["45:18"].exists || app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS '45:18'")).firstMatch.exists)
        XCTAssertTrue(app.buttons["workout.detail.share"].isHittable)
        capture("lift", app)
        chest.tap()
        XCTAssertTrue(chest.isSelected)
        let moves = item("workout.muscle.exercises", app)
        XCTAssertTrue(moves.label.contains("Barbell bench press"))
        capture("chest", app)
        back.tap()
        XCTAssertFalse(chest.isSelected)
        XCTAssertTrue(back.isSelected)
        XCTAssertTrue(moves.label.contains("Barbell bent over row"))
        back.tap()
        XCTAssertFalse(back.isSelected)
        let compare = app.buttons["workout.compare"].firstMatch
        reveal(compare, app)
        let best = item("workout.bests", app)
        XCTAssertTrue(best.label.contains("155 lb"), best.label)
        XCTAssertTrue(best.label.contains("Barbell bench press"), best.label)
        compare.tap()
        let choose = item("workout.compare.choose", app)
        let volume = item("workout.compare.Volume · lb", app)
        XCTAssertTrue(volume.label.contains("+320"), volume.label)
        reveal(volume, app)
        capture("compare", app)
        let previous = choose.label
        choose.tap()
        let options = app.buttons.matching(identifier: "workout.compare.option")
        XCTAssertTrue(options.element(boundBy: 1).waitForExistence(timeout: 8))
        options.element(boundBy: 1).tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 8))
        XCTAssertNotEqual(choose.label, previous)
        XCTAssertTrue(volume.label.contains("+320"))
        let exercise = app.buttons.matching(identifier: "workout.sets.exercise").firstMatch
        reveal(exercise, app)
        XCTAssertEqual(exercise.value as? String, "Collapsed")
        exercise.tap()
        XCTAssertEqual(exercise.value as? String, "Expanded")
        item("Done", app).tap()
        item("Back to today", app)
        XCTAssertTrue(lift.isHittable)
        let sport = app.buttons.matching(NSPredicate(format: "identifier == 'today.activity' AND label CONTAINS 'Pickleball'")).firstMatch
        XCTAssertTrue(sport.waitForExistence(timeout: 8))
        sport.tap()
        item("workout.zones.strip", app)
        XCTAssertFalse(app.buttons["workout.muscle.Chest"].exists)
        XCTAssertFalse(app.buttons["workout.route.preview"].exists)
        capture("sport", app)
    }

    @MainActor func testRunsCanUseAnOfflinePreviewAndKeepTheSelectedSplit() {
        let app = launch("today")
        defer { app.terminate() }
        item("app.settings", app).tap()
        item("settings.features", app).tap()
        let control = app.switches["features.runMaps"].firstMatch
        reveal(control, app)
        XCTAssertEqual(control.value as? String, "1")
        control.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5)).tap()
        XCTAssertEqual(control.value as? String, "0")
        app.terminate()
        app.launchArguments.removeAll { $0 == "--demo-reset" }
        app.launch()
        item("app.settings", app, timeout: 35).tap()
        item("settings.features", app).tap()
        reveal(control, app)
        XCTAssertEqual(control.value as? String, "0")
        item("BackButton", app).tap()
        item("settings.done", app).tap()
        item("Train", app).tap()
        let button = app.buttons["train.highlights"].firstMatch
        reveal(button, app)
        button.tap()
        item("highlights.screen", app)
        if Calendar.current.component(.day, from: Date()) <= 2 { item("Previous month", app).tap() }
        let runs = app.buttons["highlights.runs"].firstMatch
        reveal(runs, app)
        runs.tap()
        let run = app.buttons["highlights.run"].firstMatch
        let route = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS 'Route available'"), object: run)
        XCTAssertEqual(XCTWaiter.wait(for: [route], timeout: 10), .completed)
        capture("routes", app)
        run.tap()
        let preview = item("workout.route.preview", app)
        XCTAssertTrue(preview.value as? String == "One recorded section")
        let split = item("workout.run.split.0", app)
        split.tap()
        XCTAssertTrue(split.isSelected)
        XCTAssertTrue(preview.isHittable)
        capture("outline", app)
    }

    @MainActor func testHighlightsCanInspectDayAndFollowPersonalRecord() {
        let app = launch("train")
        defer { app.terminate() }
        let button = app.buttons["train.highlights"].firstMatch
        reveal(button, app)
        button.tap()
        item("highlights.screen", app)
        let chart = app.descendants(matching: .any)["highlights.chart"].firstMatch
        let day = Calendar.current.component(.day, from: Date())
        if day <= 2 { item("Previous month", app).tap() }
        XCTAssertTrue(chart.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["highlights.share"].isHittable)
        capture("month", app)
        XCTAssertEqual(chart.value as? String, "Entire month")
        let midpoint = chart.coordinate(withNormalizedOffset: .init(dx: 0.47, dy: 0.5))
        midpoint.tap()
        let selected = chart.value as? String
        XCTAssertNotNil(selected)
        XCTAssertNotEqual(selected, "Entire month")
        midpoint.press(forDuration: 0.08, thenDragTo: chart.coordinate(withNormalizedOffset: .init(dx: 0.73, dy: 0.5)),
                       withVelocity: .slow, thenHoldForDuration: 0.15)
        XCTAssertNotEqual(chart.value as? String, selected)
        capture("month-day", app)
        let records = app.buttons["highlights.records"].firstMatch
        reveal(records, app)
        records.tap()
        let items = app.buttons.matching(identifier: "records.open")
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(items.firstMatch.label.contains("Longest run"))
        capture("records", app)
        let bench = items.matching(NSPredicate(format: "label CONTAINS 'Barbell bench press'")).firstMatch
        reveal(bench, app)
        XCTAssertTrue(bench.label.contains("155 lb"))
        bench.tap()
        XCTAssertTrue(item("workout.muscle.Chest", app).isHittable)
    }
}
