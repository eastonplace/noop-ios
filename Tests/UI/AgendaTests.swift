import XCTest

final class AgendaTests: XCTestCase {
    @MainActor private func open(reclaim: Bool = false) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-state", "planned", "--demo-reset",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        if reclaim { app.launchArguments.append("--evict-tabs") }
        app.launch()
        XCTAssertTrue(app.buttons["today.start"].firstMatch.waitForExistence(timeout: 30))
        return app
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "plan-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor func testSamePlansFromTodayAndTrainAndRunSetupKeepsGPSOff() throws {
        let app = open()
        defer { app.terminate() }
        let rows = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'today.plan.'"))
        let run = rows.matching(NSPredicate(format: "label CONTAINS %@", "Easy run")).firstMatch
        XCTAssertTrue(run.waitForExistence(timeout: 12))
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(app.buttons["today.start"].firstMatch.label, "New workout")
        let rowID = String(run.identifier.dropFirst("today.plan.".count))
        XCTAssertNotNil(UUID(uuidString: rowID))
        XCTAssertGreaterThanOrEqual(run.frame.height, 44)
        capture("today", app)
        run.tap()
        let start = app.buttons["train.setup.start"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Easy run"].firstMatch.exists)
        let booking = app.descendants(matching: .any)["train.setup.plan.time"].firstMatch
        XCTAssertTrue(booking.waitForExistence(timeout: 6))
        XCTAssertTrue(booking.label.contains("Today") && booking.label.contains("8:30"), booking.label)
        XCTAssertFalse(app.buttons["train.setup.activity"].exists)
        XCTAssertEqual(app.switches["Record GPS route"].firstMatch.value as? String, "0")
        capture("run", app)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["today.train"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["today.train"].firstMatch.tap()
        let edit = app.buttons["train.plan.edit." + rowID].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 12))
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'train.plan.edit.'")).count, 2)
        capture("train", app)
        edit.tap()
        let field = app.textFields["train.plan.title"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Easy run")
        let timed = app.switches["train.plan.timed"].firstMatch
        let remind = app.switches["train.plan.remind"].firstMatch
        XCTAssertEqual(timed.value as? String, "1")
        XCTAssertEqual(remind.value as? String, "0")
        capture("edit", app)
        // XCUI exposes the full Form row as a switch. Its center is blank space.
        func tapTimeSwitch() {
            timed.coordinate(withNormalizedOffset: .init(dx: 0.91, dy: 0.5)).tap()
        }
        tapTimeSwitch()
        XCTAssertEqual(timed.value as? String, "0")
        XCTAssertTrue(remind.waitForNonExistence(timeout: 4))
        tapTimeSwitch()
        XCTAssertTrue(remind.waitForExistence(timeout: 4))
        XCTAssertEqual(remind.value as? String, "0")
        // The field is right-aligned. Append at its trailing edge rather than
        // typing a leading space which the plan editor intentionally trims.
        field.coordinate(withNormalizedOffset: .init(dx: 0.995, dy: 0.5)).tap()
        field.typeText(" hills")
        let edited = try XCTUnwrap(field.value as? String)
        XCTAssertEqual(edited, "Easy run hills")
        // Finish the name before navigating to the multiline field. A compact
        // Form can recycle the Notes row as the keyboard changes its height.
        field.typeText("\n")
        let notes = app.textFields["train.plan.notes"].firstMatch
        XCTAssertTrue(notes.waitForExistence(timeout: 5))
        if !notes.isHittable { app.swipeUp() }
        XCTAssertTrue(notes.isHittable)
        notes.tap()
        let cue = "Stay easy on the climb"
        notes.typeText(cue)
        // On first use the keyboard can return while accessibility still
        // reports a prefix. Wait for the exact text without sending it again.
        if notes.value as? String != cue {
            let exact = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", cue), object: notes)
            XCTAssertEqual(XCTWaiter.wait(for: [exact], timeout: 3), .completed)
        }
        XCTAssertEqual(notes.value as? String, cue)
        capture("editing-cue", app)
        app.buttons["train.plan.save"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 10))
        XCTAssertTrue(edit.label.contains(edited))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--demo-reset" }
        app.launch()
        let restored = app.buttons["today.plan." + rowID].firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 25))
        XCTAssertTrue(restored.label.contains(edited), restored.label)
        XCTAssertEqual(rows.count, 2)
        restored.tap()
        let savedNote = app.staticTexts["train.setup.plan.note"].firstMatch
        XCTAssertTrue(savedNote.waitForExistence(timeout: 8))
        XCTAssertEqual(savedNote.label, cue)
        capture("run-with-note", app)
    }

    @MainActor func testLargerTextKeepsTheScheduleAndSelectedReadingsReachable() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--demo-seed", "--noop-qa", "--demo-state", "planned", "--demo-reset",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXXL",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let hrv = app.buttons["today.hrv"].firstMatch
        let stress = app.buttons["today.stress"].firstMatch
        XCTAssertTrue(hrv.waitForExistence(timeout: 30))
        XCTAssertTrue(stress.isHittable)
        XCTAssertFalse(hrv.frame.intersects(stress.frame))
        XCTAssertTrue(hrv.value as? String == "72 milliseconds")
        XCTAssertTrue((stress.value as? String)?.contains("out of 3") == true)
        capture("large-today", app)
        app.buttons["Train"].firstMatch.tap()
        let plan = app.buttons["train.plan"].firstMatch
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        XCTAssertTrue(plan.isHittable)
        capture("large-train", app)
        app.buttons["Sleep"].firstMatch.tap()
        let score = app.buttons["sleep.score"].firstMatch
        XCTAssertTrue(score.waitForExistence(timeout: 8))
        capture("large-sleep", app)
        score.tap()
        let close = app.buttons["sheet.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        app.buttons["Trends"].firstMatch.tap()
        XCTAssertTrue(app.buttons["trends.measure"].waitForExistence(timeout: 10))
        app.buttons["trends.measure"].tap()
        let recovery = app.buttons["trends.option.recovery"]
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        XCTAssertTrue(recovery.isSelected)
        capture("large-list", app)
        recovery.tap()
        XCTAssertTrue(recovery.waitForNonExistence(timeout: 5))
    }

    @MainActor func testFutureDateAndExplicitScheduleLinkPreserveAnOpenEditor() {
        let app = open(reclaim: true)
        defer { app.terminate() }
        let schedule = app.buttons["today.train"].firstMatch
        schedule.tap()
        let date = app.buttons["train.dateButton"].firstMatch
        XCTAssertTrue(date.waitForExistence(timeout: 12))
        let today = date.label
        let nextWeek = app.buttons["Next week"].firstMatch
        nextWeek.tap()
        let future = date.label
        XCTAssertNotEqual(future, today)
        date.tap()
        let current = app.buttons["train.calendar.today"].firstMatch
        XCTAssertTrue(current.waitForExistence(timeout: 8))
        capture("calendar", app)
        current.tap()
        XCTAssertTrue(current.waitForNonExistence(timeout: 6))
        XCTAssertEqual(date.label, today)
        nextWeek.tap()
        XCTAssertEqual(date.label, future)
        app.buttons["Today"].firstMatch.tap()
        XCTAssertTrue(schedule.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Back to today"].exists)
        schedule.tap()
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertEqual(date.label, today)
        let edit = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'train.plan.edit.' AND label CONTAINS 'Easy run'")).firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        edit.tap()
        let title = app.textFields["train.plan.title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        title.coordinate(withNormalizedOffset: .init(dx: 0.995, dy: 0.5)).tap()
        title.typeText(" track")
        let draft = title.value as? String
        XCTAssertTrue(draft?.contains("track") == true)
        app.buttons["Today"].firstMatch.tap()
        XCTAssertTrue(schedule.waitForExistence(timeout: 8))
        schedule.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 8))
        XCTAssertEqual(title.value as? String, draft)
        app.buttons["train.plan.save"].firstMatch.tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        XCTAssertTrue(edit.label.contains("track"))
    }

    @MainActor func testScheduleCreatesOnTheSelectedFutureDay() {
        let app = open()
        defer { app.terminate() }
        app.buttons["Train"].firstMatch.tap()
        let date = app.buttons["train.dateButton"].firstMatch
        XCTAssertTrue(date.waitForExistence(timeout: 10))
        let today = date.label
        app.buttons["Next week"].firstMatch.tap()
        let selected = date.label
        XCTAssertNotEqual(selected, today)
        let plans = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'train.plan.edit.'"))
        XCTAssertEqual(plans.count, 0)
        app.buttons["train.schedule"].firstMatch.tap()
        let schedule = app.buttons["train.schedule.create"].firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 8))
        schedule.tap()
        let save = app.buttons["train.plan.save"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 8))
        save.tap()
        XCTAssertTrue(schedule.waitForExistence(timeout: 8))
        app.buttons["Back"].firstMatch.tap()
        XCTAssertTrue(date.waitForExistence(timeout: 8))
        XCTAssertEqual(date.label, selected)
        XCTAssertTrue(plans.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(plans.count, 1)
        capture("future", app)
    }

    @MainActor func testFilterActivityCatalogAndKeepSelectionInSetup() {
        let app = open()
        defer { app.terminate() }
        app.buttons["Train"].firstMatch.tap()
        app.buttons["train.start.workout"].tap()
        let activity = app.buttons["train.setup.activity"]
        XCTAssertTrue(activity.waitForExistence(timeout: 10))
        activity.tap()
        let search = app.textFields["train.activity.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        capture("activity-picker", app)
        search.tap()
        search.typeText("strength")
        XCTAssertTrue(app.buttons["Strength"].waitForExistence(timeout: 4))
        XCTAssertFalse(app.buttons["Running"].exists)
        app.buttons["Clear search"].tap()
        XCTAssertTrue(app.buttons["Running"].waitForExistence(timeout: 4))
        search.typeText("pool")
        let pool = app.buttons["Pool swim"]
        XCTAssertTrue(pool.waitForExistence(timeout: 4))
        capture("activity-filter", app)
        pool.tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(activity.label.contains("Pool swim"))
        // A pool session defaults to GPS off. Only treadmill runs force it off.
        let gps = app.switches["Record GPS route"].firstMatch
        XCTAssertEqual(gps.value as? String, "0")
        capture("pool-setup", app)
        activity.tap()
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        search.typeText("treadmill")
        app.buttons["Treadmill run"].tap()
        XCTAssertTrue(search.waitForNonExistence(timeout: 5))
        XCTAssertTrue(activity.label.contains("Treadmill run"))
        XCTAssertFalse(gps.exists)
        XCTAssertTrue(app.staticTexts["Enter the treadmill distance when you finish. GPS stays off."].exists)
    }

    @MainActor func testRemoveEveryReadingAndAddOneBack() {
        let app = open()
        defer { app.terminate() }
        let customize = app.buttons["today.customize"].firstMatch
        for _ in 0..<3 where !customize.isHittable { app.swipeUp() }
        XCTAssertTrue(customize.isHittable)
        customize.tap()
        for metric in ["HRV", "Stress", "Resting HR", "Steps", "Respiratory rate", "Calories"] {
            let remove = app.buttons["Remove " + metric].firstMatch
            XCTAssertTrue(remove.waitForExistence(timeout: 8))
            remove.tap()
            XCTAssertTrue(remove.waitForNonExistence(timeout: 5))
        }
        capture("empty-metrics", app)
        app.buttons["Add HRV"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Remove HRV"].firstMatch.waitForExistence(timeout: 5))
        capture("one-metric", app)
        app.buttons["sheet.close"].firstMatch.tap()
        XCTAssertTrue(app.buttons["today.hrv"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["today.stress"].exists)
    }

    @MainActor func testReorderPinnedReadingsSurvivesRelaunch() {
        let app = open()
        defer { app.terminate() }
        let customize = app.buttons["today.customize"].firstMatch
        for _ in 0..<3 where !customize.isHittable { app.swipeUp() }
        XCTAssertTrue(customize.isHittable)
        customize.tap()
        let close = app.buttons["sheet.close"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout: 8))
        capture("customize", app)
        let hrv = app.cells.containing(.any, identifier: "customize.hrv").firstMatch
        let resting = app.cells.containing(.any, identifier: "customize.restingHR").firstMatch
        XCTAssertTrue(hrv.exists && resting.exists, app.debugDescription)
        XCTAssertGreaterThan(resting.frame.minY, hrv.frame.minY)
        let firstPosition = hrv.frame.minY
        // Drop inside the top row after its insertion gap has settled. A fast
        // flick to the section boundary can cancel a UIKit reorder on release.
        resting.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.5))
            .press(forDuration: 0.5, thenDragTo: hrv.coordinate(withNormalizedOffset: .init(dx: 0.94, dy: 0.35)),
                   withVelocity: .slow, thenHoldForDuration: 0.35)
        XCTAssertLessThan(resting.frame.minY, hrv.frame.minY)
        XCTAssertEqual(resting.frame.minY, firstPosition, accuracy: 2)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        app.terminate()
        app.launchArguments.removeAll { $0 == "--demo-reset" }
        app.launch()
        let first = app.buttons["today.restingHR"].firstMatch
        let second = app.buttons["today.hrv"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 25))
        XCTAssertTrue(first.isHittable && second.isHittable)
        XCTAssertLessThan(first.frame.midX, second.frame.midX)
        XCTAssertLessThan(app.buttons["today.train"].frame.maxY, first.frame.minY)
        XCTAssertLessThan(first.frame.maxY, app.buttons["today.heartRate"].frame.minY)
        XCTAssertFalse(app.buttons["today.stress"].firstMatch.isHittable)
        capture("reordered", app)
    }

    @MainActor func testPinnedReadingsAndActivityList() {
        let app = open()
        defer { app.terminate() }
        let health = app.buttons["today.hrv"].firstMatch
        let stress = app.buttons["today.stress"].firstMatch
        XCTAssertTrue(health.waitForExistence(timeout: 10))
        XCTAssertTrue(stress.isHittable)
        let next = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'today.plan.'")).firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 6))
        XCTAssertLessThanOrEqual(app.buttons["today.train"].frame.maxY, next.frame.minY)
        let completed = app.buttons["today.activity"].firstMatch
        if completed.exists {
            XCTAssertLessThanOrEqual(completed.frame.maxY, next.frame.minY)
        }
        XCTAssertLessThan(next.frame.maxY, health.frame.minY)
        XCTAssertLessThan(health.frame.maxY, app.buttons["today.heartRate"].frame.minY)
        XCTAssertFalse(stress.frame.intersects(health.frame))
        for button in [health, stress] {
            button.tap()
            let close = app.buttons["sheet.close"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout: 10))
            let title = button == health ? "HRV" : "Stress"
            XCTAssertTrue(app.navigationBars.firstMatch.identifier.localizedCaseInsensitiveContains(title))
            capture(title.lowercased(), app)
            close.tap()
            XCTAssertTrue(health.waitForExistence(timeout: 10))
        }
        // The sample run ends at 11:00:12 local time. Before then it must
        // only appear on an earlier, completed day.
        let today = Calendar.current.startOfDay(for: Date())
        if Date().timeIntervalSince(today) < 39612 {
            app.buttons["Trends"].firstMatch.tap()
            let past = app.buttons["calendar.day.27"]
            XCTAssertTrue(past.waitForExistence(timeout: 10))
            past.tap()
            XCTAssertTrue(app.buttons["Back to today"].waitForExistence(timeout: 10))
        }
        let activity = app.buttons["today.activity"].firstMatch
        for _ in 0..<3 where !activity.isHittable { app.swipeUp() }
        XCTAssertTrue(activity.waitForExistence(timeout: 6))
        XCTAssertTrue(activity.label.contains("Strain"), activity.label)
        if !app.buttons["today.customize"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.buttons["today.customize"].waitForExistence(timeout: 6))
        capture("more", app)
    }
}
