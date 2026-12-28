import XCTest
import UIKit

/// A chart can have an accessible label but still fail to paint. Compare
/// actual rendered data on the first unscrolled frame after tab returns.
final class ChartTests: XCTestCase {
    @MainActor func testChartPaintsImmediatelyAfterRepeatedTabReturns() throws {
        try returns(reclaim: false, tabs: ["Sleep", "Today", "Train", "Sleep", "Today", "Train", "Sleep", "Today"])
    }

    @MainActor func testChartPaintsAfterHiddenTabsAreReclaimed() throws {
        try returns(reclaim: true, tabs: ["Today", "Sleep", "Train"])
    }

    @MainActor func testTrendRangesUseFullLabelsAndPreserveSelection() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "trends",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let labels = ["7 days", "30 days", "90 days", "6 months", "1 year"]
        let chart = app.descendants(matching: .any)["plot.recovery"]
        XCTAssertTrue(chart.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["30 days"].isSelected)
        for label in labels {
            let button = app.buttons[label]
            XCTAssertTrue(button.isHittable)
            XCTAssertGreaterThanOrEqual(button.frame.width, 44)
            XCTAssertGreaterThanOrEqual(button.frame.height, 44)
            button.tap()
            XCTAssertTrue(chart.waitForExistence(timeout: 12))
            for option in labels {
                XCTAssertEqual(app.buttons[option].isSelected, option == label)
            }
        }
        app.buttons["Today"].firstMatch.tap()
        XCTAssertTrue(app.buttons["today.dateButton"].waitForExistence(timeout: 10))
        app.buttons["Trends"].firstMatch.tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 12))
        XCTAssertTrue(app.buttons["1 year"].isSelected)
    }

    @MainActor func testChartScrubAndVerticalScrollUseDifferentAxes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "trends",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let plot = app.descendants(matching: .any)["plot.recovery"].firstMatch
        XCTAssertTrue(plot.waitForExistence(timeout: 30))
        let initial = try XCTUnwrap(plot.value as? String)
        XCTAssertTrue(initial.contains("%"), "The selected recovery score and date must be spoken")
        XCTAssertFalse(initial.lowercased().contains("nan"))
        let frame = plot.frame
        let middle = plot.coordinate(withNormalizedOffset: .init(dx: 0.50, dy: 0.42))
        middle.tap()
        let tapped = try XCTUnwrap(plot.value as? String)
        XCTAssertNotEqual(tapped, initial)
        middle.press(forDuration: 0.2, thenDragTo: plot.coordinate(withNormalizedOffset: .init(dx: 0.13, dy: 0.42)),
                     withVelocity: .slow, thenHoldForDuration: 0.12)
        XCTAssertNotEqual(plot.value as? String, tapped)
        XCTAssertEqual(plot.frame.minY, frame.minY, accuracy: 2)
        middle.press(forDuration: 0.05, thenDragTo: middle.withOffset(.init(dx: 0, dy: -105)))
        XCTAssertLessThan(plot.frame.minY, frame.minY - 20)
    }

    @MainActor func testTrendDropdownSelectionComparisonAndDismissal() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "trends",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let measure = app.buttons["trends.measure"]
        let compare = app.buttons["trends.compare"]
        let recovery = app.buttons["trends.option.recovery"]
        let hrv = app.buttons["trends.option.hrv"]
        let close = app.buttons["trends.dismiss"]
        let chart = app.descendants(matching: .any)["plot.hrv"]
        XCTAssertTrue(app.descendants(matching: .any)["plot.recovery"].waitForExistence(timeout: 30))

        measure.tap()
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        XCTAssertTrue(recovery.isSelected)
        XCTAssertEqual(app.buttons["trends.option.sleep"].label, "Sleep score")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "metric-list"
        shot.lifetime = .keepAlways
        add(shot)
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertEqual(measure.label, "Recovery")

        measure.tap()
        XCTAssertTrue(hrv.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(hrv.frame.height, 44)
        hrv.tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 12))
        XCTAssertEqual(measure.label, "HRV")
        XCTAssertTrue(app.buttons["30 days"].isSelected)

        compare.tap()
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        XCTAssertFalse(hrv.exists)
        recovery.tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 12))
        XCTAssertEqual(compare.value as? String, "Recovery")
        compare.tap()
        XCTAssertTrue(recovery.waitForExistence(timeout: 5))
        XCTAssertTrue(recovery.isSelected)
        app.buttons["trends.clear"].tap()
        XCTAssertTrue(chart.waitForExistence(timeout: 12))
        XCTAssertEqual(compare.value as? String, "None")

        let outside = app.coordinate(withNormalizedOffset: .zero).withOffset(.init(dx: measure.frame.midX, dy: measure.frame.midY))
        measure.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 5))
        outside.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
        XCTAssertTrue(chart.exists)
        XCTAssertTrue(app.buttons["30 days"].isSelected)
    }

    @MainActor private func returns(reclaim: Bool, tabs: [String]) throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-tab", "trends",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + (reclaim ? ["--evict-tabs"] : [])
        app.launch()
        defer { app.terminate() }
        let chart = app.descendants(matching: .any)["plot.recovery"]
        XCTAssertTrue(chart.waitForExistence(timeout: 30))
        XCTAssertGreaterThan(chart.frame.height, 100)
        let baseline = try ink(chart.screenshot().image)
        XCTAssertGreaterThan(baseline, 100, "No Recovery series on first visit")
        for tab in tabs {
            app.buttons[tab].firstMatch.tap()
            XCTAssertTrue(app.buttons[tab.lowercased() + ".dateButton"].waitForExistence(timeout: 12))
            XCTAssertFalse(chart.exists)
            app.buttons["Trends"].firstMatch.tap()
            XCTAssertTrue(chart.waitForExistence(timeout: 12))
            XCTAssertGreaterThan(chart.frame.height, 100)
            let paint = try ink(chart.screenshot().image)
            XCTAssertGreaterThanOrEqual(paint * 10, baseline * 8, "Unpainted chart after \(tab)")
        }
    }

    @MainActor private func ink(_ screenshot: UIImage) throws -> Int {
        let image = try XCTUnwrap(screenshot.cgImage)
        let width = image.width, height = image.height
        let color = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        return try rgba.withUnsafeMutableBytes { raw -> Int in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: width, height: height,
                bitsPerComponent: 8, bytesPerRow: width * 4, space: color,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            var ink = 0
            for offset in stride(from: 0, to: raw.count, by: 4) {
                let hi = max(raw[offset], raw[offset + 1], raw[offset + 2])
                let lo = min(raw[offset], raw[offset + 1], raw[offset + 2])
                if hi > 90 && hi - lo > 35 { ink += 1 }
            }
            return ink
        }
    }

    @MainActor func testLinkedSignalsSurviveZoomAndReturnToHeartRate() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-state", "signals", "--demo-screen", "heart",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["signals.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 35))
        XCTAssertFalse(app.buttons["today.dateButton"].exists)
        open.tap()
        let controls = app.descendants(matching: .any)
        XCTAssertTrue(controls["signals.track.0"].waitForExistence(timeout: 12))
        for label in ["15 minutes", "5 minutes", "1 hour", "Full day"] {
            let range = app.buttons[label]
            XCTAssertTrue(range.waitForExistence(timeout: 10))
            XCTAssertGreaterThanOrEqual(range.frame.height, 44)
            XCTAssertGreaterThanOrEqual(range.frame.width, 44)
            range.tap()
            for index in 0..<3 {
                XCTAssertTrue(controls["signals.track.\(index)"].waitForExistence(timeout: 12))
            }
            XCTAssertTrue(range.isSelected)
        }
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(open.waitForExistence(timeout: 10))
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(app.buttons["today.heartRate"].waitForExistence(timeout: 12))
    }

    @MainActor func testBackGestureAndPlainHeaderCoexist() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--noop-qa", "--demo-seed", "--demo-reset", "--demo-state", "signals", "--demo-screen", "heart",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        defer { app.terminate() }
        let open = app.buttons["signals.open"]
        XCTAssertTrue(open.waitForExistence(timeout: 35))
        open.tap()
        XCTAssertTrue(app.buttons["Full day"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["signals.track.0"].waitForExistence(timeout: 12))
        let origin = app.coordinate(withNormalizedOffset: .init(dx: 0.001, dy: 0.42))
        let end = app.coordinate(withNormalizedOffset: .init(dx: 0.89, dy: 0.42))
        origin.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(open.waitForExistence(timeout: 7), "Back edge swipe must remain available in the chart")
        app.buttons["sheet.close"].tap()
        XCTAssertTrue(app.buttons["app.settings"].waitForExistence(timeout: 10))
        app.buttons["app.settings"].tap()
        let live = app.buttons["settings.live"]
        XCTAssertTrue(live.waitForExistence(timeout: 10))
        live.tap()
        XCTAssertTrue(app.switches["live.sync"].waitForExistence(timeout: 10))
        origin.press(forDuration: 0.05, thenDragTo: end)
        XCTAssertTrue(live.waitForExistence(timeout: 8), "Back edge swipe must remain available in Settings")
    }
}
