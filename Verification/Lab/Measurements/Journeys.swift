import XCTest

final class Journeys: XCTestCase {
    @MainActor func testReferenceLaunch() { launch(reference: true) }
    @MainActor func testReferenceRoundTrip() { roundTrip(reference: true) }
    @MainActor func testCandidateLaunch() { launch(reference: false) }
    @MainActor func testCandidateRoundTrip() { roundTrip(reference: false) }
    @MainActor func testReferenceResponse() { response(reference: true) }
    @MainActor func testCandidateResponse() { response(reference: false) }

    @MainActor private func setUpApp(reference: Bool) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication(bundleIdentifier: "com.eastonplace.noop")
        let common = ["-AppleLanguages", "(en)", "-AppleLocale", "en_US", "-AppleInterfaceStyle", "Dark"]
        app.launchArguments = (reference
            ? ["--noop-coach-shell-qa", "--demo-seed", "--noop-qa-preserve-preferences", "--demo-tab", "today"]
            : ["--noop-qa", "--reference-store", "--demo-tab", "today"]) + common
        return app
    }

    @MainActor private func ready(_ app: XCUIApplication, reference: Bool) {
        let ready = reference ? app.buttons["app.battery"] : app.buttons["today.recovery"]
        XCTAssertTrue(ready.waitForExistence(timeout: 45), "Missing app interface")
        if reference {
            let test = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS '68'"), object: ready)
            XCTAssertEqual(XCTWaiter.wait(for: [test], timeout: 45), .completed)
        } else {
            // Pass the score read from the original 2.0.4 database. A new
            // sample on a different weekday can have different recovery.
            guard let raw = ProcessInfo.processInfo.environment["NOOP_REFERENCE_RECOVERY"],
                  let percent = Int(raw), (0...100).contains(percent) else {
                return XCTFail("Supply the recovery shown by the reference history")
            }
            XCTAssertTrue(ready.label.hasPrefix("Recovery, \(percent)%"), "Original recovery \(percent)% expected, got \(ready.label)")
        }
    }

    @MainActor private func launch(reference: Bool) {
        let app = setUpApp(reference: reference)
        app.launch()
        ready(app, reference: reference)
        app.terminate()
        let options = XCTMeasureOptions()
        options.iterationCount = 7
        measure(metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true)], options: options) {
            app.launch()
            ready(app, reference: reference)
            app.terminate()
        }
    }

    @MainActor private func roundTrip(reference: Bool) {
        let app = setUpApp(reference: reference)
        app.launch()
        ready(app, reference: reference)
        let options = XCTMeasureOptions()
        options.iterationCount = 7
        let destinations = ["Trends", "Sleep", "Today"]
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            for name in destinations {
                let tab = app.buttons[name].firstMatch
                XCTAssertTrue(tab.waitForExistence(timeout: 5))
                tab.tap()
                let marker = reference ? app.buttons["app.deviceStatus"] : app.buttons[name.lowercased() + ".dateButton"]
                let predicate = NSPredicate(format: "exists == true AND label CONTAINS %@", name)
                let test = XCTNSPredicateExpectation(predicate: predicate, object: marker)
                XCTAssertEqual(XCTWaiter.wait(for: [test], timeout: 10), .completed, "Missing \(name) content")
            }
        }
        app.terminate()
    }

    /// Keep the original wait-based workload as an independent regression check.
    /// This second journey includes XCTest event synthesis, app quiescence and
    /// verification of the visible title. It isn't raw touchscreen latency.
    @MainActor private func response(reference: Bool) {
        let app = setUpApp(reference: reference)
        app.launch()
        defer { app.terminate() }
        ready(app, reference: reference)
        let steps = ["Trends", "Sleep", "Today"].map { name in
            let id = reference ? "app.deviceStatus" : name.lowercased() + ".dateButton"
            return (name, app.buttons[name].firstMatch, app.buttons[id].firstMatch)
        }
        let options = XCTMeasureOptions()
        options.iterationCount = 9
        measure(metrics: [XCTClockMetric(), XCTCPUMetric(application: app), XCTMemoryMetric(application: app)], options: options) {
            for (name, button, marker) in steps {
                let started = ProcessInfo.processInfo.systemUptime
                button.tap()
                if !marker.exists || !marker.label.contains(name) {
                    let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label CONTAINS %@", name),
                                                              object: marker)
                    XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 10), .completed, "Missing \(name) content")
                }
                XCTAssertTrue(marker.label.contains(name))
                let ms = 1_000 * (ProcessInfo.processInfo.systemUptime - started)
                print("NOOP_RESPONSE \(name) \(ms)")
            }
        }
    }
}
