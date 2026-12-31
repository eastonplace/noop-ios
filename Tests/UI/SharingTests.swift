import XCTest

/// Synthetic iPhone libraries with no radio, real credentials or network requests.
final class SharingTests: XCTestCase {
    @MainActor private func sample(_ state: String, _ arguments: [String] = [], reset: Bool = true) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-state", state,
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + arguments
        if reset { app.launchArguments.append("--demo-reset") }
        app.launch()
        return app
    }

    @MainActor private func capture(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<7 {
            if element.exists && element.isHittable { return }
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.79))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.36))
            from.press(forDuration: 0.04, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.08)
        }
        capture(app, "unreachable")
        XCTAssertTrue(element.isHittable)
    }

    @MainActor private func dismissConfirmation(_ app: XCUIApplication) {
        let backdrop = app.otherElements["PopoverDismissRegion"].firstMatch
        if backdrop.waitForExistence(timeout: 1) {
            backdrop.coordinate(withNormalizedOffset: CGVector(dx: 0.04, dy: 0.18)).tap()
            XCTAssertTrue(backdrop.waitForNonExistence(timeout: 6))
        } else {
            let cancel = app.buttons["Cancel"].firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 6))
            cancel.tap()
        }
    }

    @MainActor func testAutomaticHeartActivityAtLargeText() {
        let app = sample("planned", ["--demo-screen", "widgets", "-UIPreferredContentSizeCategoryName",
                                     "UICTContentSizeCategoryAccessibilityL"])
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["widgets.preview"].firstMatch.waitForExistence(timeout: 30))
        let heart = app.switches["live.heart"].firstMatch
        reveal(heart, in: app)
        XCTAssertTrue(heart.label.contains("Heart rate outside workouts"))
        XCTAssertTrue(heart.label.contains("Hidden in Automatic mode"))
        XCTAssertGreaterThanOrEqual(heart.frame.height, 44)
        capture(app, "automatic-heart-activity-large")
    }

    @MainActor func testPreviewingHiddenAndVisibleExamplesNeverEnablesSharing() {
        let app = sample("planned", ["--demo-screen", "widgets"])
        defer { app.terminate() }
        let preview = app.buttons["widgets.preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 30))
        preview.tap()
        let vitals = app.buttons["With vitals"]
        XCTAssertTrue(vitals.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["Scores only"].isSelected)
        vitals.tap()
        XCTAssertTrue(vitals.isSelected)
        capture(app, "widgets-with-vitals")
        app.buttons["Back"].firstMatch.tap()
        for key in ["widgets.scores", "widgets.vitals"] {
            XCTAssertEqual(app.switches[key].firstMatch.value as? String, "0")
        }
        let live = app.buttons["live.preview"]
        reveal(live, in: app)
        live.tap()
        let hide = app.buttons["Hide details"]
        XCTAssertTrue(hide.waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["With details"].isSelected)
        capture(app, "activity-example")
        hide.tap()
        XCTAssertTrue(hide.isSelected)
        capture(app, "activity-example-private")
        app.buttons["Back"].firstMatch.tap()
        XCTAssertEqual(app.switches["live.details"].firstMatch.value as? String, "1")
        for key in ["live.heart", "live.workout", "live.lift", "live.sync"] {
            XCTAssertEqual(app.switches[key].firstMatch.value as? String, "0")
        }
    }

    @MainActor func testAlarmEveryDayFillsEachDayAndPreservesExclusions() {
        let app = sample("planned")
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["app.settings"].waitForExistence(timeout: 30))
        app.buttons["app.settings"].tap()
        app.buttons["settings.alarms"].tap()
        app.buttons["alarm.edit"].tap()
        let all = app.buttons["alarm.everyDay"]
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        all.tap()
        for day in 1...7 {
            let control = app.buttons["weekday.\(day)"]
            XCTAssertTrue(control.isSelected)
            XCTAssertGreaterThanOrEqual(control.frame.height, 44)
            XCTAssertGreaterThanOrEqual(control.frame.width, 44)
        }
        capture(app, "alarm-every-day")
        app.buttons["weekday.2"].tap()
        XCTAssertFalse(app.buttons["weekday.2"].isSelected)
        app.buttons["alarm.save"].tap()
        XCTAssertTrue(all.waitForNonExistence(timeout: 6))
        app.buttons["alarm.edit"].tap()
        XCTAssertTrue(all.waitForExistence(timeout: 8))
        for day in 1...7 { XCTAssertEqual(app.buttons["weekday.\(day)"].isSelected, day != 2) }
        capture(app, "alarm-excluded")
    }

    @MainActor func testRegistrationRequiresCredentialsAndSeparatesPrivateChoices() {
        let app = sample("strava")
        defer { app.terminate() }
        let settings = app.buttons["settings.strava"]
        XCTAssertTrue(settings.waitForExistence(timeout: 35))
        settings.tap()
        let authorize = app.buttons["strava.authorize"]
        XCTAssertTrue(authorize.waitForExistence(timeout: 12))
        XCTAssertFalse(authorize.isEnabled)
        XCTAssertTrue(app.textFields["strava.clientID"].exists)
        XCTAssertTrue(app.secureTextFields["strava.secret"].exists)
        XCTAssertFalse(app.switches["strava.automatic"].exists)
        capture(app, "strava-setup")
        app.buttons["strava.privacy"].tap()
        XCTAssertTrue(app.links["Strava privacy policy"].waitForExistence(timeout: 8))
    }

    @MainActor func testOnlyMeAndIndependentSensitiveFieldsWithConfirmationBeforeStopping() {
        let app = sample("strava-on")
        defer { app.terminate() }
        let settings = app.buttons["settings.strava"]
        XCTAssertTrue(settings.waitForExistence(timeout: 35))
        settings.tap()
        let enable = app.switches["strava.automatic"].firstMatch
        XCTAssertTrue(enable.waitForExistence(timeout: 12))
        XCTAssertEqual(enable.value as? String, "1")
        for field in ["strava.route", "strava.heart"] {
            XCTAssertEqual(app.switches[field].firstMatch.value as? String, "0")
        }
        let visibility = app.buttons["strava.visibility"].firstMatch
        XCTAssertTrue(visibility.exists)
        XCTAssertTrue(visibility.label.contains("Only Me") || (visibility.value as? String) == "Only Me")
        capture(app, "strava-connected")
        enable.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.buttons["Turn off and clear"].firstMatch.waitForExistence(timeout: 8))
        dismissConfirmation(app)
        XCTAssertEqual(enable.value as? String, "1")
        let disconnect = app.buttons["strava.disconnect"]
        reveal(disconnect, in: app)
        disconnect.tap()
        XCTAssertTrue(app.buttons["Disconnect"].firstMatch.waitForExistence(timeout: 8))
        dismissConfirmation(app)
        XCTAssertTrue(disconnect.waitForExistence(timeout: 8))
    }

    @MainActor func testChargingFromTodayShowsSeparatePowerPackReading() {
        let app = sample("charging")
        defer { app.terminate() }
        let battery = app.buttons["app.battery"]
        XCTAssertTrue(battery.waitForExistence(timeout: 35))
        XCTAssertTrue(battery.label.contains("68 percent, charging"))
        XCTAssertGreaterThanOrEqual(battery.frame.height, 44)
        capture(app, "charging-today")
        battery.tap()
        let strap = app.descendants(matching: .any)["device.strapLevel"].firstMatch
        let pack = app.descendants(matching: .any)["device.packLevel"].firstMatch
        XCTAssertTrue(pack.waitForExistence(timeout: 10))
        XCTAssertTrue((strap.value as? String)?.hasPrefix("68 percent, Charging, Updated") == true)
        XCTAssertTrue((pack.value as? String)?.hasPrefix("42 percent, Updated") == true)
        XCTAssertLessThan(strap.frame.maxX, pack.frame.minX)
        capture(app, "charging-device")
        app.buttons["device.batteryUse"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Last 7 days"].waitForExistence(timeout: 12))
        capture(app, "charging-history")
    }

    @MainActor func testEmptyPackDoesNotIndicateChargingAtLargeType() {
        let app = sample("attached", ["--demo-screen", "device", "-UIPreferredContentSizeCategoryName",
                                      "UICTContentSizeCategoryAccessibilityL"])
        defer { app.terminate() }
        let strap = app.descendants(matching: .any)["device.strapLevel"].firstMatch
        let pack = app.descendants(matching: .any)["device.packLevel"].firstMatch
        XCTAssertTrue(pack.waitForExistence(timeout: 35))
        XCTAssertTrue((strap.value as? String)?.hasPrefix("68 percent, Updated") == true)
        XCTAssertTrue((pack.value as? String)?.hasPrefix("0 percent, Updated") == true)
        XCTAssertLessThan(strap.frame.maxY, pack.frame.minY)
        capture(app, "empty-pack-large")
    }

    @MainActor func testLargeAutomaticHeartSettings() {
        let app = sample("power", ["--demo-screen", "device", "-UIPreferredContentSizeCategoryName",
                                   "UICTContentSizeCategoryAccessibilityL"])
        defer { app.terminate() }
        let link = app.buttons["device.batteryUse"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 35))
        reveal(link, in: app)
        link.tap()
        let estimate = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "Estimated time left")).firstMatch
        reveal(estimate, in: app)
        capture(app, "large-battery-history")
        app.buttons["Back"].firstMatch.tap()
        let settings = app.buttons["device.power"]
        reveal(settings, in: app)
        settings.tap()
        let live = app.switches["device.alwaysLive"].firstMatch
        reveal(live, in: app)
        XCTAssertGreaterThanOrEqual(live.frame.height, 44)
        capture(app, "large-automatic-heart-rate")
    }

    @MainActor func testBatteryHistoryShowsTwoMeasuredDaysAndLocalActivity() {
        let app = sample("power", ["--demo-screen", "device"])
        defer { app.terminate() }
        let link = app.buttons["device.batteryUse"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 35))
        XCTAssertFalse(app.descendants(matching: .any)["device.packLevel"].firstMatch.exists)
        capture(app, "device-no-pack")
        link.tap()
        XCTAssertTrue(app.staticTexts["Last 7 days"].waitForExistence(timeout: 12))
        for label in ["Latest", "Previous", "Estimated time left"] {
            let predicate = NSPredicate(format: "label BEGINSWITH %@", label)
            XCTAssertTrue(app.descendants(matching: .any).matching(predicate).firstMatch.exists)
        }
        capture(app, "battery-history")
        app.buttons["Back"].firstMatch.tap()
        let settings = app.buttons["device.power"]
        reveal(settings, in: app)
        settings.tap()
        let radio = app.buttons["device.radio"]
        XCTAssertTrue(radio.waitForExistence(timeout: 8))
        let live = app.switches["device.alwaysLive"].firstMatch
        XCTAssertTrue(live.waitForExistence(timeout: 8))
        capture(app, "automatic-heart-rate")
        XCTAssertEqual(live.value as? String, "0")
        let thumb = live.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5))
        thumb.tap()
        XCTAssertEqual(live.value as? String, "1")
        thumb.tap()
        XCTAssertEqual(live.value as? String, "0")
        radio.tap()
        XCTAssertTrue(app.navigationBars["Bluetooth activity"].waitForExistence(timeout: 8))
        capture(app, "bluetooth-activity")
    }

    @MainActor func testZoneCuesAreOptInPerStrapAndIndependentOfPhoneAlerts() {
        let app = sample("power", ["--demo-screen", "notifications"])
        defer { app.terminate() }
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["notifications.enable"].exists)
        let link = app.buttons["notifications.zoneCues"]
        reveal(link, in: app)
        link.tap()
        let top = app.switches["zoneCues.top"].firstMatch
        let recovery = app.switches["zoneCues.recovery"].firstMatch
        XCTAssertTrue(top.waitForExistence(timeout: 10))
        XCTAssertEqual(top.value as? String, "0")
        XCTAssertEqual(recovery.value as? String, "0")
        top.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(top.value as? String, "1")
        XCTAssertEqual(recovery.value as? String, "0")
        capture(app, "workout-zone-cues")
        app.buttons["Back"].firstMatch.tap()
        let live = app.buttons["Live Activities"].firstMatch
        reveal(live, in: app)
        live.tap()
        XCTAssertTrue(app.navigationBars["Live Activities"].waitForExistence(timeout: 10))
        let activities = ["heart", "workout", "lift"].map { app.switches["live." + $0].firstMatch }
        for toggle in activities { XCTAssertEqual(toggle.value as? String, "0") }
        capture(app, "automatic-heart-activity")
        let details = app.switches["live.details"].firstMatch
        XCTAssertEqual(details.value as? String, "1")
        details.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertEqual(details.value as? String, "0")
        app.buttons["live.enable"].tap()
        for toggle in activities { XCTAssertEqual(toggle.value as? String, "1") }
        XCTAssertEqual(details.value as? String, "0")
        capture(app, "live-private")
        app.buttons["live.disable"].tap()
        for toggle in activities { XCTAssertEqual(toggle.value as? String, "0") }
        XCTAssertEqual(details.value as? String, "0")
        reveal(link, in: app)
        link.tap()
        XCTAssertTrue(top.waitForExistence(timeout: 10))
        XCTAssertEqual(top.value as? String, "1")
        XCTAssertEqual(recovery.value as? String, "0")
    }

    @MainActor func testLogRequiresExplicitConsentAndHidesDatesWhenDisabled() {
        let app = sample("nap")
        defer { app.terminate() }
        let settings = app.buttons["app.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 35))
        settings.tap()
        let profile = app.buttons["settings.profile"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        profile.tap()
        let link = app.buttons["profile.cycle"]
        reveal(link, in: app)
        link.tap()
        let enable = app.buttons["cycle.enable"]
        XCTAssertTrue(enable.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["cycle.save"].exists)
        enable.tap()
        let save = app.buttons["cycle.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        let clear = app.buttons["cycle.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 8))
        XCTAssertFalse(save.isEnabled)
        app.buttons["Turn off cycle tracking"].tap()
        XCTAssertTrue(enable.waitForExistence(timeout: 8))
        XCTAssertFalse(clear.exists)
        enable.tap()
        XCTAssertTrue(clear.waitForExistence(timeout: 8))
        clear.tap()
        XCTAssertTrue(app.buttons["Delete all dates"].firstMatch.waitForExistence(timeout: 8))
        dismissConfirmation(app)
        XCTAssertTrue(clear.waitForExistence(timeout: 8))
    }

    @MainActor func testNapPromptStaysOptionalAndCannotSaveWithoutReview() {
        let app = sample("nap", ["--demo-tab", "sleep"])
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["sleep.dateButton"].waitForExistence(timeout: 35))
        XCTAssertTrue(app.buttons["Back to today"].waitForExistence(timeout: 8))
        let option = app.switches["sleep.suggestNaps"].firstMatch
        reveal(option, in: app)
        XCTAssertEqual(option.value as? String, "0")
        let review = app.buttons["sleep.review"].firstMatch
        XCTAssertFalse(review.exists)
        option.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(review.waitForExistence(timeout: 10))
        XCTAssertEqual(review.label, "Review nap")
        reveal(review, in: app)
        capture(app, "nap-suggestion")
        review.tap()
        let save = app.buttons["sleep.edit.save"]
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(review.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["sleep.nap"].exists)
        review.tap()
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(app.buttons["sleep.nap"].firstMatch.waitForExistence(timeout: 12))
        XCTAssertFalse(review.exists)
    }
}
