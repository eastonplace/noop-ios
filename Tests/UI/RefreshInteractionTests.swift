import XCTest

/// Exercise real drags and nested sheet dismissal on the isolated demo store.
@MainActor
final class RefreshInteractionTests: XCTestCase {
    private func launch(_ tab: String = "today", sync: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-reset", "--demo-tab", tab,
                               "--demo-state", "activity", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if sync { app.launchArguments += ["--live-qa", "--sync-qa"] }
        app.launch()
        XCTAssertTrue(app.buttons["\(tab).dateButton"].waitForExistence(timeout: 35))
        return app
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let frame = XCTAttachment(screenshot: app.screenshot())
        frame.name = name
        frame.lifetime = .keepAlways
        add(frame)
    }

    func testPullAndSyncLeaveTheReadingsInPlace() throws {
        let app = launch(sync: true)
        defer { app.terminate() }
        let hrv = app.buttons["today.hrv"]
        let stress = app.buttons["today.stress"]
        let battery = app.buttons["app.battery"]
        XCTAssertTrue(hrv.waitForExistence(timeout: 15))
        XCTAssertTrue(stress.exists)
        XCTAssertEqual(battery.value as? String, "14 blocks saved")
        XCTAssertGreaterThanOrEqual(battery.frame.width, 44)
        let readings = [hrv, stress, battery]
        let positions = readings.map(\.frame)
        let values = try readings.map { try XCTUnwrap($0.value as? String) }
        let start = app.coordinate(withNormalizedOffset: .init(dx: 0.48, dy: 0.32))
        start.press(forDuration: 0.06, thenDragTo: start.withOffset(.init(dx: 0, dy: 310)),
                    withVelocity: .slow, thenHoldForDuration: 0.22)
        for (i, reading) in readings.enumerated() {
            XCTAssertTrue(reading.isHittable)
            XCTAssertEqual(reading.frame.midY, positions[i].midY, accuracy: 2)
            XCTAssertEqual(reading.frame.midX, positions[i].midX, accuracy: 2)
            XCTAssertEqual(reading.value as? String, values[i])
        }
        capture("Refreshing Today", in: app)
        let range = app.buttons["heart.range"]
        range.tap()
        let six = app.buttons["heart.range.6"]
        XCTAssertTrue(six.waitForExistence(timeout: 4))
        capture("Heart rate ranges", in: app)
        six.tap()
        XCTAssertEqual(range.value as? String, "6 hours")
        XCTAssertFalse(six.exists)
        battery.tap()
        let progress = app.descendants(matching: .any)["device.syncProgress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 6))
        XCTAssertTrue((progress.label + " " + (progress.value as? String ?? "")).contains("14 blocks saved"))
        capture("Saved blocks", in: app)
    }

    func testTrainingMenuClosesBeforeEditorOpens() {
        let app = launch("train")
        defer { app.terminate() }
        app.buttons["train.actions"].tap()
        let create = app.buttons["Create routine"]
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        XCTAssertGreaterThanOrEqual(create.frame.height, 44)
        capture("Training actions", in: app)
        app.buttons["Close options"].tap()
        XCTAssertTrue(app.buttons["train.actions"].waitForExistence(timeout: 6))
        XCTAssertFalse(app.navigationBars["New routine"].exists)
        app.buttons["train.actions"].tap()
        XCTAssertTrue(create.waitForExistence(timeout: 8))
        create.tap()
        XCTAssertTrue(app.navigationBars["New routine"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Close options"].exists)
    }

    func testProfileChoiceReflectsSelectionAndDismisses() {
        let app = launch()
        defer { app.terminate() }
        app.buttons["app.settings"].tap()
        let profile = app.buttons["settings.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 8))
        profile.tap()
        let heartRate = app.textFields["profile.maxHeartRate"]
        XCTAssertTrue(heartRate.waitForExistence(timeout: 8))
        heartRate.tap()
        let done = app.buttons["profile.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        XCTAssertTrue(done.isHittable)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        let clock = app.buttons["profile.clock"]
        for _ in 0..<4 where !clock.isHittable { app.swipeUp() }
        XCTAssertTrue(clock.isHittable)
        let next = clock.value as? String == "24-hour" ? "12-hour" : "24-hour"
        clock.tap()
        let option = app.buttons[next]
        XCTAssertTrue(option.waitForExistence(timeout: 8))
        XCTAssertFalse(option.isSelected)
        capture("Clock choices", in: app)
        option.tap()
        XCTAssertTrue(clock.waitForExistence(timeout: 8))
        XCTAssertEqual(clock.value as? String, next)
        clock.tap()
        XCTAssertTrue(option.waitForExistence(timeout: 8))
        XCTAssertTrue(option.isSelected)
        app.buttons["Close options"].tap()
        XCTAssertEqual(clock.value as? String, next)
    }
}
