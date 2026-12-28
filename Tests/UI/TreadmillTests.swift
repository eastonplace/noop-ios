import XCTest

/// Timed recording in a disposable demo library. No account, location or radio needed.
final class TreadmillTests: XCTestCase {
    @MainActor private func capture(_ name: String, in app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = name
        image.lifetime = .keepAlways
        add(image)
    }

    @MainActor func testTimedTreadmillDistanceAndUnitConversion() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--demo-reset", "--noop-qa", "--demo-tab", "train",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }

        func button(_ id: String, timeout: TimeInterval = 12) -> XCUIElement {
            let target = app.buttons[id].firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: timeout), "Missing \(id)")
            return target
        }

        button("train.start.workout", timeout: 35).tap()
        button("train.setup.activity").tap()
        let activity = app.buttons["Treadmill run"].firstMatch
        XCTAssertTrue(app.navigationBars["Activity"].waitForExistence(timeout: 10))
        for _ in 0..<3 {
            if activity.exists && activity.isHittable { break }
            app.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(activity.isHittable)
        activity.tap()
        let setup = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'GPS stays off'")).firstMatch
        XCTAssertTrue(setup.waitForExistence(timeout: 8))
        XCTAssertFalse(app.switches["Record GPS route"].exists)
        capture("treadmill-setup", in: app)
        button("train.setup.start").tap()
        let pause = button("train.live.pause", timeout: 16)
        // A timed run must span at least one whole FIT second, even on fast simulators.
        Thread.sleep(forTimeInterval: 1.5)
        pause.tap()
        let finish = button("train.live.end")
        XCTAssertEqual(finish.label, "Finish")
        finish.tap()

        let field = app.textFields["train.review.treadmillDistance"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let save = button("train.review.save")
        XCTAssertTrue(save.isEnabled, "Blank distance is optional")
        let units = app.otherElements["train.review.treadmillUnit"].firstMatch
        XCTAssertTrue(units.waitForExistence(timeout: 5))
        let miles = units.buttons["mi"]
        let kilometers = units.buttons["km"]
        XCTAssertNotEqual(miles.isSelected, kilometers.isSelected)
        let wasMiles = miles.isSelected
        let alternate = wasMiles ? kilometers : miles
        alternate.tap()
        XCTAssertTrue(alternate.isSelected)
        XCTAssertNotEqual(miles.isSelected, kilometers.isSelected)

        let scale = app.descendants(matching: .any)["train.review.effort"].firstMatch
        XCTAssertTrue(scale.waitForExistence(timeout: 5))
        XCTAssertEqual(scale.value as? String, "Unrated")
        scale.coordinate(withNormalizedOffset: .init(dx: 0.65, dy: 0.5)).tap()
        XCTAssertEqual(scale.value as? String, "7 / 10")
        button("train.review.clearEffort").tap()
        XCTAssertEqual(scale.value as? String, "Unrated")
        scale.coordinate(withNormalizedOffset: .init(dx: 0.55, dy: 0.5)).tap()
        XCTAssertEqual(scale.value as? String, "6 / 10")

        field.tap()
        field.typeText("0")
        XCTAssertTrue(app.staticTexts["Check the distance and unit, or leave it blank."].waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        capture("treadmill-invalid", in: app)
        field.typeText(".02")
        let committed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == '0.02'"), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [committed], timeout: 5), .completed)
        XCTAssertTrue(save.isEnabled && save.isHittable)
        capture("treadmill-distance", in: app)
        save.tap()

        // The receipt uses the original profile units, not the treadmill console's unit.
        let expected = wasMiles ? "0.01 mi" : "0.03 km"
        XCTAssertTrue(app.staticTexts[expected].firstMatch.waitForExistence(timeout: 12))
        XCTAssertTrue(app.staticTexts["Treadmill run"].firstMatch.exists)
        _ = button("train.receipt.detail")
        capture("treadmill-saved", in: app)
    }
}
